import Foundation
import Testing
import CryoJSON

@Test func strictTokenBoundaries() async throws {
    for token in ["1-2", "1.1-2", "1e2-3", "0-1", "01", "1e+", "1.2.3", "false0", "truefalse",
                  "[1, ]", #"{"a":1,}"#, #""\uDEAD""#, #""\uD83D\u0041""#] {
        let input = "{\"code\":200,\"ignored\":[\(token)]}"
        await #expect(throws: DecodingError.self) { try await JSON(string: input) }
    }
    let deep = String(repeating: "[", count: 4096) + String(repeating: "]", count: 4096)
    await #expect(throws: DecodingError.self) { try await JSON(string: deep) }
}

@Test func exactIntegerText() async throws {
    let almostOne = "1." + String(repeating: "0", count: 48) + "1"
    let doc = try await JSON(string: "[\(almostOne),\"\(almostOne)\",9223372036854775807.000000000000000000000000001]")
    #expect(doc[0].int == nil && doc[0].bool == nil)
    #expect(doc[1].int == nil && doc[2].int == nil)
    let list = try await JSON(string: "[1.2300e2,-0,0.1e1,10e-1,1e-1,1e9223372036854775807,1e-9223372036854775808]")
    #expect(list.array?.map { $0.int } == [123,0,1,1,nil,nil,nil])
}

@Test func codingPathScope() async throws {
    struct Item: Decodable {
        let keys: [String]
        init(from decoder: any Decoder) throws {
            keys = decoder.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }
        }
    }
    let doc = try await JSON(string: #"{"data":{"items":[{},{}]}}"#)
    let node = doc["data.items"][1]
    let item: Item = try node.decode()
    #expect(item.keys.isEmpty)
    let envelope: [String: [String: [Item]]] = try doc.decode()
    #expect(envelope["data"]?["items"]?[1].keys == ["data", "items", "1"])
    let list: [Item] = try doc["data.items"].decode()
    #expect(list[1].keys == ["1"])
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let date: Date = try await JSON(string: "[123]")[0].decode(using: decoder)
    #expect(date.timeIntervalSince1970 == 123)
}

@Test func offsetsAndEscapes() async throws {
    let text = #"""
      {"\u0061.b" : [ [], [ 1, -2.50e+1 ], {"":"😀[{,}]\"\\","值":"\uD83D\uDE00"} ],
       "空":[],"x":null,"n":true}
    """#
    var source = Data(repeating: 88, count: 13)
    source.append(Data(text.utf8))
    let json = try await JSON(data: source.dropFirst(13))
    let list = json[key:"a.b"]
    #expect(list[2][key:""].string == "😀[{,}]\"\\")
    #expect(list[2]["值"].string == "😀")
    #expect(list[1][1].int == -25)
    #expect(try list[1].decode([Decimal].self) == [1,-25])
    #expect(list[0].array?.count == 0 && json["空"].array?.count == 0)
    #expect(json["x"].isNull && json["n"].bool == true)
    #expect(list[Int.max].isMissing)
    #expect(list.array?.count == 3)
}

@Test func progressiveConcurrentIndices() async throws {
    let count = 2048
    let data = try JSONEncoder().encode((0..<count).map { ["id": $0, "amount": -$0] })
    let root = try await JSON(data: data)
    #expect(root[0]["id"].int == 0)
    #expect(root[10]["id"].int == 10 && root[5]["id"].int == 5)
    await withTaskGroup(of: Bool.self) { group in
        for i in 0..<256 {
            group.addTask {
                let k = (i * 7919) % count
                let node = root[k]
                return node["id"].int == k && node["amount"].int == -k
                    && (try? node.decode([String: Int].self)["id"]) == k
            }
        }
        for await ok in group { #expect(ok) }
    }
    #expect(root.array?.count == count)
    #expect(root[count].isMissing && root[count-1]["id"].int == count - 1)
}
