import Foundation
import Testing
import CryoJSON

@Test func pageDecimalMatchesNativeRepresentation() async throws {
    let tokens = ["0", "-0", "0.000", "-0.00", "1000", "19.99", "-9.990",
                  "0.0000000000000001", "999999999999999999", "-12345678901234567",
                  "900719925474099.99", "9007199254740993.99", "1e-5", "-1.250e2"]
    let input = Data(("prefix[" + tokens.joined(separator: ",") + "]").utf8).dropFirst(6)
    let expected = try JSONDecoder().decode([Decimal].self, from: input)
    let root = try await JSON(data: input)
    for (i, value) in expected.enumerated() {
        let actual: Decimal = try root[i].read()
        #expect(actual == value && actual.sign == value.sign && actual.exponent == value.exponent)
    }
    let bad = try await JSON(string: #"[null,false,{},"12.00USD","",1e999]"#)
    for i in 0..<6 {
        let displayed: Decimal = bad[i]
        #expect(displayed == 0 && bad[i].decimal == nil)
        #expect(throws: JSONError.self) { try bad[i].read(Decimal.self) }
    }
}

@Test func pageStringsAndInvalidUnselectedEscapes() async throws {
    let text = #"""
    ["","普通文本🎉","é","a\\b","\"\/\b\f\n\r\t","\uD83D\uDE00","\\uD800"]
    """#
    let data = Data(("prefix" + text).utf8).dropFirst(6)
    let expected = try JSONDecoder().decode([String].self, from: data)
    let rows = try #require(try await JSON(data: data).array)
    let actual = try rows.map { Array(try $0.read(String.self).utf8) }
    #expect(actual == expected.map { Array($0.utf8) })
    for invalid in [#"\q"#, #"\v"#, #"\0"#, #"\u12XX"#, #"\n\uD800"#, #"\uDD00"#] {
        let source = #"{"code":200,"unused":["\#(invalid)"]}"#
        await #expect(throws: DecodingError.self) { try await JSON(string: source) }
    }
    await #expect(throws: DecodingError.self) { try await JSON(data: Data([34, 0xc0, 0x80, 34])) }
}

@Test func pagedModelsRetainIndependentRows() async throws {
    struct Row: CryoJSONParseable, Sendable {
        let node: JSON
        let id: Int
        init?(json: JSON) {
            guard let id = json["id"].int, json["last"].int == -id,
                  json["id"].int == id, json["missing"].isMissing else { return nil }
            self.id = id
            node = json
        }
    }
    let padding = String(repeating: "x", count: 112)
    let records = (1...100).map { id in
        #"{"id":\#(id),"title":"\#(padding)","\u0069d":0,"nested":[{"n":\#(id)}],"last":-\#(id)}"#
    }
    let root = try await JSON(string: #"{"data":{"list":[\#(records.joined(separator: ","))]}}"#)
    let rows: [Row] = try root["data.list"].decode()
    #expect(rows.map(\.id) == Array(1...100))
    await withTaskGroup(of: Bool.self) { group in
        for i in 0..<256 {
            group.addTask {
                let row = rows[(i * 37) % rows.count]
                return row.node["last"].int == -row.id && row.node["id"].int == row.id
                    && row.node["nested"][0]["n"].int == row.id
            }
        }
        for await ok in group { #expect(ok) }
    }
    do {
        _ = try rows[42].node["missing"].read(Int.self)
        Issue.record("Expected a missing field")
    } catch let error as JSONError {
        #expect(error.path == ["data", "list", "42", "missing"] && error.reason == .missing)
    }
}
