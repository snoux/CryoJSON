# CryoJSON

**Read nested JSON in Swift and define models only for the parts you need.**

[简体中文](README.md) · English

A store endpoint returns a status code, pagination metadata and a list of products. To show the total and the products, all you need is a `Product` model.

```swift
// Initialize once with the Data returned by your network request.
let json = try await JSON(data: data)

// Read the string count as an optional integer.
let total: Int? = json["data.total"]
let firstName: String? = json["data.products.0.name"]
// Decode just the product array. Show an empty list if decoding fails.
let products: [Product] = json["data.products"]
```

- **Choose the type at the call site.** Read `"42"` as an `Int` or a `String` without walking a chain of dictionaries and casts.
- **Mix dynamic fields with native models.** Check the status code first, then pass just the selected array to `JSONDecoder`. Skip the response and pagination wrappers.
- **Reuse key mappings in both directions.** With `CryoJSONCodable`, list only special fields. `JSON.encode` writes the wire keys back.
- **Convert values on demand.** CryoJSON validates the full UTF-8 input and records byte ranges during initialization. It converts a field when you read it and can return the original spelling of numbers such as `19.9900`.

[Installation](#installation) · [Quick start](#quick-start) · [Reading fields](#reading-fields) · [Handling failures](#handling-failures) · [Arrays and models](#arrays-and-models) · [Mapping and encoding](#rename-fields-supply-defaults-and-encode) · [Numbers and raw JSON](#numbers-and-raw-json) · [Data flow](#data-flow) · [Performance](#performance) · [FAQ](#faq)

## Installation

Install with Swift Package Manager. CryoJSON has no third-party dependencies. It requires **Swift tools 6.4+** and supports iOS 17+, macOS 14+, tvOS 17+ and watchOS 10+.

In Xcode, open **File → Add Package Dependencies**, paste the URL below, select **Branch**, enter `develop` and add the `CryoJSON` product to your app target.

```text
https://github.com/snoux/CryoJSON.git
```

There is no tagged release yet. The development branch changes as work continues.

<details>
<summary>Using Package.swift</summary>

Add this entry to the package’s `dependencies` array.

```swift
// Track the development branch until a release is tagged.
.package(url: "https://github.com/snoux/CryoJSON.git", branch: "develop")
```

Add the product to your target’s `dependencies` array.

```swift
// Link the library to the target that imports it.
.product(name: "CryoJSON", package: "CryoJSON")
```

</details>

## Quick start

Paste this example into `main.swift` in a Swift executable. In an app, put the imports at the top of the file and the rest inside an `async throws` function.

```swift
import Foundation
import CryoJSON

// Model only the list fields. Read the price separately below.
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

// Create the root node. Invalid JSON throws here.
let json = try await JSON(string: text)
// Require a valid status code instead of falling back to zero.
let code: Int = try json["code"].read()

// Build product models only after the business check passes.
if code == 200 {
    let total: Int? = json["data.total"]
    // Use try decode() if the list is required.
    let products: [Product] = json["data.products"]
    print(total ?? 0)           // 42
    print(products.map(\.name)) // ["Notebook", "Pen"]
} else {
    print(json["message"].string ?? "Unknown error")
}
```

If your networking code already returns `Data`, use `try await JSON(data: data)`. Only initialization requires `await`. The examples below reuse `json` and `Product` and can run in order after the quick start.

## Data flow

Parse the input once. All nodes share one document. The diagram includes a preview of `decodeAsync` for background model decoding.

```mermaid
flowchart TB
    accTitle: CryoJSON · Data flow
    accDescr: Validate the input once and share the document across nodes. Read a field, decode a model or copy raw JSON.

    Input("Input<br/>Data or String"):::entry --> Check("Validate input<br/>UTF-8 and<br/>JSON syntax"):::step
    Check -->|Valid| Document("Build document<br/>Keep bytes<br/>and their index"):::step
    Check -.->|Invalid| Error("✕ Throw"):::error
    Document --> Node("Select a node<br/>By key, path<br/>or array index"):::select

    Node --> Field("Read a field<br/>Subscript or<br/>read()"):::step
    Node --> Model("Decode models<br/>decodeAsync<br/>Off main actor"):::step
    Node --> Raw("Copy raw JSON<br/>rawData<br/>Selected bytes"):::step
    Field --> Value("Int, String, etc."):::success
    Model --> Models("Model or array"):::success
    Raw --> Data("Data copy"):::success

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

Both `decodeAsync` and `rawData()` throw on an invalid path. When reading a field, you can choose a default value, `nil` or an error.

## Reading fields

**Use a subscript and declare the type you want.** CryoJSON converts the string `"42"` at `data.total` to the integer `42` in all three examples. The difference is how each handles a missing field, `null` or a failed conversion.

```swift
// Compare "42" with an invalid value such as "abc".
let displayTotal: Int = json["data.total"]                // 42, or 0 on failure
let optionalTotal: Int? = json["data.total"]              // 42, or nil on failure
let requiredTotal = try json["data.total"].read(Int.self) // 42, or throws JSONError
```

Use `Int?` to distinguish a real zero from an unavailable count. Use [`read()`](#handling-failures) to find out which field failed and why.

Paths start at the current node. Use a dotted path for one lookup or keep a node for several reads.

```swift
// Keep the page node so subsequent paths start at data.
let page = json["data"]
let first = page["products"][0]

// Choose the result type for each field on the same node.
let name: String = first["name"]                  // "Notebook"
let id: String? = first["id"]                     // "7"
let count: Int? = page["total"]                   // 42
let price = json["data.products.0.price"].decimal // 19.99
```

Array indices start at zero. Use `[key:]` for an empty key or a literal key containing a period.

```swift
let labels = try await JSON(string: #"{"user.name":"Alias","user":{"name":"Mia"}}"#)
// A normal subscript splits on dots. Use key: to keep a literal dot.
let nested: String = labels["user.name"]        // "Mia"
let literal: String = labels[key: "user.name"]   // "Alias"
```

### Read URLs and arrays of scalars

```swift
let assets = try await JSON(string: #"{"avatar":"https://example.com/me.png","ids":["7",8]}"#)
// Declare URL? or use assets["avatar"].url.
let avatar: URL? = assets["avatar"]
// Let the app choose a fallback for a missing link.
let cover: URL? = assets["cover"] ?? avatar
// Each element follows the same conversion rules as a single Int.
let ids: [Int] = assets["ids"]                    // [7, 8]
// Use a strict read to find the first invalid index.
let requiredIDs = try assets["ids"].read([Int].self)
```

URLs require a nonempty string accepted by Foundation’s `URL(string:)`. Relative paths are valid. Check `scheme` and `host` if avatars must use HTTPS. For a required link, use `try assets["avatar"].read(URL.self)`.

## Handling failures

When a field is missing, null or invalid, nonoptional numbers default to `0`, strings to `""` and booleans to `false`. Use `??` to supply your own default.

```swift
// Use the default, keep nil or provide your own placeholder.
let title: String = json["data.title"]             // ""
let subtitle: String? = json["data.title"]         // nil
let display: String = json["data.title"] ?? "Shop"  // "Shop"

do {
    // Use read() for required fields to get the failing path and reason.
    let required: String = try json["data.title"].read()
    print(required)
} catch let error as JSONError {
    print(error.path)       // ["data", "title"]
    print(error.reason)     // missing
}
```

`JSONError` identifies the field with `path`, explains the failure with `reason` and records the requested type in `targetType`.

Inspect the node to distinguish an explicit `null` from an absent field.

```swift
// The server sent null here. The next two lookups find no node.
print(json["data.next_page"].isNull)    // true
print(json["data.title"].isMissing)     // true
print(json["data.products"][99].isMissing) // true
```

## Arrays and models

### Read models by declaring the result type

```swift
// A single model has no universal default. An invalid row or index gives nil.
let featured: Product? = json["data.products"][0]
// A failed read gives [] for a nonoptional array. An optional array distinguishes failure from an empty list.
let visible: [Product] = json["data.products"]
let fetched: [Product]? = json["data.products"]
// Use the previous page when the new list is missing.
let restored: [Product] = json["data.missing"] ?? visible
```

Scalar and model arrays require every element to be valid. If one element fails, the whole array falls back without dropping rows or inserting zeros. A valid `[]` stays empty even with `??`. For a single URL or model, use an optional, supply a fallback with `??`, or read strictly. CryoJSON supplies no placeholder URL or model.

### Read one column or decode the whole page

```swift
let list = json["data.products"]
// Skip rows without a readable name when collecting names.
let names = list.array?.compactMap { $0["name"].string } // ["Notebook", "Pen"]
// Decode one row or the whole page with the same model.
let product = try list[0].decode(Product.self)
let all = try list.decode([Product].self)
```

`.array` returns `[]` for an empty array and `nil` for a non-array. The `compactMap` above skips rows without a readable name. If every row must be valid, use `decode([Product].self)`. A single invalid row makes the call throw.

### Supply your own JSONDecoder

Select the node by its original key. The decoder’s key strategy applies only inside that node.

```swift
struct Stock: Decodable { let itemId: Int }

let inventory = try await JSON(string: #"{"stock_list":[{"item_id":7}]}"#)
let decoder = JSONDecoder()
// Map item_id inside the array. Keep stock_list in the outer path.
decoder.keyDecodingStrategy = .convertFromSnakeCase

let stock: [Stock] = try inventory["stock_list"].decode(using: decoder)
print(stock[0].itemId) // 7
```

The `stock_list` array is the decoding root. The first row’s `codingPath` starts at index 0. CryoJSON throws `JSONError` if it cannot locate the node and passes through errors thrown by the native decoder.

### Rename fields, supply defaults and encode

Adopt `CryoJSONCodable` for built-in defaults. Only list fields that need a special rule. Here the response contains `user_id`, omits `name` and `active`, and sets `timeout_s` to null.

```swift
struct Settings: CryoJSONCodable {
    let id: Int
    let name: String
    let active: Bool
    var timeout: Int
    let avatar: URL?
    let token: String?

    // Swift synthesizes CodingKeys and checks the property names.
    static let mapping = JSONMapping.keys(CodingKeys.self, [
        .id: "user_id",
        .name: .fallback("Guest"),
        .timeout: .key("timeout_s").fallback(30),
        .avatar: .encodeNull,
        .token: .ignoreEncoding
    ])
}

let response = try await JSON(string: #"{"settings":{"user_id":7,"timeout_s":null,"token":"demo"}}"#)
// Strict decoding reports type errors and still applies field defaults.
var settings = try response["settings"].decode(Settings.self)
print(settings.name, settings.active, settings.timeout) // Guest false 30

// Encode current values with the wire keys and omit the token.
settings.timeout = 60
let payload = try JSON.encode(settings)
let settingsText = try JSON.stringify(settings)
print(settingsText)
```

The encoded object may have a different key order.

```json
{"user_id":7,"name":"Guest","active":false,"timeout_s":60,"avatar":null}
```

| Field | Decoding and encoding rules |
| --- | --- |
| Missing or `null` | Optionals stay `nil`. Other fields use a type-matched `.fallback(...)` first, then an empty string, zero, false or an empty array, dictionary or set |
| Required URL, date, enum or other model | Supply a fallback or a missing value throws |
| Type mismatch or integer overflow | No fallback. Use `try decode()` for the error. Quoted numbers do not automatically become integers |
| Optional output | Omit `nil` by default or use `.encodeNull` to write null. Zero, false and empty strings are preserved |
| One-way rules | `.ignoreEncoding` omits output. `.ignoreDecoding` treats input as absent. Rules can be combined, as in `.key("photo_url").encodeNull` |

`JSON.encode` and `JSON.stringify` also accept arrays and plain `Encodable` values. Pass an optional `JSONEncoder` with `using:`. Rules apply through CryoJSON entry points only. Opt in each nested model separately. Plain `Codable` branches retain Foundation behavior. Map keys literally and keep wire names unique. Use `.fallback` for missing fields. The SDK does not read Swift property initializers.

Use the default key strategy with explicit aliases. Combining aliases with `.convertFromSnakeCase`, `.convertToSnakeCase` or a custom key transform throws to prevent silent defaults. Nested manual models also need original decoding keys. Plain `Codable` supports custom key strategies as usual.

`.ignoreEncoding` applies inside CryoJSON mapping containers. Creating a nested encoding container on an ignored field fails the whole operation. Calling `JSONEncoder` directly or encoding through a plain `Codable` parent bypasses mapping rules. Check the actual output before sending sensitive fields.

### Customize field conversions

Use `.manual` on the same protocol for cross-level reads, amount validation or converting numeric IDs to strings. The initializer receives the selected cursor.

```swift
struct PriceTag: CryoJSONCodable {
    // Read the whole node manually and keep Codable encoding.
    static let mapping = JSONMapping.manual { PriceTag(json: $0) }

    let id: String
    let price: Decimal

    init?(json: JSON) {
        // Read the numeric ID as text and reject an invalid price.
        guard let id: String = json["id"],
              let price = json["price"].decimal else { return nil }
        self.id = id
        self.price = price
    }
}

// Pass each product to the initializer above.
let tags: [PriceTag] = json["data.products"]
if let tag = tags.first { print(tag.id, tag.price) } // 7 19.99
```

If the initializer returns `nil`, the example returns an empty array. Use `try json["data.products"].decode([PriceTag].self)` to get the first failing index. Manual initialization controls input only. The model’s `Encodable` implementation controls output. Use `try list.mapRows { ... }` for results that retain cursors or do not conform to Codable.

## Numbers and raw JSON

**Validate amounts with `try read(Decimal.self)`.** A nonoptional subscript returns zero on failure, so it cannot distinguish an invalid price from a free item.

```swift
// Validate the decimal value and keep trailing zeros in the string.
let amount = try json["data.products.0.price"].read(Decimal.self)
let original: String = json["data.products.0.price"]
print(amount, original) // 19.99 19.9900

// Copy just the selected array when you need independent Data.
let bytes = try json["data.products"].rawData()
let items = try JSONDecoder().decode([Product].self, from: bytes)
```

On overflow or loss of precision, `read(Decimal.self)` throws a `JSONError` with the reason `outOfRange`. Read a number as `String` to preserve trailing zeros and exponent notation. `rawData()` copies the selected JSON value, including quotes, escapes or array brackets, for use with another decoder.

<details>
<summary>Supported types and conversion rules</summary>

- Supported types are `String`, `Bool`, `Int`, `Int64`, `UInt`, `UInt64`, `Float`, `Double` and `Decimal`. The convenience properties `.string`, `.bool`, `.int`, `.float`, `.double` and `.decimal` return optionals.
- Numeric strings must follow JSON number syntax. Values such as `" 42"`, `"+42"` and `"42 USD"` fail conversion. Integers reject nonzero fractional parts and overflow. Booleans accept `true`, `false`, `0`, `1` and their string equivalents.
- Foundation may round long numbers in native `Decimal` properties. Check business rules such as scale and allowed ranges in your app.

</details>

**Numeric limits**　With default keys, `CryoJSONCodable` rejects fractional integers and lossy Decimal conversions, including collection elements. Plain `Codable` and transformed keys retain Foundation’s number handling. Foundation may reject `1e128` even when it accepts the equivalent `10e127`. Read the original digits as a string to keep their exact spelling. `JSON.encode` and `JSON.stringify` reject invalid JSON containing a bare NaN.

## Performance

**How much does a larger response affect the same 194 products?**

The product array stays at 10,107 bytes. Each row decodes `id`, `title` and `price`. We added unrelated small objects before and after the array. Times are medians in microseconds (µs). Lower is better.

| Response size | Array share | Initialization | Select and decode | Total |
| ---: | ---: | ---: | ---: | ---: |
| 11,230 B | 90% | 52.29 | 149.46 | 201.75 |
| 20,214 B | 50% | 116.21 | 154.60 | 271.31 |
| 101,070 B | 10% | 426.21 | 155.23 | 581.94 |
| 1,010,700 B | 1% | 4,164.52 | 159.38 | 4,327.88 |

Initialization checks the entire response. With the array held constant, most of the extra time goes into initialization. The model decoder receives only the selected array.

> Apple M4 · macOS 27.3 · Swift 6.4.4 · `-O` · 48–240 samples per case. Inputs were in memory, excluding network and file I/O. Medians are independent, so the two stages may not add up to the total. Results are specific to this setup.

**How much do field rules cost?**

This separate benchmark reads an initialized document and encodes a model array to Data. It uses archived products with id, title and price. The mapped model calls the title field name. Times are in microseconds.

| Rows | Plain decode | Manual read | Automatic defaults | Defaults and alias | Plain encode | Mapped encode |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 20 | 18.42 | 20.79 | 37.21 | 39.38 | 19.38 | 27.21 |
| 194 | 155.75 | 181.35 | 323.58 | 341.31 | 172.46 | 235.48 |
| 1,000 | 781.60 | 940.23 | 1,654.23 | 1,737.46 | 881.69 | 1,207.83 |

Optimized build on the same machine. The archive has 194 rows. We took a subset for 20 rows and repeated records for 1,000. Each run used 10 warm-ups and 60–200 timed samples. The table reports the median of three run medians. Plain Codable is faster when keys match and missing fields need no defaults.

## FAQ

**When should I use JSONDecoder directly?**

If you have a fixed model for the entire response, decode the original `Data` directly. CryoJSON is useful when you need to check a status code first, select one array or combine fields with different representations.

**What work does selecting an array save?**

Initialization scans the full response without building a Swift dictionary or array for every container. When you call `json["data.products"].decode()`, CryoJSON locates the array’s byte range in the index and passes only that range to `JSONDecoder`. The model decoder can skip unrelated sections such as ads and recommendations.

**Can a read block the main thread after async initialization?**

Small inputs may be parsed on the caller’s executor. Reads and model conversions are synchronous. Run large batches off the main actor. Nodes share the original document, so extract independent values or models for long-term storage.

**What should I know about compatibility?**

- If you also import SwiftyJSON, qualify the type as `CryoJSON.JSON`. Prefer unique keys. CryoJSON subscripts select the first occurrence of a duplicate key.
- On older systems, native Decimal decoding can crash on overflow. Below iOS 18.4, macOS 15.4, tvOS 18.4 or watchOS 11.4, CryoJSON checks the selected range before native decoding. An oversized number in an unused field may cause rejection of that node. Passing `rawData()` directly to JSONDecoder bypasses this check.
- When migrating from an early prototype, initialize with `try await`, replace `decodeFragment()` with `decode()` and use source keys in outer paths.

[Architecture (Chinese)](ARCHITECTURE.md) · [Tests](Tests/CryoJSONTests) · [简体中文](README.md)
