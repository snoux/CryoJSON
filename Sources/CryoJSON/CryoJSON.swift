import Foundation

/// 路径或转换失败，path 保留出错段。Path or conversion failure including the failing segment.
public struct JSONError: LocalizedError, Equatable, Sendable {
    /// 读取失败原因。Reason for a failed read.
    public enum Reason: Error, Equatable, Sendable {
        /// 字段缺失、空值或类型不符。Absent key, null or incompatible type.
        case missing, null, typeMismatch
        /// 非法路径或数组越界。Invalid segment or array bounds.
        case invalidPath, outOfBounds
        /// 格式错误或超出数值范围。Malformed value or numeric range failure.
        case invalidFormat, outOfRange
        /// 自定义模型拒绝节点。Custom model rejected this node.
        case rejected(String)
    }

    /// 相对文档根的路径。Segments from the document root.
    public let path: [String]
    /// 失败原因。Failure category.
    public let reason: Reason
    /// 严格读取请求的标量类型。Scalar requested by a strict read.
    public let targetType: String?

    init(path: [String], reason: Reason, targetType: String? = nil) {
        self.path = path
        self.reason = reason
        self.targetType = targetType
    }

    /// 仅包含路径和类型，不包含字段值。Report the path and type without exposing the value.
    public var errorDescription: String? {
        let location = path.isEmpty ? "root" : String(describing: path)
        let target = targetType.map { " as " + $0 } ?? ""
        let hint = reason == .outOfRange ? " Read the numeric text as String to preserve its digits." : ""
        return "Cannot read \(location)\(target) (\(reason)).\(hint)"
    }
}

/// 只读节点，共享整份 UTF-8 输入。Read-only cursor retaining the full UTF-8 document.
public struct JSON: Sendable {
    let document: Document
    // Rows share the parent path. Keep the original path for diagnostics.
    // 行节点共享父路径，便于报告定位错误。
    private var parent: [Segment] = []
    private var row = -1
    private var base: Document.Region
    private var path: [Segment] = []
    private var leaf: Segment?
    private var isModelRow = false

    private var absolutePath: [Segment] {
        var result = parent
        if row >= 0 { result.append(.index(row)) }
        if !path.isEmpty { result += path }
        if let leaf { result.append(leaf) }
        return result
    }

    private enum Segment: Sendable {
        case key(String), component(String), index(Int)

        var text: String {
            switch self {
            case .key(let key), .component(let key): key
            case .index(let index): String(index)
            }
        }
    }

    private static let inlineLimit = 16 * 1024

    /// 小文档沿用调用方隔离上下文，大文档在并发执行器上校验。
    /// Validate small documents in the caller's context and offload larger inputs.
    nonisolated(nonsending) public init(data: Data) async throws {
        try Task.checkCancellation()
        // Unicode escapes can invoke Foundation per string. Keep such batches off the caller.
        // Unicode 转义可能逐个字符串调用 Foundation。较大且含反斜杠的输入保守地交给并发执行器。
        if data.count > Self.inlineLimit || Self.mayContainEscapes(data) {
            document = try await Self.background(data)
        } else if Self.isMainActor(#isolation) {
            document = try await Self.onMainActor(data)
        } else {
            document = try Document(data, index: Scanner.sequential(data))
        }
        try Task.checkCancellation()
        base = document.root
    }

    private static func mayContainEscapes(_ data: Data) -> Bool {
        guard data.count > 1024 else { return false }
        return data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return false }
            return memchr(start, 0x5c, bytes.count) != nil
        }
    }

    /// 连续 UTF-8 小字符串复用 Data 入口。非连续或较大的文本在并发执行器上编码。
    /// Encode noncontiguous or large strings on the concurrent executor.
    nonisolated(nonsending) public init(string: String) async throws {
        try Task.checkCancellation()
        if string.isContiguousUTF8 && string.utf8.count <= Self.inlineLimit {
            try await self.init(data: Data(string.utf8))
        } else {
            self = try await Self.background(string)
        }
    }

    @concurrent private static func background(_ string: String) async throws -> JSON {
        try await JSON(data: Data(string.utf8))
    }

    @concurrent private static func background(_ data: Data) async throws -> Document {
        try Task.checkCancellation()
        return try await Document(data, index: Scanner.validate(data))
    }

    // Keep the isolation check separate to avoid a Swift 6.4 optimizer crash in the initializer.
    // 单独检查隔离上下文，绕开 Swift 6.4 优化初始化器时的编译器崩溃。
    @inline(never) private static func isMainActor(_ actor: (any Actor)?) -> Bool {
        actor is MainActor
    }

    // 仅累加主执行器上解析小文档所用的时间，不保存输入。连续调用要给其他任务执行机会。
    // Track only time spent parsing on MainActor. Yield between documents during bursts.
    @MainActor private static var parsingTime = Duration.zero

    @MainActor private static func onMainActor(_ data: Data) async throws -> Document {
        if parsingTime >= .microseconds(500) {
            parsingTime = .zero
            await Task.yield()
            try Task.checkCancellation()
        }
        let start = ContinuousClock.now
        defer { parsingTime += start.duration(to: .now) }
        return try Document(data, index: Scanner.sequential(data))
    }

    /// 返回当前值的 JSON 原文，保留引号和转义，不含外围空白。
    /// Extract the JSON token with quotes and escapes, excluding surrounding whitespace.
    public func rawData() throws -> Data {
        let range = try resolve()
        return document.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            Data(bytes[range])
        }
    }

    private func appending(_ segment: Segment) -> JSON {
        var node = self
        if let leaf { node.path.append(leaf) }
        node.leaf = segment
        return node
    }

    /// 追加相对点路径，保留空段供严格读取报错。Append a dotted path, retaining invalid empty segments.
    public subscript(_ path: String) -> JSON {
        if !path.utf8.contains(46) { return appending(.component(path)) }
        var node = self
        if let leaf { node.path.append(leaf) }
        node.leaf = nil
        // A combining mark can join a dot into one Character. Split on the ASCII byte.
        // 组合符可能和点号组成同一字符，路径分隔按 ASCII 字节识别。
        for part in path.utf8.split(separator: 46, omittingEmptySubsequences: false) {
            node.path.append(.component(String(decoding: part, as: UTF8.self)))
        }
        return node
    }

    /// 按原样查找对象键，包括空键。Select an exact object key, including the empty key.
    public subscript(key key: String) -> JSON { appending(.key(key)) }

    /// 选择数组元素。Select an array element.
    public subscript(_ index: Int) -> JSON {
        // Anchor a valid row once. Keep the original path for diagnostics.
        // 命中后复用元素范围，失败时仍保留原路径供报错。
        guard index >= 0, let range = try? resolve(), document.first(range) == 91,
              let item = try? document.element(index, in: range) else {
            return appending(.index(index))
        }
        var node = arrayCursor()
        node.row = index
        node.base = item
        return node
    }

    private func arrayCursor(modelRows: Bool = false) -> JSON {
        var node = self
        node.parent = absolutePath
        node.path = []
        node.leaf = nil
        node.isModelRow = modelRows
        return node
    }

    /// 仅显式 null 为真。True only for an explicit null.
    public var isNull: Bool {
        guard let range = try? resolve() else { return false }
        return document.first(range) == 110
    }

    /// 字段不存在或数组越界。True for an absent key or out-of-bounds element.
    public var isMissing: Bool {
        do { _ = try resolve(); return false }
        catch let error as JSONError { return [.missing, .outOfBounds].contains(error.reason) }
        catch { return false }
    }

    /// 元素共享文档，非数组返回 nil。Shared element cursors, nil for non-arrays.
    public var array: [JSON]? { try? mapElements { node, _ in node } }

    @usableFromInline
    func mapElements<T>(modelRows: Bool = false, _ transform: (JSON, UInt8) throws -> T) throws -> [T] {
        let range = try resolve()
        switch document.first(range) {
        case 91:
            var node = arrayCursor(modelRows: modelRows)
            return try document.mapItems(in: range) { position, item, first in
                node.row = position
                node.base = item
                return try transform(node, first)
            }
        case 110: throw failure(.null)
        default: throw failure(.typeMismatch)
        }
    }

    func resolve() throws -> Document.Region {
        var range = base
        let count = path.count + (leaf == nil ? 0 : 1)
        for local in 0..<count {
            let offset = parent.count + (row >= 0 ? 1 : 0) + local
            let segment = local < path.count ? path[local] : leaf!
            try validate(segment, at: offset)
            switch document.first(range) {
            case 123: // object
                if case .index = segment { throw failure(.typeMismatch, through: offset) }
                guard let next = try document.field(segment.text, in: range, isModelRow: isModelRow && local == 0) else {
                    throw failure(.missing, through: offset)
                }
                range = next
            case 91: // array
                let position = try index(segment, offset)
                guard let next = try document.element(position, in: range) else {
                    throw failure(.outOfBounds, through: offset)
                }
                range = next
            case 110: throw failure(.null, through: offset - 1)
            default: throw failure(.typeMismatch, through: offset)
            }
        }
        return range
    }

    private func validate(_ segment: Segment, at offset: Int) throws {
        if case .component("") = segment { throw failure(.invalidPath, through: offset) }
        if case .index(let i) = segment, i < 0 { throw failure(.invalidPath, through: offset) }
    }

    private func index(_ segment: Segment, _ offset: Int) throws -> Int {
        let position: Int
        switch segment {
        case .key: throw failure(.typeMismatch, through: offset)
        case .index(let i): position = i
        case .component(let key):
            guard let i = Int(key), i >= 0, String(i) == key else {
                throw failure(.invalidPath, through: offset)
            }
            position = i
        }
        return position
    }

    @usableFromInline
    func failure(_ reason: JSONError.Reason, through index: Int? = nil) -> JSONError {
        // Format only the failing prefix, without first copying the full segment list.
        // 直接写入失败路径的前缀，避免先复制整条路径。
        let count = index.map { $0 + 1 }
            ?? (parent.count + (row < 0 ? 0 : 1) + path.count + (leaf == nil ? 0 : 1))
        var keys = [String]()
        keys.reserveCapacity(count)
        for segment in parent.prefix(count) { keys.append(segment.text) }
        if row >= 0 && keys.count < count { keys.append(String(row)) }
        for segment in path.prefix(count - keys.count) { keys.append(segment.text) }
        if keys.count < count, let leaf { keys.append(leaf.text) }
        return JSONError(path: keys, reason: reason)
    }
}
