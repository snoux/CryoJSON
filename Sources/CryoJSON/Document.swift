import Foundation
import os

// Immutable offsets built during validation. No pointers outlive the input buffer.
// 校验时记录的只读偏移量，不持有借用指针。
struct Navigation: Sendable {
    static let stride = 64
    var checkpoints: [Int: [Int]] = [:]
    var ends: [Int: Int] = [:]
    var needsExactNumbers = false
}

final class Document: Sendable {
    typealias Region = Range<Int>
    let data: Data
    let root: Region
    private let rootFields: [String: Region]
    private let navigation: Navigation
    var needsExactNumbers: Bool { navigation.needsExactNumbers }
    private let cache = OSAllocatedUnfairLock(initialState: Cache())

    private struct Cache: Sendable {
        var objects: [Int: ObjectIndex] = [:]
        var rowStart = -1
        var rowIndex = ObjectIndex(next: 0)
        var blocks: [Int: Block] = [:]
    }

    init(_ data: Data, index: Scanner.Index) {
        (root, rootFields, navigation) = index
        self.data = data
    }

    func slice(_ range: Region) -> Data {
        data[(data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)]
    }

    func first(_ range: Region) -> UInt8 { data[data.startIndex + range.lowerBound] }

    // Keep the first occurrence, including previously visited keys.
    // 仅推进至目标键，重名键保留首次出现的值。
    private struct ObjectIndex: Sendable {
        var fields: [String: Region] = [:]
        var next: Int

        mutating func lookup(_ key: String, in document: Document, end: Int) throws -> Region? {
            if let hit = fields[key] { return hit }
            guard next < end else { return nil }
            return try document.data.withUnsafeBytes { bytes in
                var scanner = Scanner(bytes: bytes, i: next, navigation: document.navigation)
                scanner.space()
                while scanner.i < end {
                    let name = try scanner.key()
                    let item = try scanner.item(end: end)
                    next = scanner.i
                    if fields[name] == nil { fields[name] = item }
                    if name == key { return item }
                }
                next = end
                return nil
            }
        }
    }

    func field(_ key: String, in range: Region, isModelRow: Bool) throws -> Region? {
        if range == root { return rootFields[key] }
        let start = range.lowerBound
        let end = range.upperBound - 1
        // Small records cost less to scan directly than to retain a dictionary per row.
        // 小对象直接扫描，避免为每一行保留字典。
        if range.count <= 96 {
            return try data.withUnsafeBytes { bytes in
                var scanner = Scanner(bytes: bytes, i: start + 1)
                scanner.space()
                while scanner.i < end {
                    let matches = try scanner.matchesKey(key)
                    let value = try scanner.item(end: end)
                    if matches { return value }
                }
                return nil
            }
        }
        return try cache.withLock { state in
            // Share one index while mapping rows in source order. Earlier rows get
            // their own index on re-read so alternating reads never evict one another.
            // 按原文顺序构造模型时复用索引，回读早先的行则单独建索引，避免交替访问反复扫描。
            if isModelRow && range.count < 1024 && start >= state.rowStart {
                if start > state.rowStart {
                    state.rowStart = start
                    state.rowIndex.fields.removeAll(keepingCapacity: true)
                    state.rowIndex.next = start + 1
                }
                return try state.rowIndex.lookup(key, in: self, end: end)
            }
            return try state.objects[start, default: ObjectIndex(next: start + 1)]
                .lookup(key, in: self, end: end)
        }
    }

    // Random reads extend only the requested block.
    // 随机下标只扩展所在分块。
    private struct Block: Sendable {
        var entries: [Region] = []
        var next: Int

        mutating func lookup(_ offset: Int, in document: Document, end: Int) throws -> Region? {
            if offset < entries.count { return entries[offset] }
            guard next < end else { return nil }
            return try document.data.withUnsafeBytes { bytes in
                var scanner = Scanner(bytes: bytes, i: next, navigation: document.navigation)
                scanner.space()
                while scanner.i < end && entries.count <= offset {
                    entries.append(try scanner.item(end: end))
                }
                next = scanner.i
                return offset < entries.count ? entries[offset] : nil
            }
        }
    }

    func element(_ index: Int, in range: Region) throws -> Region? {
        let group = index / Navigation.stride
        let start: Int
        if group == 0 {
            start = range.lowerBound + 1
        } else {
            guard let points = navigation.checkpoints[range.lowerBound], group <= points.count else { return nil }
            start = points[group - 1]
        }
        let offset = index % Navigation.stride
        return try cache.withLock { state in
            if let block = state.blocks[start], offset < block.entries.count {
                return block.entries[offset]
            }
            return try state.blocks[start, default: Block(next: start)]
                .lookup(offset, in: self, end: range.upperBound - 1)
        }
    }

    // Sequential reads bypass the shared cache. Never call user code under a lock.
    // 顺序读取不填充随机索引，调用业务代码时不持锁。
    func mapItems<T>(in range: Region, _ transform: (Int, Region, UInt8) throws -> T) throws -> [T] {
        try data.withUnsafeBytes { bytes in
            var scanner = Scanner(bytes: bytes, i: range.lowerBound + 1, navigation: navigation)
            scanner.space()
            var result: [T] = []
            if let points = navigation.checkpoints[range.lowerBound] {
                result.reserveCapacity((points.count + 1) * Navigation.stride)
            }
            let end = range.upperBound - 1
            while scanner.i < end {
                let item = try scanner.item(end: end)
                result.append(try transform(result.count, item, bytes[item.lowerBound]))
            }
            return result
        }
    }
}
