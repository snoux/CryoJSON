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
// Decode just the product array without a response wrapper.
let products: [Product] = try json["data.products"].decode()
```

- **Choose the type at the call site.** Read `"42"` as an `Int` or a `String` without walking a chain of dictionaries and casts.
- **Mix dynamic fields with native models.** Check the status code first, then pass just the selected array to `JSONDecoder`. Skip the response and pagination wrappers.
- **Convert values on demand.** CryoJSON validates the full UTF-8 input and records byte ranges during initialization. It converts a field when you read it and can return the original spelling of numbers such as `19.9900`.

[Installation](#installation) · [Quick start](#quick-start) · [Reading fields](#reading-fields) · [Handling failures](#handling-failures) · [Arrays and models](#arrays-and-models) · [Numbers and raw JSON](#numbers-and-raw-json) · [Data flow](#data-flow) · [Performance](#performance) · [FAQ](#faq)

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
    let products: [Product] = try json["data.products"].decode()
    print(total ?? 0)           // 42
    print(products.map(\.name)) // ["Notebook", "Pen"]
} else {
    print(json["message"].string ?? "Unknown error")
}
```

If your networking code already returns `Data`, use `try await JSON(data: data)`. Only initialization requires `await`. The examples below reuse `json` and `Product` and can run in order after the quick start.

## Data flow

All three operations share the document above. Reading the first name does not require building the whole product list.

```mermaid
flowchart TD
    A["Data / String"] --> B["Validate UTF-8 and JSON structure"]
    B --> C["Keep source bytes and index ranges"]
    C --> D["Locate data.products"]
    D -->|"0.name"| E["Read the first name"]
    D -->|"decode()"| F["Select the array byte range"]
    D -->|"rawData()"| G["Copy the raw array"]
    E --> H["String"]
    F --> I["JSONDecoder"] --> J["[Product]"]
    G --> K["Data"]
```

## Reading fields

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

## Handling failures

Here’s what happens when you read the same missing field three ways.

```swift
// Use the default, keep nil or provide your own placeholder.
let title: String = json["data.title"]             // ""
let subtitle: String? = json["data.title"]         // nil
let display = json["data.title"].string ?? "Shop"  // "Shop"

do {
    // Use read() for required fields to get the failing path and reason.
    let required: String = try json["data.title"].read()
    print(required)
} catch let error as JSONError {
    print(error.path)       // ["data", "title"]
    print(error.reason)     // missing
}
```

| Use case | Syntax | Missing, null or invalid value |
| --- | --- | --- |
| Display fallback | `let value: Int = json["count"]` | Numbers default to `0`, strings to `""` and booleans to `false` |
| Optional field | `let value: Int? = json["count"]` or `.int` | `nil` |
| Required field | `try json["count"].read(Int.self)` | Throws `JSONError` with `path`, `reason` and `targetType` |

Inspect the node to distinguish an explicit `null` from an absent field.

```swift
// The server sent null here. The next two lookups find no node.
print(json["data.next_page"].isNull)    // true
print(json["data.title"].isMissing)     // true
print(json["data.products"][99].isMissing) // true
```

## Arrays and models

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

### Customize field conversions

Native `Decodable` models follow Foundation’s type rules. Use `CryoJSONParseable` to convert a numeric ID to a string, validate a price or combine several fields in an initializer.

```swift
struct PriceTag: CryoJSONParseable {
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
let tags = try json["data.products"].decode([PriceTag].self)
print(tags[0].id, tags[0].price) // 7 19.99
```

If the initializer returns `nil`, array decoding stops at that row and the error path includes its index. When a model conforms to both protocols, `decode()` prefers `Decodable`.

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
