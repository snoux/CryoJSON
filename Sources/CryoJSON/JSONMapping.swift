import Foundation

/// 在 CryoJSON 入口启用字段映射和默认值。Opt in to key mapping and defaults at CryoJSON entry points.
public protocol CryoJSONCodable: Codable {
    /// 仅声明有特殊规则的字段。Declare only fields that need special handling.
    static var mapping: JSONMapping { get }
}

public extension CryoJSONCodable {
    /// 默认使用模型字段名。Use the model's keys by default.
    static var mapping: JSONMapping { JSONMapping() }
}

/// 使用模型自身的 CodingKeys 声明双向映射。Bidirectional rules scoped to one model's CodingKeys.
public struct JSONMapping: Sendable {
    /// 字符串字面量等价于 .key(...)。A string literal is shorthand for .key(...).
    public struct Field: ExpressibleByStringLiteral, Sendable {
        var name: String?
        var value: (any Sendable)?
        var skipEncoding = false
        var skipDecoding = false
        var writeNull = false

        private init() {}

        /// 服务端键名，按字面匹配。Match the wire key literally.
        public init(stringLiteral value: String) { name = value }

        /// 指定编解码使用的键名。Set the wire key for both directions.
        public static func key(_ name: String) -> Self { Self(stringLiteral: name) }

        /// 缺失或 null 时使用指定值。Use this value for missing or null fields.
        public static func fallback<T: Sendable>(_ value: T) -> Self { Self().fallback(value) }

        /// 组合键名与默认值。Combine a wire key with a fallback of the property's type.
        public func fallback<T: Sendable>(_ value: T) -> Self {
            var field = self
            field.value = value
            return field
        }

        /// 解码时将该字段视为缺失。Treat this field as absent on input.
        public static var ignoreDecoding: Self { Self().ignoreDecoding }

        /// 忽略输入并保留已配置的默认值。Keep the configured fallback and ignore input.
        public var ignoreDecoding: Self {
            var field = self
            field.skipDecoding = true
            return field
        }

        /// 可选值为 nil 时写入 null。Write null for an absent optional value.
        public static var encodeNull: Self { Self().encodeNull }

        /// 可与改名组合。Combine explicit null encoding with a key alias.
        public var encodeNull: Self {
            var field = self
            field.writeNull = true
            return field
        }

        /// 只读取该字段，不写入输出。Read this field but omit it from the output.
        public static var ignoreEncoding: Self { Self().ignoreEncoding }

        /// 映射后仍可忽略输出。Omit a renamed field from the output.
        public var ignoreEncoding: Self {
            var field = self
            field.skipEncoding = true
            return field
        }
    }

    // Keep the type check at the boundary so the hot array loop can use the typed initializer.
    // 在进入数组循环前检查模型类型，循环内直接调用原始初始化器。
    var initializer: (any Sendable)?

    /// 用当前节点手动构造模型。编码仍使用 Codable。
    /// Build a model from its original cursor. Encoding still uses Codable.
    public static func manual<T: CryoJSONCodable>(_ make: @escaping @Sendable (JSON) throws -> T?) -> Self {
        var mapping = Self()
        mapping.initializer = make
        return mapping
    }

    var fields: [String: Field] = [:]
    var reverse: [String: String] = [:]
    var conflict: String?
    var keyType: ObjectIdentifier?

    /// 传入 CodingKeys.self 后即可使用 .id 等简写。Pass CodingKeys.self to use shorthand such as .id.
    public static func keys<K: CodingKey>(_ type: K.Type, _ fields: [K: Field]) -> Self {
        var result = Self()
        result.keyType = ObjectIdentifier(type)
        for (key, field) in fields {
            let local = key.stringValue
            result.fields[local] = field
            guard let name = field.name, name != local else { continue }
            if result.reverse.updateValue(local, forKey: name) != nil ||
                K(stringValue: name).map({ fields[$0]?.name ?? name }) == name {
                result.conflict = name
            }
        }
        return result
    }

    func accepts<K: CodingKey>(_ type: K.Type) -> Bool {
        keyType == nil || keyType == ObjectIdentifier(type)
    }

    func wire<K: CodingKey>(_ key: K) -> WireKey {
        WireKey(stringValue: fields[key.stringValue]?.name ?? key.stringValue)
    }
}

struct WireKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
