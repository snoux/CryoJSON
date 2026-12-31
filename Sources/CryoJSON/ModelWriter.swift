import Foundation

// Forward field values as-is. Only keys are renamed, decoding fallbacks are never written here.
// 编码只转换键名，直接写入模型现值，不在这里应用解码默认值。
final class ModelWriter: Encoder {
    let base: any Encoder
    let mapping: JSONMapping
    private(set) var failure: EncodingError?

    init(base: any Encoder, mapping: JSONMapping) {
        self.base = base
        self.mapping = mapping
    }

    // Encoder's container factories cannot throw. Reject the result before returning any bytes.
    // 嵌套容器的创建接口不能抛错，记录冲突并在返回数据之前拒绝本次编码。
    func reject(_ reason: String, at path: [any CodingKey]) {
        if failure == nil {
            failure = .invalidValue("JSONMapping", .init(codingPath: path, debugDescription: reason))
        }
    }

    var codingPath: [any CodingKey] { base.codingPath }
    var userInfo: [CodingUserInfoKey: Any] { base.userInfo }

    func container<K: CodingKey>(keyedBy type: K.Type) -> KeyedEncodingContainer<K> {
        guard mapping.accepts(type) else {
            reject("Mapping uses a different CodingKeys type", at: codingPath)
            return base.container(keyedBy: type)
        }
        let fields = base.container(keyedBy: WireKey.self)
        return KeyedEncodingContainer(WritingFields<K>(base: fields, writer: self))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer { base.unkeyedContainer() }
    func singleValueContainer() -> any SingleValueEncodingContainer { base.singleValueContainer() }
}

private struct WritingFields<Key: CodingKey>: KeyedEncodingContainerProtocol {
    var base: KeyedEncodingContainer<WireKey>
    let writer: ModelWriter
    var codingPath: [any CodingKey] { base.codingPath }

    // Resolve the alias and the output policy with a single field lookup.
    // 同一次查表完成键名映射与输出规则判断。
    private func outputKey(_ key: Key, forAbsentValue: Bool = false) -> WireKey? {
        let name = key.stringValue
        let field = writer.mapping.fields[name]
        if field?.skipEncoding == true || (forAbsentValue && field?.writeNull != true) { return nil }
        return WireKey(stringValue: field?.name ?? name)
    }

    mutating func encodeNil(forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encodeNil(forKey: wire) }
    }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        guard let wire = outputKey(key) else { return }
        if usesMapping(T.self) { try base.encode(Mapped(value: value), forKey: wire) }
        else { try base.encode(value, forKey: wire) }
    }

    // Keep common primitive values on Foundation’s specialized encoding paths.
    // 常用基础类型直接使用系统专用重载，避免逐字段检查模型协议。
    mutating func encode(_ value: String, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: Int, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: Double, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: Float, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: Int64, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    mutating func encode(_ value: UInt64, forKey key: Key) throws {
        if let wire = outputKey(key) { try base.encode(value, forKey: wire) }
    }

    // Swift dispatches primitive optionals through separate protocol requirements.
    // 系统为可选基础类型单独分派，必须与泛型入口共用同一套 nil 策略。
    mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
        try optional(value, key)
    }
    mutating func encodeIfPresent(_ value: Bool?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: String?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Double?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Float?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Int?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Int8?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Int16?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Int32?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: Int64?, forKey key: Key) throws { try optional(value, key) }
    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, *)
    mutating func encodeIfPresent(_ value: Int128?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: UInt?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: UInt8?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: UInt16?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: UInt32?, forKey key: Key) throws { try optional(value, key) }
    mutating func encodeIfPresent(_ value: UInt64?, forKey key: Key) throws { try optional(value, key) }
    @available(iOS 18, macOS 15, tvOS 18, watchOS 11, *)
    mutating func encodeIfPresent(_ value: UInt128?, forKey key: Key) throws { try optional(value, key) }

    private mutating func optional<T: Encodable>(_ value: T?, _ key: Key) throws {
        if let value { try encode(value, forKey: key) }
        else if let wire = outputKey(key, forAbsentValue: true) { try base.encodeNil(forKey: wire) }
    }

    private func nestedKey(_ key: Key) -> WireKey {
        if let wire = outputKey(key) { return wire }
        let wire = writer.mapping.wire(key)
        writer.reject("Cannot open a nested container for an ignored field", at: codingPath + [wire])
        return wire
    }

    mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) -> KeyedEncodingContainer<N> {
        base.nestedContainer(keyedBy: type, forKey: nestedKey(key))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        base.nestedUnkeyedContainer(forKey: nestedKey(key))
    }

    mutating func superEncoder() -> any Encoder { base.superEncoder() }
    mutating func superEncoder(forKey key: Key) -> any Encoder { base.superEncoder(forKey: nestedKey(key)) }
}
