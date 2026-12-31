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
// 只解码商品数组，不需要外层响应模型。
let products: [Product] = try json["data.products"].decode()
```

- **按声明的类型取值**　同一个 `"42"` 可以读成 `Int` 或 `String`，省去逐层解包和类型转换。
- **动态读取与原生模型混用**　先判断业务状态，再把选中的数组交给 `JSONDecoder`。无需声明外层响应和分页模型。
- **按需转换，保留原文**　初始化时校验整份 UTF-8 输入并记录位置。读取某个字段时才转换它，数字 `19.9900` 也能按原样取回。

[安装](#安装) · [快速上手](#快速上手) · [读取字段](#读取字段) · [处理失败](#处理失败) · [数组与模型](#数组与模型) · [数字与原文](#数字与原文) · [数据如何流转](#数据如何流转) · [性能表现](#性能表现) · [常见问题](#常见问题)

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
    let products: [Product] = try json["data.products"].decode()
    print(total ?? 0)           // 42
    print(products.map(\.name)) // ["Notebook", "Pen"]
} else {
    print(json["message"].string ?? "Unknown error")
}
```

网络请求已经返回 `Data` 时，直接用 `try await JSON(data: data)`。只有初始化需要 `await`。后续示例沿用上面的 `json` 和 `Product`，可以按顺序接着运行。

## 数据如何流转

沿用上面的响应，三个操作共享同一份文档。读取首行名称时，无需先构造整页商品。

```mermaid
flowchart TD
    A["Data / String"] --> B["校验 UTF-8 和 JSON 结构"]
    B --> C["保留原始字节，建立位置索引"]
    C --> D["定位 data.products"]
    D -->|"0.name"| E["读取首行名称"]
    D -->|"decode()"| F["选中数组的字节范围"]
    D -->|"rawData()"| G["复制数组原文"]
    E --> H["String"]
    F --> I["JSONDecoder"] --> J["[Product]"]
    G --> K["Data"]
```

## 读取字段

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

## 处理失败

用同一个缺失的字段，看三种读取方式的区别。

```swift
// 标题缺失时，分别使用默认值、保留 nil 或指定占位文案。
let title: String = json["data.title"]             // ""
let subtitle: String? = json["data.title"]         // nil
let display = json["data.title"].string ?? "Shop"  // "Shop"

do {
    // 必填字段用 read()，失败时可查看具体路径和原因。
    let required: String = try json["data.title"].read()
    print(required)
} catch let error as JSONError {
    print(error.path)       // ["data", "title"]
    print(error.reason)     // missing
}
```

| 用途 | 写法 | 缺失、null 或转换失败 |
| --- | --- | --- |
| 页面展示 | `let value: Int = json["count"]` | 数字为 `0`，字符串为 `""`，布尔为 `false` |
| 可选字段 | `let value: Int? = json["count"]` 或 `.int` | `nil` |
| 必填字段 | `try json["count"].read(Int.self)` | 抛出 `JSONError`，可检查 `path`、`reason` 和 `targetType` |

需要区分服务端明确返回的 `null` 和缺失字段时，直接检查节点。

```swift
// 服务端明确给了 null，另外两次查询则找不到节点。
print(json["data.next_page"].isNull)    // true
print(json["data.title"].isMissing)     // true
print(json["data.products"][99].isMissing) // true
```

## 数组与模型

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

### 字段需要自定义转换

原生 `Decodable` 遵循系统类型规则。如果需要把数字 ID 转成字符串、校验金额，或在初始化时组合多个字段，可以实现 `CryoJSONParseable`。

```swift
struct PriceTag: CryoJSONParseable {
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
let tags = try json["data.products"].decode([PriceTag].self)
print(tags[0].id, tags[0].price) // 7 19.99
```

手动模型返回 `nil` 时，数组解码在该行停止，错误路径包含下标。模型同时遵循两种协议时，`decode()` 优先使用 `Decodable`。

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
