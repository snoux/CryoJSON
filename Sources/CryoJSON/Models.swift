import Foundation

extension JSON {
    /// 按原始键选择解码根。只有 CryoJSONCodable 模型应用增强规则。
    /// Decode a selected node as the root. Only CryoJSONCodable models opt in to field rules.
    public func decode<T: Decodable>(_ type: T.Type = T.self, using decoder: JSONDecoder = JSONDecoder()) throws -> T {
        let range = try resolve()
        if let model = type as? any CryoJSONCodable.Type,
           let make = model.mapping.initializer as? (@Sendable (JSON) throws -> T?) {
            return try makeModel(make, first: document.first(range))
        }
        if let array = type as? any ManualArray.Type, let rows = try array.manualRows(self) as? T {
            return rows
        }
        try checkNativeNumbers(type, in: range)
        let data = document.slice(range)
        if usesMapping(type) {
            let root = MappingRoot(node: self, strategy: decoder.keyDecodingStrategy)
            return try MappingRoot.current.withValue(root) {
                try decoder.decode(Mapped<T>.self, from: data).value
            }
        }
        return try decoder.decode(type, from: data)
    }

    func makeModel<T>(_ make: (JSON) throws -> T?, first: UInt8) throws -> T {
        guard first != 110 else { throw failure(.null) }
        guard let value = try make(self) else { throw failure(.rejected(String(reflecting: T.self))) }
        return value
    }

    /// 直接遍历数组，适用于持有 JSON 节点等不参与 Codable 的结果。
    /// Traverse an array directly, including results that retain cursors and are not Codable.
    public func mapRows<T>(_ transform: (JSON) throws -> T?) throws -> [T] {
        try mapElements(modelRows: true) { node, first in try node.makeModel(transform, first: first) }
    }
}

private protocol ManualArray {
    static func manualRows(_ json: JSON) throws -> Self?
}

extension Array: ManualArray where Element: CryoJSONCodable {
    fileprivate static func manualRows(_ json: JSON) throws -> Self? {
        guard let make = Element.mapping.initializer as? (@Sendable (JSON) throws -> Element?) else { return nil }
        return try json.mapRows(make)
    }
}

// A coding key with an intValue can also be a dictionary key such as "20".
// 数字键也可能属于字典，索引还是键名由原文容器决定。
struct MappingRoot: Sendable {
    static let current = TaskLocal<Self?>(wrappedValue: nil)
    let node: JSON
    let translatesKeys: Bool
    // User-supplied key transforms may be irreversible. Plain transformed fields retain native number semantics.
    // 自定义键转换可能不可逆，使用该策略的普通字段沿用系统数字规则。
    var checksNumbers: Bool { !translatesKeys && node.document.needsExactNumbers }

    init(node: JSON, strategy: JSONDecoder.KeyDecodingStrategy) {
        self.node = node
        if case .useDefaultKeys = strategy { translatesKeys = false }
        else { translatesKeys = true }
    }

    static func source(for path: [any CodingKey]) throws -> JSON {
        guard let root = current.get(), !root.translatesKeys else {
            throw DecodingError.dataCorrupted(.init(codingPath: path,
                debugDescription: "Original JSON paths require the default key strategy"))
        }
        var cursor = root.node
        for key in path {
            if let index = key.intValue, try cursor.document.first(cursor.resolve()) == 91 {
                cursor = cursor[index]
            } else {
                cursor = cursor[key: key.stringValue]
            }
        }
        return cursor
    }
}
