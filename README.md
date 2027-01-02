# CryoJSON

**在 Swift 里直接读取嵌套 JSON，只给需要的部分建模型。**

简体中文 · [English](README_EN.md)

商品接口返回了状态码、分页信息和商品列表。页面只需要总数和商品数组？定义一个 `Product` 就够了。

```swift
// 直接传入网络返回的 Data，初始化一次即可。
let json = try await JSON(data: data)

// 按声明类型把字符串总数转为整数。
let total: Int? = json["data.total"]
let firstName: String? = json["data.products.0.name"]
// 只解码商品数组，失败时展示空列表。
let products: [Product] = json["data.products"]
```

- **按声明的类型取值**　同一个 `"42"` 可以读成 `Int` 或 `String`，省去逐层解包和类型转换。
- **动态读取与原生模型混用**　先判断业务状态，再把选中的数组交给 `JSONDecoder`。无需声明外层响应和分页模型。
- **一份映射双向使用**　`CryoJSONCodable` 只需声明特殊字段。通过 `JSON.encode` 输出时，自动还原接口键名。
- **按需转换，保留原文**　初始化时校验整份 UTF-8 输入并记录位置。读取某个字段时才转换它，数字 `19.9900` 也能按原样取回。

[安装](#安装) · [快速上手](#快速上手) · [读取字段](#读取字段) · [处理失败](#处理失败) · [数组与模型](#数组与模型) · [字段映射与编码](#字段改名默认值与编码) · [数字与原文](#数字与原文) · [数据如何流转](#数据如何流转) · [性能表现](#性能表现) · [常见问题](#常见问题)

## 安装

通过 Swift Package Manager 安装，无第三方依赖。需要 **Swift tools 6.4+**，支持 iOS 17+、macOS 14+、tvOS 17+ 和 watchOS 10+。

在 Xcode 的 **File → Add Package Dependencies** 中粘贴以下地址，选择 **Branch**，填写 `develop`，再将 `CryoJSON` 添加到应用目标。

```text
https://github.com/snoux/CryoJSON.git
```

当前为开发版，尚无正式版本标签。分支会随开发更新。

<details>
<summary>在 Package.swift 中添加依赖</summary>

在包的 `dependencies` 数组中加入

```swift
// 跟踪开发分支，当前尚无正式标签。
.package(url: "https://github.com/snoux/CryoJSON.git", branch: "develop")
```

在使用它的 target 的 `dependencies` 数组中加入

```swift
// 将库链接到使用它的目标。
.product(name: "CryoJSON", package: "CryoJSON")
```

</details>

## 快速上手

把下面的代码放进 Swift 可执行项目的 `main.swift` 即可运行。在应用里，把导入语句放在文件顶部，其余代码放在 `async throws` 函数中。

```swift
import Foundation
import CryoJSON

// 只声明列表需要的字段，价格稍后单独读取。
struct Product: Decodable {
    let id: Int
    let name: String
}

let text = #"""
{
  "code": 200,
  "message": "OK",
  "data": {
    "total": "42",
    "next_page": null,
    "products": [
      { "id": 7, "name": "Notebook", "price": 19.9900 },
      { "id": 8, "name": "Pen", "price": 3.50 }
    ]
  }
}
"""#

// 从完整响应创建根节点，非法 JSON 会在这里抛错。
let json = try await JSON(string: text)
// 状态码是必填项，读取失败时不能用默认值代替。
let code: Int = try json["code"].read()

// 业务成功后再构造商品模型。
if code == 200 {
    let total: Int? = json["data.total"]
    // 页面允许显示空列表，必填列表改用 try decode()。
    let products: [Product] = json["data.products"]
    print(total ?? 0)           // 42
    print(products.map(\.name)) // ["Notebook", "Pen"]
} else {
    print(json["message"].string ?? "Unknown error")
}
```

网络请求已经返回 `Data` 时，直接用 `try await JSON(data: data)`。只有初始化需要 `await`。后续示例沿用上面的 `json` 和 `Product`，可以按顺序接着运行。

## 数据如何流转

输入只需解析一次，所有节点共享同一份文档。图中包含开发中的异步解码方法 `decodeAsync`。

```mermaid
flowchart TB
    accTitle: CryoJSON · 数据如何流转
    accDescr: 校验输入后，各节点共享文档。按需读取字段、解码模型或提取原文。

    Input("原始输入<br/>Data 或 String"):::entry --> Check("校验整份输入<br/>UTF-8 编码<br/>JSON 结构"):::step
    Check -->|通过| Document("创建文档<br/>保留原始字节<br/>建立位置索引"):::step
    Check -.->|无效| Error("✕ 抛出错误"):::error
    Document --> Node("选择节点<br/>按键名、路径<br/>或数组下标"):::select

    Node --> Field("读取字段<br/>下标或 read()"):::step
    Node --> Model("解码模型<br/>decodeAsync<br/>后台解码"):::step
    Node --> Raw("提取原文<br/>rawData<br/>复制原始字节"):::step
    Field --> Value("Int、String 等"):::success
    Model --> Models("模型或模型数组"):::success
    Raw --> Data("独立的 Data"):::success

    linkStyle 0,1,3 stroke:#32AAC5,stroke-width:2px
    linkStyle 2 stroke:#DF7080,stroke-width:2px
    linkStyle 4,5,6 stroke:#9786DD,stroke-width:2px
    linkStyle 7,8,9 stroke:#20AE86,stroke-width:2px

    classDef entry fill:#12364A,stroke:#38A9C4,color:#EAF9FF
    classDef step fill:#142940,stroke:#477DA3,color:#EAF4FF
    classDef select fill:#242D4C,stroke:#9786DD,color:#F3EEFF
    classDef success fill:#103632,stroke:#28B788,color:#79F1C7
    classDef error fill:#392636,stroke:#DF7080,color:#FFB9BE
```

`decodeAsync` 和 `rawData()` 在路径无效时会抛错。读取单个字段时，你可以选择失败后返回默认值、保留 `nil` 或抛错。

## 读取字段

**直接用下标取值，CryoJSON 会按声明的类型转换。** 上例的 `data.total` 是字符串 `"42"`。下面三种写法都能读到整数 `42`，区别在于字段缺失、为 `null` 或无法转换时如何处理。

```swift
// 对比服务器返回 "42" 和 "abc" 时的结果。
let displayTotal: Int = json["data.total"]                // 42，失败时返回 0
let optionalTotal: Int? = json["data.total"]              // 42，失败时返回 nil
let requiredTotal = try json["data.total"].read(Int.self) // 42，失败时抛出 JSONError
```

如果要区分“总数为 0”和“没读到总数”，用 `Int?`。需要知道失败的字段和原因时，用 [`read()`](#处理失败)。

路径从当前节点开始。可以一次写完整条路径，也可以保存常用的中间节点。

```swift
// 保存中间节点，后面的路径从 data 开始。
let page = json["data"]
let first = page["products"][0]

// 同一个节点可以按不同类型读取字段。
let name: String = first["name"]                  // "Notebook"
let id: String? = first["id"]                     // "7"
let count: Int? = page["total"]                   // 42
let price = json["data.products.0.price"].decimal // 19.99
```

数组下标从 0 开始。键名本身包含点号或为空时，用 `[key:]` 按原样查找。

```swift
let labels = try await JSON(string: #"{"user.name":"Alias","user":{"name":"Mia"}}"#)
// 普通下标把点号当分隔符，key: 保留键名中的点号。
let nested: String = labels["user.name"]        // "Mia"
let literal: String = labels[key: "user.name"]   // "Alias"
```

### 读取链接和基础类型数组

```swift
let assets = try await JSON(string: #"{"avatar":"https://example.com/me.png","ids":["7",8]}"#)
// 直接声明 URL?，也可以用 assets["avatar"].url。
let avatar: URL? = assets["avatar"]
// 由应用提供缺失链接的占位图。
let cover: URL? = assets["cover"] ?? avatar
// 每一项都沿用单个 Int 的转换规则。
let ids: [Int] = assets["ids"]                    // [7, 8]
// 需要知道哪一项失败时，改用严格读取。
let requiredIDs = try assets["ids"].read([Int].self)
```

URL 要求非空字符串，按 Foundation 的 `URL(string:)` 构造，允许相对路径。若头像必须是 HTTPS 地址，还需自行检查 `scheme` 和 `host`。必填链接用 `try assets["avatar"].read(URL.self)`。

## 处理失败

字段缺失、为 `null` 或转换失败时，非可选的数字、字符串和布尔值分别回退到 `0`、`""` 和 `false`。用 `??` 可以指定自己的默认值。

```swift
// 标题缺失时，分别使用默认值、保留 nil 或指定占位文案。
let title: String = json["data.title"]             // ""
let subtitle: String? = json["data.title"]         // nil
let display: String = json["data.title"] ?? "Shop"  // "Shop"

do {
    // 必填字段用 read()，失败时可查看具体路径和原因。
    let required: String = try json["data.title"].read()
    print(required)
} catch let error as JSONError {
    print(error.path)       // ["data", "title"]
    print(error.reason)     // missing
}
```

`JSONError` 会记录字段路径 `path`、失败原因 `reason` 和目标类型 `targetType`。

需要区分服务端明确返回的 `null` 和缺失字段时，直接检查节点。

```swift
// 服务端明确给了 null，另外两次查询则找不到节点。
print(json["data.next_page"].isNull)    // true
print(json["data.title"].isMissing)     // true
print(json["data.products"][99].isMissing) // true
```

## 数组与模型

### 按声明类型读取模型

```swift
// 单个模型没有通用默认值，越界或解码失败时得到 nil。
let featured: Product? = json["data.products"][0]
// 非可选数组失败时为 []，可选数组可以区分失败和真正的空列表。
let visible: [Product] = json["data.products"]
let fetched: [Product]? = json["data.products"]
// 没有新数据时，使用应用提供的上一页。
let restored: [Product] = json["data.missing"] ?? visible
```

标量数组和模型数组都要求每项有效。任何一项失败，整个数组按声明回退，不会丢掉某行或用零填充。合法的 `[]` 会保留，使用 `??` 时也不会触发回退。单个 URL 或模型请用可选类型、`??` 或严格读取，SDK 不会生成占位地址或模型。

### 只取一列，或解码整页

```swift
let list = json["data.products"]
// 只取名称时，跳过没有可读名称的行。
let names = list.array?.compactMap { $0["name"].string } // ["Notebook", "Pen"]
// 同一个模型可以解码单行，也可以解码整页。
let product = try list[0].decode(Product.self)
let all = try list.decode([Product].self)
```

`.array` 对空数组返回 `[]`，对非数组返回 `nil`。这里的 `compactMap` 会跳过取不到名称的行。如果每行都必须有效，用 `decode([Product].self)`，任一行解码失败都会抛错。

### 使用自己的 JSONDecoder

下标使用响应中的原始键。解码器的键转换策略只作用于选中节点内部。

```swift
struct Stock: Decodable { let itemId: Int }

let inventory = try await JSON(string: #"{"stock_list":[{"item_id":7}]}"#)
let decoder = JSONDecoder()
// 只转换数组内部的 item_id，外层仍用 stock_list。
decoder.keyDecodingStrategy = .convertFromSnakeCase

let stock: [Stock] = try inventory["stock_list"].decode(using: decoder)
print(stock[0].itemId) // 7
```

`stock_list` 数组是解码根。首行的 `codingPath` 从下标 0 开始。节点定位失败会抛出 `JSONError`，原生解码器抛出的错误原样传递。

### 字段改名、默认值与编码

模型遵循 `CryoJSONCodable` 即可使用内置默认值。需要改名或自定义默认值时，只列出特殊字段。下面的接口返回了 `user_id`，缺少 `name` 和 `active`，且 `timeout_s` 是 null。

```swift
struct Settings: CryoJSONCodable {
    let id: Int
    let name: String
    let active: Bool
    var timeout: Int
    let avatar: URL?
    let token: String?

    // Swift 自动生成 CodingKeys，点语法可以检查属性名。
    static let mapping = JSONMapping.keys(CodingKeys.self, [
        .id: "user_id",
        .name: .fallback("Guest"),
        .timeout: .key("timeout_s").fallback(30),
        .avatar: .encodeNull,
        .token: .ignoreEncoding
    ])
}

let response = try await JSON(string: #"{"settings":{"user_id":7,"timeout_s":null,"token":"demo"}}"#)
// 用严格读取保留类型错误，缺失字段仍按模型规则处理。
var settings = try response["settings"].decode(Settings.self)
print(settings.name, settings.active, settings.timeout) // Guest false 30

// 输出模型当前值，沿用服务端键名，不写入 token。
settings.timeout = 60
let payload = try JSON.encode(settings)
let settingsText = try JSON.stringify(settings)
print(settingsText)
```

编码结果如下，键的顺序可能不同。

```json
{"user_id":7,"name":"Guest","active":false,"timeout_s":60,"avatar":null}
```

| 字段情况 | 解码和编码规则 |
| --- | --- |
| 缺失或 `null` | 可选属性为 `nil`。非可选属性优先用类型匹配的 `.fallback(...)`，否则字符串为空串、数字为零、布尔为 false、数组、字典和集合为空 |
| 必填 URL、日期、枚举和其他模型 | 没有通用默认值，缺值时需要 `.fallback(...)`，否则抛错 |
| 类型错误或整数越界 | 不套用默认值。用 `try decode()` 获取错误。数字字符串不会自动转为整数 |
| 输出可选属性 | 默认省略 `nil`，用 `.encodeNull` 显式写入 null。合法的 0、false 和空字符串都会保留 |
| 单向规则 | `.ignoreEncoding` 忽略输出，`.ignoreDecoding` 将输入视为缺失。可组合为 `.key("photo_url").encodeNull` |

`JSON.encode` 和 `JSON.stringify` 同样支持数组和普通 `Encodable`，可用 `using:` 传入 `JSONEncoder`。规则只在 CryoJSON 的读写入口生效。嵌套模型需要各自遵循新协议，普通 `Codable` 分支保留原生行为。字段名按字面匹配，避免将两个属性映射到同一键。请用 `.fallback` 表达缺值规则，SDK 不读取 Swift 属性声明上的初始值。

显式改名时使用系统默认键策略。同时设置 `.convertFromSnakeCase`、`.convertToSnakeCase` 或自定义键转换会抛错，避免把实际存在的字段读成默认值。需要按原文定位的嵌套手动模型也要求默认解码键策略。普通 `Codable` 仍可自行设置键策略。

`.ignoreEncoding` 对 CryoJSON 的映射容器生效。手写编码器若在被忽略字段上创建嵌套容器，整个编码会失败。直接调用系统 `JSONEncoder` 或从普通 `Codable` 父模型编码不会启用这些规则。发送敏感字段前，请检查实际输出。

### 字段需要自定义转换

需要跨层取值、校验金额或把数字 ID 转成字符串时，使用同一协议的 `.manual`，把选中的节点交给自己的初始化器。

```swift
struct PriceTag: CryoJSONCodable {
    // 手动读取整个节点，编码仍然使用 Codable。
    static let mapping = JSONMapping.manual { PriceTag(json: $0) }

    let id: String
    let price: Decimal

    init?(json: JSON) {
        // 把数字编号读成字符串，价格无效时拒绝这一行。
        guard let id: String = json["id"],
              let price = json["price"].decimal else { return nil }
        self.id = id
        self.price = price
    }
}

// 数组中每个商品都会传给上面的初始化器。
let tags: [PriceTag] = json["data.products"]
if let tag = tags.first { print(tag.id, tag.price) } // 7 19.99
```

手动模型返回 `nil` 时，上例得到空数组。使用 `try json["data.products"].decode([PriceTag].self)` 可以获取首个失败行的下标。模型同时遵循两种协议时，模型下标和 `decode()` 都优先使用 `Decodable`。

## 数字与原文

**金额校验请用 `try read(Decimal.self)`。** 非可选下标在转换失败时返回 0，无法区分非法金额和真实的零元。

```swift
// 用 Decimal 校验数值，用 String 保留尾零。
let amount = try json["data.products.0.price"].read(Decimal.self)
let original: String = json["data.products.0.price"]
print(amount, original) // 19.99 19.9900

// 需要独立的 Data 时，只复制选中的数组。
let bytes = try json["data.products"].rawData()
let items = try JSONDecoder().decode([Product].self, from: bytes)
```

用 `read(Decimal.self)` 严格读取时，超出范围或丢失精度会抛出 `JSONError`，其 `reason` 为 `outOfRange`。用 `String` 可保留数字的尾零和指数写法。`rawData()` 复制选中节点的 JSON 原文，包含字符串引号、转义或数组括号，适合交给其他解码器。

<details>
<summary>支持的类型与转换规则</summary>

- 支持 `String`、`Bool`、`Int`、`Int64`、`UInt`、`UInt64`、`Float`、`Double`、`Decimal`。快捷属性 `.string`、`.bool`、`.int`、`.float`、`.double`、`.decimal` 返回可选值。
- 数字文本必须符合 JSON 数字语法。`" 42"`、`"+42"`、`"42元"` 转换失败。整数拒绝非零小数部分和溢出。布尔支持 `true`、`false`、`0`、`1` 和对应文本。
- 原生模型里的 `Decimal` 遵循 Foundation 的精度规则，超长数字可能舍入。业务小数位数和取值范围由应用校验。

</details>

**数值边界**　使用默认键策略时，`CryoJSONCodable` 的整数字段会拒绝非整数，Decimal 字段拒绝有损舍入，包括集合元素。普通 `Codable` 和自定义键转换下的数字遵循系统规则。某些等值指数写法的系统解析范围不同，例如 `1e128` 可能被拒绝，即使 `10e127` 可以读取。需要完整保留数字时读取字符串原文。`JSON.encode` 和 `JSON.stringify` 不会返回含裸 NaN 的非法 JSON。

## 性能表现

**同一页 194 件商品，外层数据变多，解码要多花多久？**

固定商品数组为 10,107 字节，每条解码 `id`、`title` 和 `price`。在数组前后增加无关的小对象，分别测量初始化和首次解码。下表为耗时中位数，单位为微秒（µs），越低越好。

| 响应大小 | 商品占比 | 初始化 | 定位并解码数组 | 总耗时 |
| ---: | ---: | ---: | ---: | ---: |
| 11,230 B | 90% | 52.29 | 149.46 | 201.75 |
| 20,214 B | 50% | 116.21 | 154.60 | 271.31 |
| 101,070 B | 10% | 426.21 | 155.23 | 581.94 |
| 1,010,700 B | 1% | 4,164.52 | 159.38 | 4,327.88 |

初始化需要检查整个响应。数组内容相同时，额外的字段主要增加初始化耗时，模型解码只处理选中的数组。

> Apple M4 · macOS 27.3 · Swift 6.4.4 · `-O` · 每组 48–240 次。输入为内存中的 Data，不含网络和文件读取。各列独立取中位数，总耗时不一定等于前两列之和。结果仅代表本机样本。

**模型映射的成本**

下表单独测量已初始化文档的读取，以及把模型数组编码到 Data 的耗时。使用同一份归档商品数据，读取 id、title 和 price。映射列将接口的 title 对应到模型的 name。每项单位为微秒。

| 商品数 | 原生模型解码 | 手动读取 | 自动默认值 | 默认值和改名 | 普通编码 | 改名编码 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 20 | 18.42 | 20.79 | 37.21 | 39.38 | 19.38 | 27.21 |
| 194 | 155.75 | 181.35 | 323.58 | 341.31 | 172.46 | 235.48 |
| 1,000 | 781.60 | 940.23 | 1,654.23 | 1,737.46 | 881.69 | 1,207.83 |

同机优化构建。194 条为归档原样，20 条取子集，1,000 条循环扩展。每组预热 10 次，测量 60–200 次，取三轮中位数的中位数。字段适配有额外成本。服务端字段稳定且不需要默认值时，普通 Codable 更快。

## 常见问题

**什么时候直接用 JSONDecoder？**

如果整个响应已经对应一个固定模型，可以直接解码原始 `Data`。需要先取状态码、只解某个子数组或混合处理不同类型的字段时，使用 CryoJSON 更方便。

**只取一个数组时，省下了哪些工作？**

初始化会扫描整份响应，但无需把所有字段都转成 Swift 字典和数组。调用 `json["data.products"].decode()` 时，CryoJSON 根据索引找到数组的字节范围，只把这个范围交给 `JSONDecoder`。同一份响应里还有广告、推荐位等无关数据时，这些内容就不用再交给模型解码器处理。

**初始化是异步的，后续操作会占用主线程吗？**

小文档可能在调用方执行器完成初始化。后续取值和模型转换是同步的，大批量转换请安排到主执行器之外。节点共享原始文档，长期保存时建议提取独立值或模型。

**有哪些兼容性注意事项？**

- 与 SwiftyJSON 同时导入时，用 `CryoJSON.JSON` 区分类型。请尽量使用唯一键，重复键由 CryoJSON 下标取首次出现的值。
- 旧版系统的原生 Decimal 解码可能在溢出时崩溃。低于 iOS 18.4、macOS 15.4、tvOS 18.4 或 watchOS 11.4 时，SDK 会预检选中的原生解码范围。未使用的超大数字也可能导致该节点被拒绝。自行将 `rawData()` 交给 JSONDecoder 会绕过预检。
- 从早期试验版迁移时，初始化加上 `try await`，将 `decodeFragment()` 替换为 `decode()`，外层路径改用原始键名。

[技术架构](ARCHITECTURE.md) · [测试用例](Tests/CryoJSONTests) · [English](README_EN.md)
