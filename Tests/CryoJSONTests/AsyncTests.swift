import Foundation
import Testing
import CryoJSON

@Test func rawDataPreservesTokens() async throws {
    let items = [#"{"a": 1}"#, "[2, 3]", #""\u4F60好\/""#, "-0.00", "true", "false", "null"]
    let source = "[" + items.joined(separator: ",\n ") + "]"
    let data = Data(("skip\u{feff}  " + source + "\n").utf8).dropFirst(4)
    let root = try await JSON(data: data)
    #expect(try root.rawData() == Data(source.utf8))
    for (index, item) in items.enumerated() {
        let raw = try root[index].rawData()
        #expect(raw.startIndex == 0 && raw == Data(item.utf8))
    }
    #expect(root[2].string == "你好/")
    #expect(throws: JSONError.self) { try root[7].rawData() }
    #expect(throws: JSONError.self) { try root[0]["missing"].rawData() }
}

@Test func exactNumericTextAndDiagnostics() async throws {
    for token in ["19.9900", "-0.00", "1.23E+10", "1e999", String(repeating: "9", count: 4096)] {
        let json = try await JSON(string: "{\"n\":\(token)}")
        let text: String = json["n"]
        #expect(text == token && json["n"].string == token)
        #expect(try json["n"].rawData() == Data(token.utf8))
    }
    let doc = try await JSON(string: #"{"data":{"price":1e999,"value":1e200}}"#)
    #expect(doc["data.value"].double == 1e200)
    do {
        _ = try doc["data.price"].read(Decimal.self)
        Issue.record("Expected overflow")
    } catch let error as JSONError {
        #expect(error.targetType == "Decimal" && error.reason == .outOfRange)
        #expect(error.path == ["data", "price"])
        #expect(error.localizedDescription.contains("String"))
        #expect(!error.localizedDescription.contains("1e999"))
    }
}

@Test func cancelledInitialization() async throws {
    for fromString in [true, false] {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            if fromString { return try await JSON(string: "{}") }
            return try await JSON(data: Data("[]".utf8))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    let valid = try await JSON(string: "1")
    #expect(valid.int == 1)
}

@Test func simultaneousDocuments() async throws {
    try await withThrowingTaskGroup(of: Bool.self) { group in
        for i in 0..<128 {
            group.addTask {
                let root = try await JSON(string: "{\"rows\":[{\"id\":\(i)}]}")
                return root["rows.0.id"].int == i
            }
        }
        for try await ok in group { #expect(ok) }
    }
}

@Test func nativeErrorsUseSelectedRoot() async throws {
    struct Entry: Decodable { let id: Int }
    let root = try await JSON(string: #"{"list":[{"id":"wrong"}]}"#)
    do {
        _ = try root["list"].decode([Entry].self)
        Issue.record("Expected type mismatch")
    } catch DecodingError.typeMismatch(_, let context) {
        #expect(context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue } == ["0","id"])
    }
}

@Test func validationThresholdAndMalformedSuffixes() async throws {
    for size in [65535, 65536, 65537, 1024 * 1024] {
        let template = #"{"s":"","ok":true}"#
        let source = template.replacingOccurrences(of: #""""#, with: "\"" + String(repeating: "x", count: size - template.utf8.count) + "\"")
        #expect(source.utf8.count == size)
        let root = try await JSON(string: source)
        #expect(root["ok"].bool == true)
        #expect(try root.rawData() == Data(source.utf8))
    }
    let pad = String(repeating: " ", count: 65536)
    for invalid in [#"{"ok":tru}"#, "[1 2]", "[1,]", #"{"k":"\uD800"}"#, "truefalse",
                    "[}", #"{"k":"#, #"{"x":[{"n":1e+}]}"#, String(repeating: "[", count: 4096)] {
        await #expect(throws: DecodingError.self) { try await JSON(string: pad + invalid) }
    }
}

@Test func parallelDocumentsStayIndependent() async throws {
    let blob = String(repeating: "x", count: 70000)
    try await withThrowingTaskGroup(of: Bool.self) { group in
        for i in 0..<24 {
            group.addTask {
                let root = try await JSON(string: "{\"blob\":\"\(blob)\",\"id\":\(i)}")
                return root["id"].int == i
            }
        }
        for try await result in group { #expect(result) }
    }
}

@MainActor @Test func mainActorInputBoundaries() async throws {
    for size in [1023, 1024, 1025, 16383, 16384, 16385] {
        for text in ["雪", #"\u96ea"#] {
            let token = "{\"value\":\"\(text)\"}"
            let input = String(repeating: " ", count: size - token.utf8.count) + token
            let data = Data(("skip" + input).utf8).dropFirst(4)
            let a = try await JSON(data: data)
            let b = try await JSON(string: input)
            #expect(a["value"].string == "雪" && b["value"].string == "雪")
            #expect(try a.rawData() == Data(token.utf8))
            #expect(try b.rawData() == Data(token.utf8))
            await #expect(throws: DecodingError.self) { try await JSON(string: String(input.dropLast())) }
        }
    }
}

@Test func callerIsolationAndCancellation() async throws {
    actor Reader {
        func run() async throws -> Int {
            var sum = 0
            for i in 0..<256 {
                let node = try await JSON(string: "{\"v\":\(i)}")
                sum += try node["v"].read(Int.self)
            }
            return sum
        }
    }
    let result = try await Reader().run()
    #expect(result == 32640)
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await JSON(data: Data("{}".utf8))
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@MainActor @Test func repeatedSmallDocuments() async throws {
    let input = Data(#"{"a":1,"a":2,"x":-0.00,"s":"\u96EA"}"#.utf8)
    for _ in 0..<512 {
        let root = try await JSON(data: input)
        #expect(root["a"].int == 1 && root["x"].string == "-0.00" && root["s"].string == "雪")
    }
}
