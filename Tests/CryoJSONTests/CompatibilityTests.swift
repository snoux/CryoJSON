import Foundation
import Testing
import CryoJSON

@Test func acceptsOnlyUTF8JSON() async throws {
    for literal in ["true", "false", "null", "0", "42", #""text""#, "[]", "{}"] {
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian,
                         .utf32LittleEndian, .utf32BigEndian] {
            let data = try #require(literal.data(using: encoding))
            await #expect(throws: DecodingError.self) { try await JSON(data: data) }
        }
        let bom = Data([0xef, 0xbb, 0xbf]) + Data(literal.utf8)
        _ = try await JSON(data: bom)
    }
    let doc = try await JSON(string: #"{"\u0000":"\u0000","ok":true}"#)
    #expect(doc[key: "\0"].string == "\0")
    #expect(doc["ok"].bool == true)
}

@Test func explicitNullAndMissingPaths() async throws {
    let root = try await JSON(string: #"{"data":[null,{"a.b":null},{"a.b":12}]}"#)
    let list = root["data"]
    #expect(list[0].isNull && !list[0].isMissing)
    #expect(list[1][key:"a.b"].isNull && list[1]["a.b"].isMissing)
    #expect(try list[1][key:"a.b"].decode(Int?.self) == nil)
    #expect(try list[2][key:"a.b"].decode(Int?.self) == 12)
    for (node,path,reason) in [(list[3],["data","3"],JSONError.Reason.outOfBounds),
                                (list[0]["x"],["data","0"],.null),
                                (list[2]["absent"],["data","2","absent"],.missing)] {
        do {
            _ = try node.decode(Int?.self)
            Issue.record("Expected a navigation error")
        } catch let e as JSONError {
            #expect(e.path == path && e.reason == reason)
        }
    }
}

@Test func decoderOptionsAtSelectedNodes() async throws {
    struct Entry: Decodable {
        let payload: Data
        let score: Double
        let time: Date
    }
    let doc = try await JSON(string: #"{"items":[{"payload":"AAEC/w==","score":"INF","time":1250}]}"#)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(
        positiveInfinity: "INF", negativeInfinity: "-INF", nan: "NaN")
    let row = doc["items"][0]
    let full = try row.decode(Entry.self, using: decoder)
    let reference = try decoder.decode(Entry.self, from: row.rawData())
    let direct = try row["payload"].decode(Data.self, using: decoder)
    #expect(full.payload == Data([0,1,2,255]) && direct == reference.payload && direct == full.payload)
    #expect(full.score == .infinity && reference.score == full.score)
    #expect(abs(full.time.timeIntervalSince1970 - 1.25) < 0.0001 && full.time == reference.time)
    #expect(row["score"].double == nil)
}

@Test func malformedBodyIsRejectedEvenWhenUnused() async {
    for body in ["[true,]", "[false 0]", "[nullnull]", "[null, ,1]", "[NaN]", "[Infinity]",
                 #"[{"z":"\uDFFF"}]"#, #"[{"z":"\uD800\u0041"}]"#, #"[{"z":"\u12"}]"#,
                 #"[{"z":1.01e-}]"#, "[1, 01]", "[false/*x*/]", "[1]{\"x\":1}"] {
        let input = "{\"ok\":true,\"body\":" + body + "}"
        await #expect(throws: DecodingError.self) { try await JSON(string: input) }
    }
}

@Test func mixedPageThresholdsAndErrorPositions() async throws {
    struct Saved: CryoJSONParseable {
        let row: JSON
        init?(json: JSON) {
            guard json["last"].int != nil && json["first"].int != nil else { return nil }
            row = json
        }
    }
    let lengths = [95,96,97,1023,1024,1025]
    var records: [String] = []
    for i in 0..<130 {
        let size = lengths[i % lengths.count]
        let record = #"{"first":\#(i),"k":"%","last":\#(-i)}"#
        let pad = String(repeating:"x", count:size-record.utf8.count+1)
        records.append(record.replacingOccurrences(of:"%",with:pad))
    }
    let joined = records.joined(separator:", \r\n ")
    let root = try await JSON(string: "{\"rows\":[\(joined)]}")
    let list = root["rows"]
    let models = try list.decode([Saved].self)
    #expect(models.count == 130)
    for i in models.indices.reversed() {
        let node = models[i].row
        #expect(node["first"].int == i && node["last"].int == -i)
        #expect(list[i]["last"].int == -i)
    }
    records[64] = #"{"first":64,"last":"invalid"}"#
    let bad = try await JSON(string: "[" + records.joined(separator:",") + "]")
    do {
        _ = try bad.decode([Saved].self)
        Issue.record("Expected rejection")
    } catch let e as JSONError { #expect(e.path == ["64"]) }
}

@Test func extremeDecimalValuesDoNotTrap() async throws {
    struct Payment: Decodable { let amount: Decimal? }
    struct Receipt: Decodable { let orderInfo: Payment }
    for token in ["1e999", "-1E+999", "1e-129", String(repeating: "9", count: 4096)] {
        let doc = try await JSON(string: """
        {"order_info":{"amount":\(token)},"values":[\(token)],"safe":{"amount":12.5,"1e999":"1e999"}}
        """)
        let field = doc["order_info.amount"]
        let fallback: Decimal = doc["order_info.amount"]
        #expect(fallback == 0 && field.decimal == nil)
        #expect(throws: JSONError.self) { try field.read(Decimal.self) }
        #expect((try? field.decode(Decimal.self)) == nil)
        #expect((try? doc["values"].decode([Decimal].self)) == nil)
        #expect((try? doc["order_info"].decode(Payment.self)) == nil)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        #expect((try? doc.decode(Receipt.self, using: decoder)) == nil)
        #expect(try doc["safe"].decode(Payment.self).amount == 12.5)
        #expect(try doc["safe"].decode(Payment.self, using: decoder).amount == 12.5)
        let scalar = try await JSON(string: token)
        #expect(scalar.decimal == nil)
        #expect((try? scalar.decode(Decimal.self)) == nil)
        #expect(try await JSON(string: "\"\(token)\"").decimal == nil)
    }
}

@Test func leadingBOMInsideStringIsContent() async throws {
    let expected = Array("\u{feff}foo".utf8)
    let root = try await JSON(string: "\u{feff}[\"\u{feff}foo\",\"\\uFEFFfoo\"]")
    for node in try #require(root.array) {
        #expect(node.string?.utf8.elementsEqual(expected) == true)
        #expect(try node.decode(String.self).utf8.elementsEqual(expected))
    }
}

@Test func sourceKeysRemainDistinctWithDecoderStrategy() async throws {
    struct Item: Decodable { let itemId: Int }
    let root = try await JSON(string: #"{"order_data":{"item_id":1},"orderData":{"item_id":2},"other_key":{"item_id":3}}"#)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    for (key, expected) in [("order_data", 1), ("orderData", 2), ("other_key", 3)] {
        #expect(try root[key].decode(Item.self, using: decoder).itemId == expected)
        #expect(try root[key: key].decode(Item.self, using: decoder).itemId == expected)
    }
    do {
        _ = try root["otherKey"].decode(Item.self, using: decoder)
        Issue.record("Decoder strategy unexpectedly renamed an outer key")
    } catch let error as JSONError {
        #expect(error.reason == .missing && error.path == ["otherKey"])
    }
}

@Test func duplicateSourceKeysSelectFirstOccurrence() async throws {
    struct Item: Decodable { let id: Int }
    let fields = #""entry":{"id":1},"entry":{"id":2},"\u0065ntry":{"id":3}"#
    let padding = String(repeating: "x", count: 128)
    let root = try await JSON(string: """
    {\(fields),"small":{\(fields)},"large":{"padding":"\(padding)",\(fields)}}
    """)
    for container in [root, root["small"], root["large"]] {
        #expect(container["entry.id"].int == 1)
        #expect(try container["entry"].decode(Item.self).id == 1)
        #expect(try container["entry"].rawData() == Data(#"{"id":1}"#.utf8))
    }
}
