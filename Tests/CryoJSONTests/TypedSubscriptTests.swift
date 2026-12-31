import Foundation
import Testing
import CryoJSON

private struct Product: Codable, Equatable {
    let id: Int
}

private struct ManualProduct: CryoJSONCodable {
    static var mapping: JSONMapping { .manual(Self.init(json:)) }
    let id: Int

    init?(json: JSON) {
        guard let id = json["id"].int else { return nil }
        self.id = id
    }
}

private struct AutoProduct: CryoJSONCodable {
    let id: Int

}

@Test func typedURLsAndFallbacks() async throws {
    let json = try await JSON(string: #"{"data":{"avatar":"https://example.com/a.png"},"a.b":"img/a","bad":"","num":2,"none":null}"#)
    let avatar: URL? = json["data.avatar"]
    let relative: URL? = json[key: "a.b"]
    let fallback = try #require(URL(string: "https://example.com/default"))
    let displayed: URL = json["bad"] ?? fallback
    #expect(avatar?.absoluteString == "https://example.com/a.png")
    #expect(avatar == json["data"]["avatar"].url)
    #expect(relative?.relativeString == "img/a")
    #expect(displayed == fallback)
    for (key, reason) in [("bad", JSONError.Reason.invalidFormat), ("num", .typeMismatch),
                          ("none", .null), ("absent", .missing)] {
        let value: URL? = json[key]
        #expect(value == nil)
        do {
            _ = try json[key].read(URL.self)
            Issue.record("Invalid URL accepted")
        } catch let error as JSONError {
            #expect(error.path == [key] && error.reason == reason && error.targetType == "URL")
        }
    }
}

@Test func typedArraysUseScalarConversions() async throws {
    let json = try await JSON(string: #"{"items":[["7",8],[9]],"a.b":[19.9900,"3"],"urls":["/a","/b"],"bad":["/a",""]}"#)
    let rows: [[Int]] = json["items"]
    let first: [Int]? = json["items"][0]
    let raw: [String] = json[key: "a.b"]
    let prices: [Decimal]? = json[key: "a.b"]
    let urls: [URL] = json["urls"]
    let invalid: [URL]? = json["bad"]
    #expect(rows == [[7, 8], [9]] && first == [7, 8])
    #expect(raw == ["19.9900", "3"] && prices == [Decimal(1999) / 100, 3])
    #expect(urls.map(\.relativeString) == ["/a", "/b"] && invalid == nil)
    #expect(try json["items"].read([[Int]].self) == rows)
}

@Test func scalarArrayFailureKeepsFirstInvalidPath() async throws {
    let json = try await JSON(string: #"{"data":[[1,2],[3,340282366920938463463374607431768211456,4]]}"#)
    let amounts: [[Decimal]] = json["data"]
    let optional: [[Decimal]]? = json["data"]
    let custom: [[Decimal]] = json["data"] ?? [[1]]
    #expect(amounts.isEmpty && optional == nil && custom == [[1]])
    do {
        _ = try json["data"].read([[Decimal]].self)
        Issue.record("Accepted a rounded amount")
    } catch let error as JSONError {
        #expect(error.path == ["data", "1", "1"] && error.reason == .outOfRange)
        #expect(error.targetType == "Decimal")
    }
}

@Test func typedModelsAndLiteralKeys() async throws {
    let json = try await JSON(string: #"{"data":{"one":{"id":7}},"a.b":[{"id":1},{"id":2}],"groups":[[{"id":3}]]}"#)
    let node = json["data.one"]
    let product: Product? = json["data.one"]
    let manual: ManualProduct? = json["data"]["one"]
    let automatic: AutoProduct? = json["data.one"]
    let products: [Product] = json[key: "a.b"]
    let custom: [ManualProduct]? = json[key: "a.b"]
    let both: [AutoProduct] = json[key: "a.b"]
    let group: [Product] = json["groups"][0]
    let member: ManualProduct? = json[key: "a.b"][1]
    #expect(node["id"].int == 7 && product?.id == 7 && manual?.id == 7 && automatic?.id == 7)
    #expect(products.map(\.id) == [1, 2] && custom?.map(\.id) == [1, 2])
    #expect(both.map(\.id) == [1, 2] && group.first?.id == 3 && member?.id == 2)
}

@Test func typedArrayDefaultsAndStrictFailures() async throws {
    let json = try await JSON(string: #"{"rows":[{"id":7},{"id":false}],"empty":[],"null":null,"wrong":3}"#)
    let empty: [Product]? = json["empty"]
    let manualEmpty: [ManualProduct]? = json["empty"]
    #expect(empty == [] && manualEmpty?.count == 0)
    for key in ["missing", "rows", "null", "wrong"] {
        let native: [Product] = json[key]
        let optional: [Product]? = json[key]
        let manual: [ManualProduct] = json[key]
        let optionalManual: [ManualProduct]? = json[key]
        let fallback: [Product] = json[key] ?? [Product(id: 9)]
        #expect(native.isEmpty && manual.isEmpty && optional == nil && optionalManual == nil)
        #expect(fallback == [Product(id: 9)])
    }
    do {
        _ = try json["rows"].decode([ManualProduct].self)
        Issue.record("Bad manual row accepted")
    } catch let error as JSONError {
        #expect(error.path == ["rows", "1"])
    }
    do {
        _ = try json["rows"].decode([Product].self)
        Issue.record("Bad native row accepted")
    } catch DecodingError.typeMismatch(_, let context) {
        #expect(context.codingPath.first?.intValue == 1 && context.codingPath.last?.stringValue == "id")
    }
}

@Test func chainedIndicesKeepUsingJSONNavigation() async throws {
    let json = try await JSON(string: #"{"rows":[{"id":7}],"ids":["4"],"urls":["/a"]}"#)
    for index in [-1, 1, Int.max] {
        let row: Product? = json["rows"][index]
        let manual: ManualProduct? = json["rows"][index]
        let fallback: Product = json["rows"][index] ?? Product(id: 9)
        let url: URL? = json["urls"][index]
        let id: Int = json["ids"][index]
        let nested: Int = json["rows"][index]["id"] ?? 11
        #expect(row == nil && manual == nil && url == nil)
        #expect(fallback.id == 9 && id == 0 && nested == 11)
    }
}
