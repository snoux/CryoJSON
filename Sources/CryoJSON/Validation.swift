import Foundation

// Foundation validates container grammar. Its lazy scanner can skip invalid numbers and escapes.
// Foundation 校验容器语法。对延迟解析的数字和转义另行检查。
private struct Syntax: Decodable {
    init(from decoder: any Decoder) {}
}

func invalid(_ offset: Int) -> DecodingError {
    .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid JSON at byte \(offset)"))
}

// The buffer is borrowed only inside Data.withUnsafeBytes. Offsets are relative to its first byte.
// 扫描器仅在 withUnsafeBytes 内使用，偏移量相对缓冲区首字节。
struct Scanner {
    let bytes: UnsafeRawBufferPointer
    var i: Int
    var navigation = Navigation()

    typealias Index = (Range<Int>, [String: Range<Int>], Navigation)

    static func sequential(_ data: Data) throws -> Index {
        try checkEncoding(data)
        try checkGrammar(data)
        return try scan(data)
    }

    private static func checkEncoding(_ data: Data) throws {
        // Foundation detects BOM-less UTF-16/32 from leading NULs. Our offsets are UTF-8.
        // Foundation 可根据起始零字节自动识别无 BOM 的 UTF-16/32，索引只接受 UTF-8。
        guard !data.prefix(4).contains(0), String(data: data, encoding: .utf8) != nil else {
            throw invalid(0)
        }
    }

    static func validate(_ data: Data) async throws -> Index {
        // Small documents avoid task creation. Both checks must pass before publication.
        // 小文档避免创建子任务。大文档的两项检查均成功后才会返回索引。
        guard data.count >= 64 * 1024 else {
            return try sequential(data)
        }
        try checkEncoding(data)
        async let syntax: Void = checkGrammar(data)
        let index = try scan(data)
        try await syntax
        return index
    }

    private static func checkGrammar(_ data: Data) throws {
        try Task.checkCancellation()
        _ = try JSONDecoder().decode(Syntax.self, from: data)
    }

    private static func scan(_ data: Data) throws -> Index {
        try Task.checkCancellation()
        return try data.withUnsafeBytes { bytes in
            var scanner = Scanner(bytes: bytes, i: bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0)
            scanner.space()
            let start = scanner.i
            guard start < bytes.count else { throw invalid(start) }
            var fields: [String: Range<Int>] = [:]
            if bytes[start] == 123 {
                fields = try scanner.object()
            } else {
                _ = try scanner.validateValue()
            }
            let end = scanner.i
            scanner.space()
            guard scanner.i == bytes.count else { throw invalid(scanner.i) }
            return (start..<end, fields, scanner.navigation)
        }
    }

    mutating func space() {
        while i < bytes.count {
            switch bytes[i] {
            case 9, 10, 13, 32: i += 1
            default: return
            }
        }
    }

    // Index only direct object fields. Match Foundation's first occurrence for duplicate keys.
    // 只索引当前对象，重名键取第一次出现的值。
    mutating func object() throws -> [String: Range<Int>] {
        var fields: [String: Range<Int>] = [:]
        i += 1
        space()
        if i < bytes.count, bytes[i] == 125 { i += 1; return fields }
        var nextCheck = i + 65536
        while i < bytes.count, bytes[i] == 34 {
            if i >= nextCheck {
                try Task.checkCancellation()
                nextCheck = i + 65536
            }
            let key = try key()
            let range = try validateValue()
            if fields[key] == nil { fields[key] = range }
            space()
            guard i < bytes.count else { throw invalid(i) }
            if bytes[i] == 125 { i += 1; return fields }
            guard bytes[i] == 44 else { throw invalid(i) }
            i += 1
            space()
        }
        throw invalid(i)
    }

    mutating func key() throws -> String {
        let start = i
        let escaped = try stringEnd(check: false)
        let key = escaped
            ? try JSONDecoder().decode(String.self, from: Data(bytes[start..<i]))
            : String(decoding: bytes[(start + 1)..<(i - 1)], as: UTF8.self)
        try colon()
        return key
    }

    // Compare plain ASCII directly. Escaped or Unicode names still use Swift string equality.
    // 普通 ASCII 键直接比较，转义键和 Unicode 键仍按 Swift 字符串规则比较。
    mutating func matchesKey(_ expected: String) throws -> Bool {
        let start = i
        i += 1
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 34 {
                let raw = bytes[(start + 1)..<i]
                i += 1
                try colon()
                if expected.utf8.elementsEqual(raw) { return true }
                // A Unicode spelling may normalize to ASCII, e.g. the Kelvin sign.
                // 部分 Unicode 字符与 ASCII 等价，例如开尔文符号。
                return !expected.utf8.allSatisfy { $0 < 128 } &&
                    expected == String(decoding: raw, as: UTF8.self)
            }
            if byte == 92 || byte >= 128 {
                i = start
                return try key() == expected
            }
            i += 1
        }
        throw invalid(i)
    }

    private mutating func colon() throws {
        space()
        guard i < bytes.count, bytes[i] == 58 else { throw invalid(i) }
        i += 1
        space()
    }

    // Read one validated item and advance to the next key or element.
    // 从已校验的输入读取一个值，前进到下一个键或元素。
    mutating func item(end: Int) throws -> Range<Int> {
        let start = i
        switch bytes[i] {
        case 34: _ = try stringEnd(check: false)
        case 91, 123:
            if let jump = navigation.ends[i] {
                i = jump
            } else {
                var depth = 1
                i += 1
                while depth > 0 && i < end {
                    switch bytes[i] {
                    case 34: _ = try stringEnd(check: false)
                    case 91, 123: depth += 1; i += 1
                    case 93, 125: depth -= 1; i += 1
                    default: i += 1
                    }
                }
            }
        default: skipScalar()
        }
        let range = start..<i
        space()
        if i < end {
            guard bytes[i] == 44 else { throw invalid(i) }
            i += 1
            space()
        }
        return range
    }

    private struct Frame {
        let start: Int
        var commas = 0
    }

    // Only large containers and every 64th array boundary need persistent offsets.
    // 只保留大容器的终点和数组每 64 项的分界位置。
    mutating func validateValue() throws -> Range<Int> {
        let start = i
        var stack: [Frame] = []
        // 长列表分段响应取消，不在同步读值时检查任务状态。
        // Poll cancellation during validation only, never during synchronous reads.
        var nextCheck = i + 65536
        var comma = false
        while i < bytes.count {
            if i >= nextCheck {
                try Task.checkCancellation()
                nextCheck = i + 65536
            }
            let byte = bytes[i]
            switch byte {
            case 34: _ = try stringEnd(check: true)
            case 91, 123:
                // Bound work even if the grammar task has not rejected excessive nesting yet.
                // 在结构校验结束前也限制扫描栈深度。
                guard stack.count < 512 else { throw invalid(i) }
                stack.append(Frame(start: i))
                i += 1
            case 93, 125:
                guard !comma, let frame = stack.popLast() else { throw invalid(i) }
                i += 1
                if i - frame.start >= 1024 { navigation.ends[frame.start] = i }
            case 45, 48...57:
                let start = i
                guard number() else { throw invalid(i) }
                // Long coefficients and exponents can lose fractional digits in native integer decoding.
                // 长数字或指数可能在系统整数解码时丢失小数部分。只记标志，等模型请求数字时再校验。
                if i - start >= 16 { navigation.needsExactNumbers = true }
                if i < bytes.count {
                    switch bytes[i] {
                    case 9, 10, 13, 32, 44, 93, 125: break
                    default: throw invalid(i)
                    }
                }
            case 116, 102, 110: skipScalar()
            case 9, 10, 13, 32: i += 1; continue
            case 44, 58:
                i += 1
                if byte == 44, !stack.isEmpty {
                    let container = stack[stack.count - 1].start
                    if bytes[container] == 91 {
                        stack[stack.count - 1].commas += 1
                        if stack[stack.count - 1].commas % Navigation.stride == 0 {
                            navigation.checkpoints[container, default: []].append(i)
                        }
                    }
                }
            default: throw invalid(i)
            }
            if stack.isEmpty { return start..<i }
            comma = byte == 44
        }
        throw invalid(i)
    }

    private mutating func skipScalar() {
        while i < bytes.count {
            switch bytes[i] {
            case 9, 10, 13, 32, 44, 93, 125: return
            default: i += 1
            }
        }
    }

    private mutating func stringEnd(check: Bool) throws -> Bool {
        let start = i
        i += 1
        var escaped = false
        var unicodeEscape = false
        while i < bytes.count {
            let byte = bytes[i]
            i += 1
            if byte == 34 {
                if unicodeEscape {
                    _ = try JSONDecoder().decode(String.self, from: Data(bytes[start..<i]))
                }
                return escaped
            }
            if byte < 32 { throw invalid(i - 1) }
            if byte == 92 {
                escaped = true
                guard i < bytes.count else { throw invalid(i) }
                // Validate single-byte escapes here. Delegate Unicode and surrogate checks.
                // 单字节转义就地检查，Unicode 转义和代理项配对交给原生解码。
                if check {
                    switch bytes[i] {
                    case 34, 47, 92, 98, 102, 110, 114, 116: break
                    case 117: unicodeEscape = true
                    default: throw invalid(i)
                    }
                }
                i += 1
            }
        }
        throw invalid(i)
    }

    // Check JSON number syntax without imposing a numeric range.
    // 仅校验数字语法，不限制表示范围。
    mutating func number() -> Bool {
        if i < bytes.count, bytes[i] == 45 { i += 1 }
        guard i < bytes.count else { return false }
        if bytes[i] == 48 {
            i += 1
            if i < bytes.count, (48...57).contains(bytes[i]) { return false }
        } else if !digits() { return false }
        if i < bytes.count, bytes[i] == 46 {
            i += 1
            guard digits() else { return false }
        }
        if i < bytes.count, bytes[i] == 69 || bytes[i] == 101 {
            navigation.needsExactNumbers = true
            i += 1
            if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { i += 1 }
            guard digits() else { return false }
        }
        return true
    }

    private mutating func digits() -> Bool {
        let start = i
        while i < bytes.count, (48...57).contains(bytes[i]) { i += 1 }
        return i != start
    }
}

extension Scanner {
    // The document is already valid. Skip strings, including numbers written as text.
    // 文档已通过语法检查，跳过所有字符串，包括写成文本的数字。
    mutating func canDecodeDecimals(until end: Int) throws -> Bool {
        while i < end {
            switch bytes[i] {
            case 34: _ = try stringEnd(check: false)
            case 45, 48...57:
                let start = i
                guard number() else { return false }
                let token = bytes[start..<i]
                if token.count > 38 || token.contains(101) || token.contains(69) {
                    if DecimalCompatibility.parse(token) == nil { return false }
                }
            default: i += 1
            }
        }
        return true
    }
}
