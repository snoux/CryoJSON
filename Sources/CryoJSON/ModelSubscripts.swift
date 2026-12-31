/// 模型数组用 init() 提供空值。Array 已遵循此协议，元素无需额外声明。
/// Model arrays use init() for an empty fallback. Array already conforms, so elements need no extra protocol.
public protocol JSONModelArray: RangeReplaceableCollection {}

extension Array: JSONModelArray {}

// The defaulted type lets scalar and cursor subscripts win when no explicit type is passed.
// Keep the array result generic. Returning [T] directly can make json["rows"][i] use Array's trapping subscript.
// 省略类型参数时优先使用标量和节点下标。数组结果保持泛型，避免链式访问被推断成 Swift 数组越界访问。
extension JSON {
    /// 点路径，模型解码失败返回 nil。Dotted path, model decoding. Returns nil on failure.
    public subscript<T: Decodable>(_ path: String, decoding type: T.Type = T.self) -> T? {
        try? self[path].decode(type)
    }

    /// 点路径，模型解码失败返回空数组。Dotted path, model decoding. Returns an empty array on failure.
    public subscript<T: JSONModelArray & Decodable>(_ path: String, decoding type: T.Type = T.self) -> T {
        (try? self[path].decode(type)) ?? T()
    }

    /// 字面键，模型解码失败返回 nil。Literal key, model decoding. Returns nil on failure.
    public subscript<T: Decodable>(key key: String, decoding type: T.Type = T.self) -> T? {
        try? self[key: key].decode(type)
    }

    /// 字面键，模型解码失败返回空数组。Literal key, model decoding. Returns an empty array on failure.
    public subscript<T: JSONModelArray & Decodable>(key key: String, decoding type: T.Type = T.self) -> T {
        (try? self[key: key].decode(type)) ?? T()
    }

    /// 数组下标，模型解码失败返回 nil。Array index, model decoding. Returns nil on failure.
    public subscript<T: Decodable>(_ index: Int, decoding type: T.Type = T.self) -> T? {
        try? self[index].decode(type)
    }

    /// 数组下标，模型解码失败返回空数组。Array index, model decoding. Returns an empty array on failure.
    public subscript<T: JSONModelArray & Decodable>(_ index: Int, decoding type: T.Type = T.self) -> T {
        (try? self[index].decode(type)) ?? T()
    }
}
