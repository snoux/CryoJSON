import Foundation

/// 在选中节点手动映射字段，失败返回 nil。Map a selected node manually, returning nil on failure.
public protocol CryoJSONParseable {
    /// 按业务规则构造模型。Build a model using application rules.
    init?(json: JSON)
}

extension JSON {
    /// 按原始键定位节点，作为独立根交给 JSONDecoder。键策略与 codingPath 仅作用于节点内部。
    /// Select by source keys and decode the node as a new root. Key strategies and codingPath are local to it.
    public func decode<T: Decodable>(_ type: T.Type = T.self, using decoder: JSONDecoder = JSONDecoder()) throws -> T {
        let range = try resolve()
        try checkNativeNumbers(type, in: range)
        return try decoder.decode(type, from: document.slice(range))
    }

    /// 手动模型读取原始文档中的当前节点。Map the selected cursor without re-encoding.
    public func decode<T: CryoJSONParseable>(_ type: T.Type = T.self) throws -> T {
        try model(type, first: document.first(resolve()))
    }

    // Array traversal already knows the token. Avoid resolving every row a second time.
    // 顺序遍历时已知元素首字节，直接校验并构造模型。
    @inlinable
    internal func model<T: CryoJSONParseable>(_ type: T.Type, first: UInt8) throws -> T {
        if first == 110 { throw failure(.null) }
        guard let model = T(json: self) else { throw failure(.rejected(String(reflecting: type))) }
        return model
    }

    /// 手动数组遇到坏元素立即报错。Stop at the first rejected element.
    @inlinable
    public func decode<T: CryoJSONParseable>(_ type: [T].Type = [T].self) throws -> [T] {
        try mapElements(modelRows: true) { node, first in try node.model(T.self, first: first) }
    }

    /// 双协议优先原生解码。Prefer native decoding for dual conformance.
    public func decode<T: Decodable & CryoJSONParseable>(_ type: T.Type = T.self) throws -> T {
        try decode(type, using: JSONDecoder())
    }

    /// 双协议数组同样优先原生解码。Prefer native decoding for dual-conforming elements.
    public func decode<T: Decodable & CryoJSONParseable>(_ type: [T].Type = [T].self) throws -> [T] {
        try decode(type, using: JSONDecoder())
    }
}
