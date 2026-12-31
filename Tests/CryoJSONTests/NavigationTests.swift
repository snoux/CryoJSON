import Foundation
import Testing
import CryoJSON

@Test func sparseBlocksAndJumps() async throws {
    let padding = String(repeating: "[]{} 中", count: 200)
    let inner = (0..<130).map(String.init).joined(separator: ", \n")
    let row = #"{ "a": [\#(inner)], "tag": {"text":"\#(padding)"}, "n": "#
    let rows = (0..<131).map { row + String($0) + " }" }.joined(separator: " , \n ")
    let source = Data(("xxxx\u{feff}  {\"rows\":[ " + rows + " ]}  ").utf8)
    let list = try await JSON(data: source.dropFirst(4))["rows"]
    for k in [130, 0, 63, 127, 65, 128, 64, 129] {
        let node = list[k]
        #expect(node["n"].int == k)
        #expect(node["a"][128].int == 128)
        #expect(node["tag.text"].string == padding)
        #expect(node["a"][130].isMissing)
    }
    #expect(list[131].isMissing && list[Int.max].isMissing)
    #expect(list.array?.compactMap { $0["n"].int } == Array(0..<131))
    for n in [0, 1, 63, 64, 65, 127, 128, 129] {
        let array = try await JSON(string: "[" + (0..<n).map(String.init).joined(separator: " , ") + "]")
        #expect(array[n].isMissing && array.array?.count == n)
        if n > 0 { #expect(array[n-1].int == n-1) }
    }
}

@Test func sequentialPaths() async throws {
    struct Location: Decodable {
        let keys: [String]
        init(from decoder: any Decoder) throws {
            keys = decoder.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }
        }
    }
    struct Saved: CryoJSONParseable {
        let value: JSON
        init?(json: JSON) { value = json }
    }
    let json = try await JSON(string: #"{"a.b":[{},{"x":[null,{"n":12}]}]}"#)
    let saved = try json[key: "a.b"].decode([Saved].self)
    let items = try #require(saved.last?.value["x"].array)
    #expect(items[1]["n"].int == 12)
    #expect(try items[1]["n"].decode(Location.self).keys.isEmpty)
    #expect(try items[1].decode(Location.self).keys.isEmpty)
    for (cursor, path) in [(items[0]["bad"], ["a.b","1","x","0"]),
                           (items[1]["bad.x"], ["a.b","1","x","1","bad"]),
                           (items[1]["n.no"], ["a.b","1","x","1","n","no"])] {
        do {
            _ = try cursor.read(Int.self)
            Issue.record("Missing path failure")
        } catch let error as JSONError { #expect(error.path == path) }
    }
    do {
        _ = try saved[1].value["x"].decode([Saved].self)
        Issue.record("Expected null")
    } catch let error as JSONError {
        #expect(error.path == ["a.b","1","x","0"] && error.reason == .null)
    }
}

@Test func progressiveObjects() async throws {
    for count in [0, 96, 1200] {
        let pad = String(repeating: "x", count: count)
        let node = try await JSON(string: #"[{"a":1,"a":2,"b":"\#(pad)","\u0061":3,"e\u0301":4,"":5,"c":6}]"#)[0]
        #expect(node["b"].string == pad)
        #expect(node["a"].int == 1 && node["é"].int == 4)
        #expect(node["absent"].isMissing && node["c"].int == 6)
        #expect(node[key: ""].int == 5 && node["a"].int == 1)
    }
}

@Test func maskBoundaries() async throws {
    for length in 0...80 {
        let prefix = String(repeating: "x", count: length)
        for suffix in [#"\"[}]{,"#, #"\\\"}"#, #"\\\\]"#, #"\uD83D\uDE00"#, #"\n\t"#, "雪🎉"] {
            let text = "[{\"v\":\"" + prefix + suffix + "\",\"n\":2}, {\"n\":3}]"
            var data = Data(repeating: 32, count: length % 16)
            data.append(contentsOf: text.utf8)
            let root = try await JSON(data: data.dropFirst(length % 16))
            let rows = try #require(root.array)
            #expect(rows.count == 2 && rows[0]["n"].int == 2 && rows[1]["n"].int == 3)
            let expected = try JSONDecoder().decode(String.self, from: Data(("\"" + prefix + suffix + "\"").utf8))
            #expect(root[0]["v"].string == expected)
        }
        for suffix in [#"\q"#, #"\uD800"#, "\u{1f}", "\n", #"\u000G"#] {
            let text = "{\"ok\":1,\"ignored\":[\"" + prefix + suffix + "\"]}"
            await #expect(throws: DecodingError.self) { try await JSON(string: text) }
        }
    }
}

@Test func longGapsAndEscapedKeys() async throws {
    // Exercise every SIMD lane after a long gap, including the last partial block.
    // 长空白后让边界落入不同向量位置，并覆盖末尾不足一块的情况。
    for gap in 32...96 {
        let spaces = String(repeating: " ", count: gap)
        let prefix = String(repeating: "键", count: 24)
        let key = prefix + #"\u0061"#
        let text = #"[{\#(spaces)"\#(key)":\#(spaces)[\#(spaces){"x":"[}\"[]"}\#(spaces)]\#(spaces)},{"n":1}]"#
        let list = try await JSON(string: text)
        let rows = try #require(list.array)
        #expect(rows.count == 2 && list[1]["n"].int == 1)
        #expect(rows[0][key: prefix + "a"][0]["x"].string == #"[}"[]"#)
        #expect(list[0][key: prefix + "a"].array?.count == 1)
    }
}

@Test func sharedObjectIndex() async throws {
    let fields = (0..<512).map { "\"key\($0)\":\($0)" }.joined(separator: ",")
    let node = try await JSON(string: "[{\(fields)}]")[0]
    await withTaskGroup(of: Bool.self) { group in
        for i in 0..<512 {
            group.addTask {
                let k = (i * 23) % 512
                return node["key\(k)"].int == k && node["absent"].isMissing
            }
        }
        for await ok in group { #expect(ok) }
    }
}

@Test func combiningMarkAfterPathSeparator() async throws {
    let root = try await JSON(string: #"{"a":{"\u0301b":3},"a.\u0301b":9}"#)
    let path = "a.\u{301}b"
    #expect(root[path].int == 3)
    #expect(try root[path].decode(Int.self) == 3)
    #expect(root[key: path].int == 9)
    #expect(root["a"][key: "\u{301}b"].int == 3)
}
