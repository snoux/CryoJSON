import Foundation
import Testing
import CryoJSON

@Test func indexedRowsKeepPathsAndStrategies() async throws {
    struct Path: Decodable {
        let keys: [String]
        init(from decoder: any Decoder) throws {
            keys = decoder.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }
        }
    }
    let root = try await JSON(string: #"{"order_rows":[[{"item_id":7}],[],null],"a.b":[1]}"#)
    let row = root["order_rows"][0][0]
    #expect(row["item_id"].int == 7)
    #expect(try row["item_id"].decode(Path.self).keys.isEmpty)
    #expect(try row.decode(Path.self).keys.isEmpty)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let remapped = root["orderRows"][0][0]["itemId"]
    #expect(remapped.isMissing)
    #expect(throws: JSONError.self) { try remapped.decode(Int.self, using: decoder) }
    struct Item: Decodable { let itemId: Int }
    #expect(try row.decode(Item.self, using: decoder).itemId == 7)
    let invalid: [(JSON, [String], JSONError.Reason)] = [
        (row["bad"][1], ["order_rows","0","0","bad"], .missing),
        (root["order_rows"][1][0], ["order_rows","1","0"], .outOfBounds),
        (root["order_rows"][2][0], ["order_rows","2"], .null),
        (root[key:"a.b"][0][-1], ["a.b","0","-1"], .invalidPath),
        (row[0], ["order_rows","0","0","0"], .typeMismatch)
    ]
    for (cursor, path, reason) in invalid {
        do {
            _ = try cursor.read(Int.self)
            Issue.record("Expected failure")
        } catch let e as JSONError {
            #expect(e.path == path && e.reason == reason)
        }
    }
}

@Test func smallKeysAndSignedValues() async throws {
    let json = try await JSON(string: #"[{"K":1,"\u212A":2,"a\"b":3,"a.b":4,"":5,"a":[{},","]},{"K":6,"e\u0301":7,"\u0061":8}]"#)
    #expect(json[0]["K"].int == 1 && json[0]["K"].int == 1)
    #expect(json[0][key:"a\"b"].int == 3 && json[0][key:"a.b"].int == 4)
    #expect(json[0][key:""].int == 5 && json[0]["a"][1].string == ",")
    #expect(json[1]["K"].int == 6 && json[1]["é"].int == 7 && json[1]["a"].int == 8)
    let list = try await JSON(string: #"[-0,-1,-999999999,-1000000000,-1.0,-2e3,-1.5,"-5",null,true]"#)
    #expect(list.array?.map { $0.int } == [0,-1,-999999999,-1000000000,-1,-2000,nil,-5,nil,nil])
    #expect(try list[0].read(UInt.self) == 0)
    #expect(list[0].double?.sign == .minus)
    #expect(throws: JSONError.self) { try list[1].read(UInt64.self) }
}

@Test func batchFailureAndRetainedRows() async throws {
    struct Row: CryoJSONParseable {
        let node: JSON
        init?(json: JSON) {
            guard let _: Int = json["id"] else { return nil }
            node = json
        }
    }
    let valid = (0..<129).map { "{\"id\":\($0)}" }.joined(separator: ",")
    let rows = try await JSON(string: "[[\(valid)]]")[0].decode([Row].self)
    #expect(rows.count == 129 && rows[64].node["id"].int == 64 && rows[128].node["id"].int == 128)
    for bad in ["null","{}"] {
        let input = try await JSON(string: "{\"data\":[[\(valid),\(bad),null]]}")
        do {
            _ = try input["data"][0].decode([Row].self)
            Issue.record("Expected row failure")
        } catch let e as JSONError {
            #expect(e.path == ["data","0","129"])
            if bad == "null" { #expect(e.reason == .null) }
            else if case .rejected = e.reason {} else { Issue.record("Expected rejected model") }
        }
    }
}
