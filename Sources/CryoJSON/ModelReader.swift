import Foundation

// Adapt only keyed fields. Foundation owns the input bytes, coding paths and value decoding.
// 只适配有键字段，输入字节、路径和实际值的解码仍由 Foundation 负责。
struct ModelReader: Decoder {
    let base: any Decoder
    let mapping: JSONMapping
    var codingPath: [any CodingKey] { base.codingPath }
    var userInfo: [CodingUserInfoKey: Any] { base.userInfo }

    func container<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> {
        guard mapping.accepts(type) else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Mapping uses a different CodingKeys type"))
        }
        let fields = try base.container(keyedBy: WireKey.self)
        let exactNumbers = MappingRoot.current.get()?.checksNumbers == true
        return KeyedDecodingContainer(ReadingFields<K>(base: fields, mapping: mapping, exactNumbers: exactNumbers))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer { try base.unkeyedContainer() }
    func singleValueContainer() throws -> any SingleValueDecodingContainer { try base.singleValueContainer() }
}

private struct ReadingFields<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let base: KeyedDecodingContainer<WireKey>
    let mapping: JSONMapping
    let exactNumbers: Bool
    var codingPath: [any CodingKey] { base.codingPath }
    var allKeys: [Key] {
        base.allKeys.compactMap { wire in
            let name = wire.stringValue
            guard let key = Key(stringValue: mapping.reverse[name] ?? name),
                  mapping.wire(key).stringValue == name, mapping.fields[key.stringValue]?.skipDecoding != true else { return nil }
            return key
        }
    }

    func contains(_ key: Key) -> Bool {
        mapping.fields[key.stringValue]?.skipDecoding != true && base.contains(mapping.wire(key))
    }

    private func readableKey(_ key: Key) throws -> WireKey {
        let wire = mapping.wire(key)
        guard mapping.fields[key.stringValue]?.skipDecoding != true else {
            throw DecodingError.keyNotFound(wire, .init(codingPath: codingPath, debugDescription: "Ignored field"))
        }
        return wire
    }

    func decodeNil(forKey key: Key) throws -> Bool { try base.decodeNil(forKey: readableKey(key)) }

    // decodeIfPresent checks contains/decodeNil before reaching this method.
    // 可选属性先由系统判断缺失和 null。只在必填字段缺失或为 null 时补值。
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let name = key.stringValue
        let field = mapping.fields[name]
        let wire = WireKey(stringValue: field?.name ?? name)
        if field?.skipDecoding != true {
            if usesMapping(type, exactNumbers: exactNumbers) {
                if let value = try base.decodeIfPresent(Mapped<T>.self, forKey: wire) { return value.value }
            } else if let value = try base.decodeIfPresent(type, forKey: wire) {
                return value
            }
        }
        if let configured = field?.value {
            guard let value = configured as? T else {
                throw DecodingError.typeMismatch(type, .init(codingPath: codingPath + [wire],
                    debugDescription: "Fallback type must match the property type"))
            }
            return value
        }
        if let empty = (type as? any EmptyField.Type)?.init() as? T { return empty }
        if field?.skipDecoding == true {
            throw DecodingError.keyNotFound(wire, .init(codingPath: codingPath, debugDescription: "Ignored field requires a fallback"))
        }
        // Keep the native missing-key or null error for types without a default.
        // 无内置默认值时保留系统的缺键或空值错误。
        return try base.decode(type, forKey: wire)
    }

    func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) throws -> KeyedDecodingContainer<N> {
        try base.nestedContainer(keyedBy: type, forKey: readableKey(key))
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try base.nestedUnkeyedContainer(forKey: readableKey(key))
    }

    func superDecoder() throws -> any Decoder { try base.superDecoder() }
    func superDecoder(forKey key: Key) throws -> any Decoder { try base.superDecoder(forKey: readableKey(key)) }
}

// Keep the set explicit. A date, URL or an arbitrary model has no safe universal default.
// 仅为有明确空值的类型提供默认值，不为日期、链接和业务模型假设初值。
private protocol EmptyField { init() }
extension String: EmptyField {}
extension Bool: EmptyField {}
extension Int: EmptyField {}
extension Int8: EmptyField {}
extension Int16: EmptyField {}
extension Int32: EmptyField {}
extension Int64: EmptyField {}
extension UInt: EmptyField {}
extension UInt8: EmptyField {}
extension UInt16: EmptyField {}
extension UInt32: EmptyField {}
extension UInt64: EmptyField {}
extension Float: EmptyField {}
extension Double: EmptyField {}
extension Decimal: EmptyField {}
extension Array: EmptyField {}
extension Set: EmptyField {}
extension Dictionary: EmptyField {}
@available(iOS 18, macOS 15, tvOS 18, watchOS 11, *)
extension Int128: EmptyField {}
@available(iOS 18, macOS 15, tvOS 18, watchOS 11, *)
extension UInt128: EmptyField {}
