import Foundation

/// 支持可选和严格转换的标量及其数组。Scalars and their arrays support optional and throwing reads.
public protocol JSONScalar {
    /// 转换失败必须抛错。Throw if the conversion fails.
    static func read(from node: JSON) throws -> Self
}

/// 允许展示用默认值的类型。A type with a display fallback.
public protocol JSONDefaultScalar: JSONScalar {
    /// 仅非可选下标使用。Used only by nonoptional subscripts.
    static var jsonDefault: Self { get }
}

private func isJSONNumber(_ bytes: UnsafeRawBufferPointer) -> Bool {
    var scanner = Scanner(bytes: bytes, i: 0)
    return scanner.number() && scanner.i == bytes.count
}

extension JSON {
    /// 按目标类型严格转换。Read a scalar or an array of scalars strictly.
    public func read<T: JSONScalar>(_ type: T.Type = T.self) throws -> T {
        do { return try T.read(from: self) }
        catch let error as JSONError where error.targetType == nil {
            throw JSONError(path: error.path, reason: error.reason, targetType: type == Decimal.self ? "Decimal" : String(describing: type))
        }
    }

    // Validate all digits before dropping quotes. Escapes use the normal string decoder.
    // 数字文本必须整段符合数字语法。转义文本仍需先按字符串解码。
    fileprivate func numericRange(_ token: Document.Region, in bytes: UnsafeRawBufferPointer) throws -> Document.Region {
        guard bytes[token.lowerBound] == 34 else { return token }
        let content = (token.lowerBound + 1)..<(token.upperBound - 1)
        let raw = UnsafeRawBufferPointer(rebasing: bytes[content])
        if isJSONNumber(raw) { return content }
        if raw.contains(92) { return token }
        throw failure(.invalidFormat)
    }

    fileprivate enum Scalar {
        case string(String), bool(Bool), number(Data)

        func numericData() throws -> Data {
            switch self {
            case .number(let data): return data
            case .bool: throw JSONError.Reason.typeMismatch
            case .string(let text):
                let data = Data(text.utf8)
                guard data.withUnsafeBytes(isJSONNumber) else { throw JSONError.Reason.invalidFormat }
                return data
            }
        }

        // Shift the decimal point using source digits. Decimal rounding could hide a fraction.
        // 从原始数字移动小数点，避免先经 Decimal 舍入丢失小数部分。
        func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let text = String(decoding: try numericData(), as: UTF8.self)
            if let result = T(text) { return result }
            let parts = text.split { $0 == "e" || $0 == "E" }
            let mantissa = parts[0].split(separator: ".")
            let digits = mantissa.joined().drop { $0 == "-" || $0 == "0" }
            if digits.isEmpty { return 0 }
            let fraction = mantissa.count == 2 ? mantissa[1].count : 0
            guard let exponent = parts.count == 2 ? Int(parts[1]) : 0,
                  exponent >= -digits.count, exponent <= fraction + T.bitWidth else {
                throw JSONError.Reason.outOfRange
            }
            let shift = exponent - fraction
            let cut = max(0, -shift)
            guard cut < digits.count, digits.suffix(cut).allSatisfy({ $0 == "0" }) else {
                throw JSONError.Reason.invalidFormat
            }
            let sign = text.first == "-" ? "-" : ""
            let normalized = sign + digits.dropLast(cut) + String(repeating: "0", count: max(0, shift))
            guard let result = T(normalized) else { throw JSONError.Reason.outOfRange }
            return result
        }

        func number<T: Decodable>(_ type: T.Type) throws -> T {
            let bytes = try numericData()
            let value: T?
            if DecimalCompatibility.needsGuard && type == Decimal.self {
                value = DecimalCompatibility.parse(bytes) as? T
            } else {
                value = try? JSONDecoder().decode(type, from: bytes)
            }
            guard let result = value else { throw JSONError.Reason.outOfRange }
            if bytes.count > 38, let decimal = result as? Decimal,
               !DecimalCompatibility.isExact(decimal, source: bytes) {
                throw JSONError.Reason.outOfRange
            }
            return result
        }
    }

    fileprivate func scalar<T>(in resolved: Document.Region? = nil, _ convert: (Scalar) throws -> T) throws -> T {
        let range = try resolved ?? resolve()
        let value: Scalar
        switch document.first(range) {
        case 110: throw failure(.null)
        case 91, 123: throw failure(.typeMismatch)
        case 116: value = .bool(true)
        case 102: value = .bool(false)
        case 34:
            // Validation already checked UTF-8. Only escaped text needs JSON unescaping.
            // 文档已校验 UTF-8，只有含转义的文本才需再次解码。
            let plain = document.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> String? in
                let content = bytes[(range.lowerBound + 1)..<(range.upperBound - 1)]
                guard !content.contains(92) else { return nil }
                return String(decoding: content, as: UTF8.self)
            }
            value = .string(try plain ?? JSONDecoder().decode(String.self, from: document.slice(range)))
        default: value = .number(document.slice(range))
        }
        do { return try convert(value) }
        catch let reason as JSONError.Reason { throw failure(reason) }
    }

    /// 点路径 Dotted path · 失败返回 nil。Return nil on failure.
    public subscript<T: JSONScalar>(_ path: String) -> T? {
        try? T.read(from: self[path])
    }

    /// 点路径 Dotted path · 失败使用展示默认值。Use the display fallback on failure.
    public subscript<T: JSONDefaultScalar>(_ path: String) -> T {
        (try? T.read(from: self[path])) ?? T.jsonDefault
    }

    /// 字面键 Literal key · 失败返回 nil。Return nil on failure.
    public subscript<T: JSONScalar>(key key: String) -> T? {
        try? T.read(from: self[key: key])
    }

    /// 字面键 Literal key · 失败使用展示默认值。Use the display fallback on failure.
    public subscript<T: JSONDefaultScalar>(key key: String) -> T {
        (try? T.read(from: self[key: key])) ?? T.jsonDefault
    }

    /// 数组下标 Array index · 失败返回 nil。Return nil on failure.
    public subscript<T: JSONScalar>(_ index: Int) -> T? {
        try? T.read(from: self[index])
    }

    /// 数组下标 Array index · 失败使用展示默认值。Use the display fallback on failure.
    public subscript<T: JSONDefaultScalar>(_ index: Int) -> T {
        (try? T.read(from: self[index])) ?? T.jsonDefault
    }

    /// 可选 String。Optional String.
    public var string: String? { try? String.read(from: self) }

    /// 可选 Int。Optional Int.
    public var int: Int? { try? Int.read(from: self) }

    /// 可选 Double。Optional Double.
    public var double: Double? { try? Double.read(from: self) }

    /// 可选 Float。Optional Float.
    public var float: Float? { try? Float.read(from: self) }

    /// 可选 Bool。Optional Bool.
    public var bool: Bool? { try? Bool.read(from: self) }

    /// 读取 URL 字符串，允许相对路径。Read a URL string, including relative references.
    public var url: URL? { try? URL.read(from: self) }

    /// 可选 Decimal。Optional Decimal.
    public var decimal: Decimal? { try? Decimal.read(from: self) }
}

extension String: JSONDefaultScalar {
    /// 展示默认值。Display fallback.
    public static var jsonDefault: Self { "" }

    /// 严格读取 String。Read String strictly.
    public static func read(from node: JSON) throws -> Self {
        try node.scalar { value in
            if case .string(let text) = value { return text }
            if case .bool(let flag) = value { return String(flag) }
            // 保留尾零、指数和超大整数。Preserve trailing zeros, exponents and oversized integers.
            return String(decoding: try value.numericData(), as: UTF8.self)
        }
    }
}

extension Bool: JSONDefaultScalar {
    /// 展示默认值。Display fallback.
    public static var jsonDefault: Self { false }

    /// 严格读取 Bool。Read Bool strictly.
    public static func read(from node: JSON) throws -> Self {
        try node.scalar { value in
            if case .bool(let flag) = value { return flag }
            if case .string(let text) = value {
                switch text.lowercased() {
                case "true", "1": return true
                case "false", "0": return false
                default: throw JSONError.Reason.invalidFormat
                }
            }
            switch try value.integer(Int.self) {
            case 0: return false
            case 1: return true
            default: throw JSONError.Reason.invalidFormat
            }
        }
    }
}

extension Decimal: JSONDefaultScalar {
    /// 仅供展示，金额校验请用 read。Display only. Use read to validate amounts.
    public static var jsonDefault: Self { .zero }

    /// 严格读取 Decimal。Read Decimal strictly.
    public static func read(from node: JSON) throws -> Self {
        let range = try node.resolve()
        if range.count <= 20, let result = try shortDecimal(in: node, token: range) {
            return result
        }
        return try node.scalar(in: range) { try $0.number(Decimal.self) }
    }

    // Allow two extra bytes for quotes. Limit the coefficient to 18 digits to avoid overflow.
    // 引号另计两个字节。仅处理最多 18 字节的数字，整数系数可放入 UInt64。
    private static func shortDecimal(in node: JSON, token: Document.Region) throws -> Decimal? {
        try node.document.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Decimal? in
            let range = try node.numericRange(token, in: bytes)
            guard range.count <= 18 else { return nil }
            let negative = bytes[range.lowerBound] == 45
            let start = range.lowerBound + (negative ? 1 : 0)
            var coefficient: UInt64 = 0
            var exponent = 0
            for i in start..<range.upperBound {
                let byte = bytes[i]
                if byte == 46 {
                    exponent = i + 1 - range.upperBound
                    continue
                }
                let digit = byte &- 48
                guard digit < 10 else { return nil }
                coefficient = coefficient * 10 + UInt64(digit)
            }
            // Preserve Foundation’s scale for zero. 零值的小数位数沿用原生解码结果。
            guard coefficient != 0 else { return nil }
            return Decimal(sign: negative ? .minus : .plus, exponent: exponent, significand: Decimal(coefficient))
        }
    }
}

extension JSONDefaultScalar where Self: FixedWidthInteger {
    /// 展示默认值。Display fallback.
    public static var jsonDefault: Self { 0 }

    /// 拒绝小数和溢出。Reject fractions and overflow.
    public static func read(from node: JSON) throws -> Self {
        let token = try node.resolve()
        // Nine digits fit a 32-bit Int. Allow a minus sign and a pair of quotes.
        // 九位整数适用于 32 位 Int，另预留负号和一对引号。
        if token.count <= 12, let value = try node.document.data.withUnsafeBytes({ (bytes: UnsafeRawBufferPointer) -> Self? in
            let range = try node.numericRange(token, in: bytes)
            let negative = bytes[range.lowerBound] == 45
            let start = range.lowerBound + (negative ? 1 : 0)
            guard range.upperBound - start <= 9 else { return nil }
            var result = 0
            for i in start..<range.upperBound {
                let digit = bytes[i] &- 48
                guard digit < 10 else { return nil }
                result = result * 10 + Int(digit)
            }
            return Self(exactly: negative ? -result : result)
        }) { return value }
        return try node.scalar(in: token) { value in
            try value.integer(Self.self)
        }
    }
}

extension Int: JSONDefaultScalar {}
extension Int64: JSONDefaultScalar {}
extension UInt: JSONDefaultScalar {}
extension UInt64: JSONDefaultScalar {}

extension JSONDefaultScalar where Self: BinaryFloatingPoint & Decodable & LosslessStringConvertible {
    /// 展示默认值。Display fallback.
    public static var jsonDefault: Self { 0 }

    /// 原生数字直接解码，文本须符合数字语法。Decode numbers natively and validate numeric text.
    public static func read(from node: JSON) throws -> Self {
        try node.scalar { value in
            try value.number(Self.self)
        }
    }
}

extension Float: JSONDefaultScalar {}
extension Double: JSONDefaultScalar {}

extension URL: JSONScalar {
    /// 仅接受非空 URL 字符串，不补全域名或协议。Accept nonempty URL strings without adding a host or scheme.
    public static func read(from node: JSON) throws -> URL {
        try node.scalar { value in
            guard case .string(let text) = value else { throw JSONError.Reason.typeMismatch }
            guard !text.isEmpty, let url = URL(string: text) else { throw JSONError.Reason.invalidFormat }
            return url
        }
    }
}

extension Array: JSONScalar, JSONDefaultScalar where Element: JSONScalar {
    /// 仅非可选下标使用空数组。Only nonoptional subscripts fall back to an empty array.
    public static var jsonDefault: Self { [] }

    /// 逐项严格转换，保留首个失败元素的路径。Convert strictly and report the first failing index.
    public static func read(from node: JSON) throws -> Self {
        try node.mapElements { item, _ in try item.read(Element.self) }
    }
}

extension JSON {
    // Model numbers must be numeric tokens. The dynamic API also accepts quoted numbers.
    // 模型数字要求原生数字，不能因为走了精度校验路径就放宽对字符串的限制。
    func exactModelNumber<T>(_ type: T.Type, path: [any CodingKey]) throws -> T {
        let range = try resolve()
        let first = document.first(range)
        if first == 45 || (48...57).contains(first) {
            if type == Decimal.self, let result = try read(Decimal.self) as? T { return result }
            if let integer = type as? any FixedWidthInteger.Type {
                let value = Scalar.number(document.slice(range))
                do {
                    if let result = try value.integer(integer) as? T { return result }
                } catch let reason as JSONError.Reason {
                    throw JSONError(path: failure(reason).path, reason: reason, targetType: String(describing: type))
                }
            }
        }
        throw DecodingError.typeMismatch(type, .init(codingPath: path, debugDescription: "Expected a JSON number"))
    }
}
