# CryoJSON

从 UTF-8 文档中选取节点，直接读取标量或只解码需要的模型。使用系统 Foundation 和 os，无第三方依赖。\
Select a node in UTF-8 JSON, then read a scalar or decode just the model you need. Uses Foundation and os with no third-party dependencies.

当前版本尚未发布。Xcode 中用 **Add Package Dependencies → Add Local** 选择此目录，将 CryoJSON 加入目标。需要 Swift tools 6.4 和 macOS 14、iOS 17、tvOS 17 或 watchOS 10 及以上。\
The current version is unreleased. Add this folder as a local Swift package and link CryoJSON. Requires Swift tools 6.4 and macOS 14, iOS 17, tvOS 17 or watchOS 10 or later.

## 数据怎样变成模型 / How data becomes a model

CryoJSON 采用[基于 UTF-8 字节范围索引的按需解码架构](CryoJSON-技术架构.md)。初始化会校验完整输入，保留原始 Data，记录根字段和部分容器的位置。下标返回的 JSON 节点共享这份文档。读取标量时才按目标类型转换，手动模型数组按行构造。原生模型由 JSONDecoder 以选中节点为根解码。只有初始化需要 await，后续读取和模型解码同步执行。

CryoJSON uses [byte-range indexing and on-demand decoding](CryoJSON-技术架构.md) (guide in Chinese). Initialization validates the entire UTF-8 input, keeps the original Data and indexes root fields and selected container boundaries. JSON nodes share that document. Scalar reads convert the requested value on demand. Manual models are built row by row. JSONDecoder decodes the selected node as a new root. Only initialization requires await. Reads and model decoding remain synchronous.

## 从同步版迁移 / Migrating from synchronous initialization

将两个公开初始化方法的调用改成 `try await JSON(data: data)` 或 `try await JSON(string: text)`，调用位置需支持异步执行。取消任务可抛出 `CancellationError`。系统解码器或单个长字符串扫描进行中，取消可能延后生效。不要用信号量阻塞主线程等待结果。大数组的模型转换仍然会占用调用线程。

Both public initializers now require an async context. Use `try await JSON(data: data)` or `try await JSON(string: text)`. Cancellation may throw `CancellationError` after Foundation or a long token finishes. Avoid blocking the main thread to wait for initialization. Large model conversions still occupy the caller.

### 小响应与连续调用 / Small responses and bursts

公开调用仍为 `try await`。最多 16 KiB 的小响应通常直接在调用方的隔离上下文完成校验。超过 16 KiB，或超过 1 KiB 且含反斜杠时，转到并发执行器。大字符串和非连续 UTF-8 字符串也会先在并发执行器上编码。这些阈值属于实现细节。

在 MainActor 连续解析小响应时，SDK 累计约 0.5 毫秒解析时间后，会在下一次就地解析前主动让出执行机会。单次调用可能不挂起，也可能超过这个时间。大批文件和耗时的模型转换仍应由调用方安排到主执行器之外。

Calls still use `try await`. Inputs up to 16 KiB usually run in the caller's isolation context. Larger inputs and those over 1 KiB containing a backslash use the concurrent executor. Large or noncontiguous strings are encoded there too. These thresholds are implementation details.

On MainActor the SDK yields before the next inline parse after roughly 0.5 ms of accumulated parsing time. A single call may complete without suspending or take longer than that interval. Keep large batches and costly synchronous model mapping off MainActor.

## 从文档根开始 / Start at the document root

```swift
import Foundation
import CryoJSON

let text = #"""
{
  "user.name": "别名",
  "data": {
    "user": {"id":10086,"name":"小明","age":"18","avatar":null},
    "orders":[{"id":1,"amount":19.99}]
  }
}
"""#
let json = try await JSON(string: text) // 或 / or try await JSON(data: Data(text.utf8))
let user = json["data.user"]
let name: String = user["name"]                  // 小明
let age: Int? = user["age"]                      // 18
let id: String = user["id"]                      // "10086"
let alias: String? = json[key: "user.name"]      // 别名
let nickname: String = user["nickname"] ?? "游客"
let isNull = user["avatar"].isNull               // true
let absent = user["nickname"].isMissing          // true
let amount: Decimal = json["data.orders.0.amount"]
let price = json["data"]["orders"][0]["amount"].decimal
let ids = json["data.orders"].array?.compactMap { $0["id"].int }.filter { $0 > 0 }
```

- 点路径相对当前节点。数字段在对象中是键，在数组中是从 0 开始的规范整数下标。空段、负下标、前导零下标和溢出下标无效。空键或含点的键用 `[key:]`。\
  Dotted paths are relative. Numeric segments select object keys or zero-based array indices. Empty segments, negative indices, leading zeros in indices and overflow are invalid. Use `[key:]` for empty or dotted keys.
- `isMissing` 表示缺键或数组越界。`array` 对空数组返回空列表，对非数组返回 nil。`compactMap` 在这里明确跳过无效 ID。\
  Missing means an absent key or an index outside the array. An empty array gives an empty list. Non-arrays give nil. The example explicitly skips invalid IDs.

## 选择失败行为 / Choose failure handling

| 目标 / Target | 读取失败时 / On failure |
| --- | --- |
| `T?` 或 / or `.string .int .float .double .bool .decimal` | nil |
| `String`, `Bool`, `Int`, `Int64`, `UInt`, `UInt64`, `Float`, `Double` | 空字符串、false 或 0，仅适合展示 / Empty string, false or zero for display only |
| `Decimal` | 非可选下标失败返回 0，校验金额用 read / Nonoptional subscripts default to zero. Use read to validate amounts |
| `try node.read(T.self)` | 抛出 JSONError，含 path、reason 和 targetType / Throws JSONError with path, reason and targetType |

```swift
do {
    let required: Int = try user["age"].read()
    let total = try json["data.orders.0.amount"].read(Decimal.self)
    print(required, total)
} catch let error as JSONError {
    print(error.path, error.reason, error.targetType ?? "")
}
```

金额用 Decimal。必填字段用严格读取，展示默认值可能掩盖错误。数字文本遵守 JSON 数字语法，拒绝空白、前导加号和尾随字符。整数拒绝小数部分非零的值和溢出。布尔接受 true、false、0、1 和对应文本。\
Use Decimal for money and strict reads for required values. Display defaults can hide errors. Numeric strings follow JSON number syntax. Whitespace, leading plus and suffixes fail. Integers reject fractions and overflow. Booleans accept true, false, 0, 1 and their text equivalents.

动态读取 Decimal 时，超出范围或转换后数值改变都会失败。用 `try node.read(Decimal.self)` 捕获 `outOfRange`，用 `node.string` 保留数字原文。原生 Codable 解码沿用 Foundation 的精度，超长数字仍可能舍入。严格读取不校验业务小数位数。旧系统的原生 Decimal 解码在溢出时可能导致进程退出，iOS 17.5 模拟器已复现。低于 iOS 18.4、macOS 15.4、tvOS 18.4 或 watchOS 11.4 时，SDK 会预检原生模型输入，超范围裸数字可能使整个模型抛出 JSONError，即使模型未使用该字段。预检只覆盖选中节点，键策略不会扩大预检范围。可以直接读取所需字段或只解码安全的子片段。\
Dynamic Decimal reads reject overflow and loss of precision. Use `try node.read(Decimal.self)` to catch `outOfRange` or `node.string` to preserve the original digits. Native Codable decoding follows Foundation and may round long significands. Strict reads do not validate application-specific scale. On the iOS 17.5 simulator, overflowing Decimal input can terminate native decoding. Below iOS 18.4, macOS 15.4, tvOS 18.4 or watchOS 11.4, CryoJSON preflights native model input. An out-of-range number may cause JSONError even for an unused field. Preflight covers only the selected node, regardless of key strategy. Read individual fields or decode a safe fragment to limit the scope.

## 两种模型 / Two model styles

```swift
struct Order: Decodable {
    let id: Int
    let amount: Decimal
}

struct User: CryoJSONParseable {
    let id: String
    let age: Int

    init?(json: JSON) {
        guard let id: String = json["id"], let age: Int = json["age"] else { return nil }
        self.id = id
        self.age = age
    }
}

let orders: [Order] = try json["data.orders"].decode()
let first = try json["data.orders.0"].decode(Order.self)
let profile: User = try user.decode()
let decoder = JSONDecoder()
decoder.dateDecodingStrategy = .millisecondsSince1970
let same = try json["data.orders"].decode([Order].self, using: decoder)
```

原生解码保留 CodingKeys、日期策略、userInfo 和原生错误。键转换策略只作用于节点内部。手动模型可在初始化器中调用子节点的 decode。反向嵌套需子模型自己实现 Decodable。双协议类型及其数组优先原生。手动数组遇到首个坏元素即抛错，包含下标，初始化器返回 nil 无法定位内部字段。\
Native decoding preserves CodingKeys, date strategies, userInfo and native errors. Key strategies apply only inside the selected node. Manual models may decode native children. The reverse requires Decodable children. Dual conformers and their arrays prefer native decoding. Manual arrays fail at the first bad index. A failable initializer cannot identify the rejected field.

## 数组读取 / Reading arrays

分页接口返回的数组长度可以未知。直接在数组节点调用 `decode()`，一次得到整页模型。下例沿用上面的订单数据，金额无效时拒绝该行。\
For a page of unknown length, call `decode()` on the array node to build all models. This example uses the orders above and rejects invalid amounts.

```swift
struct OrderRow: CryoJSONParseable {
    let id: Int
    let amount: Decimal

    init?(json: JSON) {
        guard let id = json["id"].int, let amount = json["amount"].decimal else { return nil }
        self.id = id
        self.amount = amount
    }
}

let page = try json["data.orders"].decode([OrderRow].self)
```

按整数下标选中一行后，保存该行可以复用定位结果。只取少数行时，直接用下标即可。下例沿用上面的订单数据。\
Keep an indexed row to reuse its location. Use integer subscripts for sparse reads. This example uses the orders above.

```swift
let orderList = json["data.orders"]
let row = orderList[0]
let orderID: Int? = row["id"]
let orderAmount = try row["amount"].read(Decimal.self)
```

整数下标会尝试立即定位，文档按需记录该分块的位置。缺失和越界时，JSONError 保留文档中的出错路径。直接解码手动模型列表时逐项构造，保留原始下标，遇到第一个无效元素即停止。\
An integer subscript attempts to locate the row immediately and can populate the document’s block index. JSONError preserves the original failing path for missing keys and out-of-bounds indices. Manual model arrays are built in order and stop at the first invalid element, preserving its index.

## 提取原始数据 / Extract original JSON

```swift
let orderData = try json["data.orders"].rawData()
let decodedOrders = try JSONDecoder().decode([Order].self, from: orderData)
let numbers = try await JSON(string: #"[19.9900,1e999,null]"#)
let exact: String = numbers[0]        // "19.9900"
let large: String = numbers[1]        // "1e999"
let nullData = try numbers[2].rawData()  // Data("null".utf8)
```

`rawData()` 复制选中值的原文字节，保留对象内部空白、字符串引号与转义、数字格式。根节点去掉文档 BOM 和外围空白。显式 null 返回四个字节，缺失或越界会抛错。自行调用 JSONDecoder 时由调用方负责旧系统的 Decimal 溢出风险。

`rawData()` copies the selected JSON value, preserving internal whitespace, quotes, escapes and numeric spelling. A document BOM and surrounding whitespace are excluded. Explicit null yields four bytes. Missing or out-of-bounds paths throw. Direct JSONDecoder calls bypass CryoJSON’s protection against Decimal overflow on older systems.

## 成本与迁移 / Cost and migration

初始化检查 UTF-8、结构、转义和数字语法。动态读取相邻字段时，其他合法数字的大小不影响取值。旧系统的原生模型预检仍可能误拒绝整个容器。原生模型中的 Decimal 可能舍入。需要校验金额时，使用动态严格读取。数字转 String 现在保留尾零、负零和指数原文。请使用唯一对象键。\
Initialization checks UTF-8, structure, escapes and number syntax. Large valid numbers do not block dynamic reads of sibling fields. On older systems the native model preflight can still reject the entire container. Native Decimal properties may round. Use strict dynamic reads to validate amounts. Reading numbers as String now preserves trailing zeros, negative zero and exponent spelling. Use unique object keys.

动态读取普通字符串时直接使用已校验的 UTF-8 字节。无转义的短数字文本先完整校验，再与裸数字共用转换逻辑。整数最多直接处理九位数字。非零、无指数且不超过 18 字节（不含引号）的十进制数可直接由整数系数和小数位数构造 Decimal。零、长数字和带指数的金额沿用 Foundation 解码规则。
Plain strings use validated UTF-8 bytes. Short numeric strings without escapes share the conversion logic for raw numbers after a full syntax check. The integer fast path handles up to nine digits. Nonzero numbers without exponents of up to 18 bytes excluding quotes can be converted to Decimal using a coefficient and scale. Decimal zero, longer numbers and exponents retain Foundation decoding behavior.

手动模型数组按原文顺序读取时，97 至 1023 字节的行可复用一份字段索引。回读早先的行会按需为它们建立独立索引。\
When mapping manual models in document order, rows of 97 to 1023 bytes can share a field index. Earlier rows get independent indexes on demand when revisited.

初始化会扫描整份输入，为根对象的直接字段建立索引，记录数组每 64 项的位置及大容器的结束位置。小对象按需扫描，普通 ASCII 键直接比较字节，转义键与 Unicode 键沿用 Swift 字符串等价规则。较大子对象只索引到请求的键。随机读取数组下标时只补齐所在分块内的前缀。\
Initialization scans the entire document, indexing direct root keys, every 64th array position and the ends of large containers. Small objects are scanned on demand. Plain ASCII keys are compared as bytes. Escaped and Unicode keys retain Swift string equality. Larger nested objects are indexed through the requested key. Random array reads extend only the requested block.

`array` 每次顺序生成一组共享文档的节点。反复遍历同一列表时可以复用返回的数组。直接解码手动模型数组会逐个构造模型，省去中间节点数组。\
Each call to `array` produces an array of cursors sharing the document. Keep that array for repeated passes. Decoding a manual model array constructs models in order without an intermediate cursor array.

### 原始键与解码根 / Source keys and the decoding root

```swift
struct LineItem: Decodable { let itemId: Int }

let payload = try await JSON(string: #"{"order_data":[{"item_id":1}],"orderData":[{"item_id":2}]}"#)
let strategy = JSONDecoder()
strategy.keyDecodingStrategy = .convertFromSnakeCase
let snake: [LineItem] = try payload["order_data"].decode(using: strategy)
let camel: [LineItem] = try payload["orderData"].decode(using: strategy)
print(snake[0].itemId, camel[0].itemId) // 1 2
```

下标按响应中的原始键定位。`order_data` 和 `orderData` 是两个不同的键。选中数组之后，`JSONDecoder` 才把内部的 `item_id` 映射到 `itemId`。同一对象若重复写入完全相同的键，CryoJSON 下标取第一次出现的值。请避免重复键，原生模型内部的重名处理由 Foundation 决定。

Subscripts use source keys. `order_data` and `orderData` are distinct. After selection, `JSONDecoder` maps `item_id` to `itemId` inside the array. For repeated identical keys, CryoJSON subscripts select the first occurrence. Avoid duplicates. Foundation handles collisions inside native models.

**迁移提示** 旧试验接口 `decodeFragment()` 已移除，改用 `decode()`。旧版依赖外层键转换的代码需要改用原始键。对数组节点解码时，第一行的 `codingPath` 从下标 0 开始；直接解码某一行时从空路径开始。需要包含父级路径时，业务层可以用原始 Data 和外层模型调用 JSONDecoder。长期保存小节点会保留整份输入，建议保存独立值或模型。

**Migration** Replace the removed experimental `decodeFragment()` with `decode()`. Use source keys for any previously transformed outer path. When decoding an array, the first row’s `codingPath` starts at index 0. Decoding the row itself starts at an empty path. To preserve parent context, decode the enclosing model from the original Data with JSONDecoder. Child cursors retain the entire input. Prefer independent values or models for long-lived storage.

与 SwiftyJSON 共存时写 `CryoJSON.JSON`。从传入字节的根定位，手动选择 data。迁移时核对默认值和坏元素处理，网络校验与响应提取由调用方负责。\
Qualify `CryoJSON.JSON` alongside SwiftyJSON. Select data explicitly from the supplied root. Review defaults and invalid elements during migration. HTTP checks and response extraction stay with the caller.

本地回归 / Local checks — `swift test`, `swift test -c release`, `swift test --sanitize=thread`.
