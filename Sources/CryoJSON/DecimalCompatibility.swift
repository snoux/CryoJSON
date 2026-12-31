import Foundation

// iOS 17.5 traps inside JSONDecoder when Decimal cannot represent a valid number.
// iOS 17.5 的 JSONDecoder 遇到超出 Decimal 范围的合法数字会中断进程，无法用 catch 拦截。
enum DecimalCompatibility {
    static let needsGuard: Bool = {
        if #available(iOS 18.4, macOS 15.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *) { return false }
        return true
    }()

    // Foundation can silently discard low digits. Compare normalized base-10 values
    // only for long tokens, without converting through binary floating point.
    // Foundation 可能静默截掉低位。长数字按十进制比较，不经二进制浮点转换。
    static func isExact(_ value: Decimal, source: Data) -> Bool {
        func normalized(_ text: String) -> (String, Int)? {
            let parts = text.split(whereSeparator: { $0 == "e" || $0 == "E" })
            guard let mantissa = parts.first else { return nil }
            var digits = mantissa.filter { $0.isNumber }
            guard let first = digits.firstIndex(where: { $0 != "0" }) else { return ("0", 0) }
            digits.removeSubrange(..<first)
            let fraction = mantissa.split(separator: ".").dropFirst().first?.count ?? 0
            let length = digits.count
            while digits.last == "0" { digits.removeLast() }
            guard let exponent = parts.count == 2 ? Int(parts[1]) : 0 else { return nil }
            let (power, overflow) = exponent.addingReportingOverflow(length - digits.count - fraction)
            guard !overflow else { return nil }
            return (text.first == "-" ? "-" + digits : digits, power)
        }
        guard let input = normalized(String(decoding: source, as: UTF8.self)),
              let output = normalized(value.description) else { return false }
        return input == output
    }

    // Only call with a complete, validated JSON number. Decimal(string:) accepts prefixes.
    // 仅接收已完整校验的数字，避免 Decimal(string:) 接受带非法尾缀的文本。
    static func parse(_ bytes: some Collection<UInt8>) -> Decimal? {
        Decimal(string: String(decoding: bytes, as: UTF8.self), locale: Locale(identifier: "en_US_POSIX"))
    }
}

extension JSON {
    // On older runtimes, preflight only the bytes passed to Foundation.
    // 旧系统仅预检实际交给 Foundation 的原文范围。
    func checkNativeNumbers<T>(_ type: T.Type, in range: Document.Region) throws {
        guard DecimalCompatibility.needsGuard, type != Double.self, type != Float.self else { return }
        let safe = try document.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var scanner = Scanner(bytes: bytes, i: range.lowerBound)
            return try scanner.canDecodeDecimals(until: range.upperBound)
        }
        guard safe else { throw failure(.outOfRange) }
    }
}
