import Foundation

// Probe the existing buffer. Only an exact NaN sequence needs a JSON syntax check.
// 直接搜索输出缓冲区，只有匹配到完整 NaN 序列时才需要复查 JSON 语法。
private func mayContainNaN(_ data: Data) -> Bool {
    data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        guard bytes.count >= 3, let start = bytes.baseAddress else { return false }
        return memmem(start, bytes.count, "NaN", 3) != nil
    }
}

private let translatingKeys = TaskLocal<Bool>(wrappedValue: false)

extension JSON {
    /// 序列化模型或数组。原生类型直接使用传入的编码器。
    /// Encode a model or array. Plain Encodable values go straight to the supplied encoder.
    public static func encode<T: Encodable>(_ value: T, using encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        let data: Data
        if usesMapping(T.self) {
            let converts: Bool
            if case .useDefaultKeys = encoder.keyEncodingStrategy { converts = false }
            else { converts = true }
            data = try translatingKeys.withValue(converts) { try encoder.encode(Mapped(value: value)) }
        } else {
            data = try encoder.encode(value)
        }
        // Foundation can emit bare NaN for Decimal.nan. Quoted "NaN" is valid JSON.
        // 部分系统会将 Decimal.nan 输出成裸 NaN。只复查可疑输出，保留合法字符串。
        if mayContainNaN(data) {
            do { _ = try Scanner.sequential(data) }
            catch is CancellationError { throw CancellationError() }
            catch {
                throw EncodingError.invalidValue("NaN", .init(codingPath: [],
                    debugDescription: "Non-finite decimal in JSON output", underlyingError: error))
            }
        }
        return data
    }

    /// 返回 UTF-8 JSON 文本。Return the encoded UTF-8 JSON text.
    public static func stringify<T: Encodable>(_ value: T, using encoder: JSONEncoder = JSONEncoder()) throws -> String {
        String(decoding: try encode(value, using: encoder), as: UTF8.self)
    }
}

// Outside opted-in models the original Foundation strategies remain in effect.
// 只有增强模型内的整数和 Decimal 可能需要检查原文，普通 Codable 仍交给系统。
func usesMapping(_ type: Any.Type, exactNumbers: Bool = false) -> Bool {
    if exactNumbers, type == Decimal.self || type is any FixedWidthInteger.Type { return true }
    if type == Int.self || type == String.self || type == Double.self || type == Bool.self ||
        type == Decimal.self || type == Int64.self || type == Float.self { return false }
    if let group = type as? any MappedGroup.Type { return usesMapping(group.member, exactNumbers: exactNumbers) }
    return type is any CryoJSONCodable.Type
}

struct Mapped<T> {
    let value: T
}

extension Mapped: Decodable, DecodableWithConfiguration where T: Decodable {
    init(from decoder: any Decoder) throws {
        if T.self == Decimal.self || T.self is any FixedWidthInteger.Type {
            let path = decoder.codingPath
            let cursor = try MappingRoot.source(for: path)
            self.init(value: try cursor.exactModelNumber(T.self, path: path))
            return
        }
        if let group = T.self as? any MappedGroup.Type,
           let result = try group.readGroup(from: decoder) as? T {
            self.init(value: result)
            return
        }
        try self.init(from: decoder, configuration: (T.self as? any CryoJSONCodable.Type)?.mapping ?? JSONMapping())
    }

    init(from decoder: any Decoder, configuration mapping: JSONMapping) throws {
        if let initializer = mapping.initializer {
            guard let make = initializer as? (@Sendable (JSON) throws -> T?) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Manual initializer does not match model"))
            }
            let node = try MappingRoot.source(for: decoder.codingPath)
            value = try node.makeModel(make, first: node.document.first(node.resolve()))
            return
        }
        if let name = mapping.conflict {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Duplicate wire key: \(name)"))
        }
        if !mapping.reverse.isEmpty && MappingRoot.current.get()?.translatesKeys == true {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Explicit field aliases require JSONDecoder.KeyDecodingStrategy.useDefaultKeys"))
        }
        value = try T(from: ModelReader(base: decoder, mapping: mapping))
    }
}

extension Mapped: Encodable, EncodableWithConfiguration where T: Encodable {
    func encode(to encoder: any Encoder) throws {
        if let group = value as? any MappedGroup {
            return try group.writeGroup(to: encoder)
        }
        try encode(to: encoder, configuration: (T.self as? any CryoJSONCodable.Type)?.mapping ?? JSONMapping())
    }

    func encode(to encoder: any Encoder, configuration mapping: JSONMapping) throws {
        if let name = mapping.conflict {
            throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Duplicate wire key: \(name)"))
        }
        if !mapping.reverse.isEmpty && translatingKeys.get() {
            throw EncodingError.invalidValue(String(describing: T.self), .init(codingPath: encoder.codingPath,
                debugDescription: "Explicit field aliases require JSONEncoder.KeyEncodingStrategy.useDefaultKeys"))
        }
        let writer = ModelWriter(base: encoder, mapping: mapping)
        try value.encode(to: writer)
        if let error = writer.failure { throw error }
    }
}

// Collection boundaries start a fresh mapping for each member. Never rewrite the JSON document.
// 集合内每个模型独立使用自己的映射，不修改或重建输入文档。
private protocol MappedGroup: Codable {
    static var member: Any.Type { get }
    static func readGroup(from decoder: any Decoder) throws -> Self
    func writeGroup(to encoder: any Encoder) throws
}

extension Array: MappedGroup where Element: Codable {
    fileprivate static var member: Any.Type { Element.self }

    fileprivate static func readGroup(from decoder: any Decoder) throws -> Self {
        var rows = try decoder.unkeyedContainer()
        var result = Self()
        if let count = rows.count { result.reserveCapacity(count) }
        if let model = Element.self as? any CryoJSONCodable.Type {
            let fields = model.mapping
            while !rows.isAtEnd {
                result.append(try rows.decode(Mapped<Element>.self, configuration: fields).value)
            }
        } else {
            while !rows.isAtEnd { result.append(try rows.decode(Mapped<Element>.self).value) }
        }
        return result
    }

    fileprivate func writeGroup(to encoder: any Encoder) throws {
        var rows = encoder.unkeyedContainer()
        if let model = Element.self as? any CryoJSONCodable.Type {
            let fields = model.mapping
            for element in self { try rows.encode(Mapped(value: element), configuration: fields) }
        } else {
            for element in self { try rows.encode(Mapped(value: element)) }
        }
    }
}

extension Dictionary: MappedGroup where Key: Codable, Value: Codable {
    fileprivate static var member: Any.Type { Value.self }

    fileprivate static func readGroup(from decoder: any Decoder) throws -> Self {
        try [Key: Mapped<Value>](from: decoder).mapValues(\.value)
    }

    fileprivate func writeGroup(to encoder: any Encoder) throws {
        try mapValues { Mapped(value: $0) }.encode(to: encoder)
    }
}

extension Set: MappedGroup where Element: Codable {
    fileprivate static var member: Any.Type { Element.self }

    fileprivate static func readGroup(from decoder: any Decoder) throws -> Self {
        try Self(Array<Element>.readGroup(from: decoder))
    }

    fileprivate func writeGroup(to encoder: any Encoder) throws {
        try Array(self).writeGroup(to: encoder)
    }
}

extension Optional: MappedGroup where Wrapped: Codable {
    fileprivate static var member: Any.Type { Wrapped.self }

    fileprivate static func readGroup(from decoder: any Decoder) throws -> Self {
        try Mapped<Wrapped>?(from: decoder)?.value
    }

    fileprivate func writeGroup(to encoder: any Encoder) throws {
        try map { Mapped(value: $0) }.encode(to: encoder)
    }
}
