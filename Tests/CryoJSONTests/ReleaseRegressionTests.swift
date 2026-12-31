import Foundation
import Testing
import CryoJSON

private struct AuditEntry: CryoJSONCodable {
    let count: Int
    static let mapping = JSONMapping.manual { try AuditEntry(json: $0) }

    init(json: JSON) throws {
        count = try json["count"].read()
    }
}

@Test func manualModelsDistinguishNumericKeysFromIndices() async throws {
    let json = try await JSON(string: #"""
    {"pages":[{"0":{"count":"2"},"01":{"count":3},"-1":{"count":4}}],
     "values":{"20":{"count":"21"}}}
    """#)
    let pages = try json["pages"].decode([[String: AuditEntry]].self)
    #expect(pages.first?["0"]?.count == 2 && pages.first?["01"]?.count == 3)
    #expect(pages.first?["-1"]?.count == 4)
    let values = try json["values"].decode([Int: AuditEntry].self)
    #expect(values[20]?.count == 21)
}

@Test func manualNestedFailureKeepsNumericDictionaryKey() async throws {
    struct Dashboard: CryoJSONCodable { let pages: [String: [AuditEntry]] }
    let json = try await JSON(string: #"{"report":{"pages":{"0":[{"count":"x"}]}}}"#)
    do {
        _ = try json["report"].decode(Dashboard.self)
        Issue.record("Accepted malformed count")
    } catch let error as JSONError {
        #expect(error.path == ["report", "pages", "0", "0", "count"])
        #expect(error.reason == .invalidFormat)
    }
}

@Test func conflictingStrategiesCannotTurnRealIDsIntoDefaults() async throws {
    struct Member: CryoJSONCodable {
        let id: Int
        static let mapping = JSONMapping.keys(CodingKeys.self, [.id: "user_id"])
    }
    struct Page: CryoJSONCodable { let users: [Member] }
    struct Plain: Codable { let userId: Int }
    let json = try await JSON(string: #"{"users":[{"user_id":47}]}"#)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    #expect(throws: DecodingError.self) { try json.decode(Page.self, using: decoder) }
    #expect(try json["users"][0].decode(Plain.self, using: decoder).userId == 47)
    let page = try json.decode(Page.self)
    #expect(page.users.first?.id == 47)
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    #expect(throws: EncodingError.self) { try JSON.encode(page, using: encoder) }
    let plain = try await JSON(data: JSON.encode(Plain(userId: 47), using: encoder))
    #expect(plain["user_id"].int == 47)
    let mapped = try await JSON(data: JSON.encode(page))
    #expect(mapped["users.0.user_id"].int == 47)
}

@Test func differentKeyEnumCannotBypassIgnoredFields() async throws {
    struct Member: CryoJSONCodable {
        enum Other: String, CodingKey { case token }
        let token: String
        static let mapping = JSONMapping.keys(Other.self, [.token: .ignoreEncoding])
    }
    let json = try await JSON(string: #"{"token":"test"}"#)
    #expect(throws: DecodingError.self) { try json.decode(Member.self) }
    #expect(throws: EncodingError.self) { try JSON.encode(Member(token: "test")) }
}

@Test func ignoredFieldsCannotBeOpenedAsNestedContainers() async throws {
    struct Account: CryoJSONCodable {
        let token: String
        enum CodingKeys: String, CodingKey { case token }
        enum Nested: String, CodingKey { case value }
        static let mapping = JSONMapping.keys(CodingKeys.self, [.token: .ignoreEncoding.ignoreDecoding])
        init(token: String) { self.token = token }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let nested = try fields.nestedContainer(keyedBy: Nested.self, forKey: .token)
            token = try nested.decode(String.self, forKey: .value)
        }

        func encode(to encoder: any Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            switch token {
            case "list":
                var list = fields.nestedUnkeyedContainer(forKey: .token)
                try list.encode(token)
            case "super":
                try token.encode(to: fields.superEncoder(forKey: .token))
            default:
                var nested = fields.nestedContainer(keyedBy: Nested.self, forKey: .token)
                try nested.encode(token, forKey: .value)
            }
        }
    }
    let json = try await JSON(string: #"{"token":{"value":"test"}}"#)
    #expect(throws: DecodingError.self) { try json.decode(Account.self) }
    for key in ["list", "super", "object"] {
        #expect(throws: EncodingError.self) { try JSON.stringify(Account(token: key)) }
    }
}

@Test func decimalNaNCannotProduceInvalidJSON() throws {
    struct Price: CryoJSONCodable { let price: Decimal }
    #expect(throws: EncodingError.self) { try JSON.encode(Decimal.nan) }
    #expect(throws: EncodingError.self) { try JSON.stringify([Price(price: .nan)]) }
    let texts = ["NaN", "a NaN b", #""NaN""#, "NaN\n", "💡NaN"]
    #expect(try JSONDecoder().decode([String].self, from: JSON.encode(texts)) == texts)
}

@Test func decimalFieldsMustNotRoundSilently() async throws {
    struct Prices: CryoJSONCodable {
        let amount: Decimal?
        let byID: [String: [Decimal?]]
        static let mapping = JSONMapping.keys(CodingKeys.self, [.amount: "total"])
    }
    let maximum = "340282366920938463463374607431768211455"
    let outside = "340282366920938463463374607431768211456"
    let good = try await JSON(string: #"{"total":\#(maximum),"byID":{"0":[null,0.125]}}"#)
    let row = try good.decode(Prices.self)
    #expect(row.amount == Decimal(string: maximum))
    #expect(row.byID["0"] == [nil, Decimal(125) / 1000])
    let invalid = try await JSON(string: #"{"total":\#(outside)}"#)
    #expect(throws: JSONError.self) { try invalid.decode(Prices.self) }
    let rounded = try await JSON(string: #"{"page":{"byID":{"0":[null,1.000000000000000000000000000000000000001]}}}"#)
    do {
        _ = try rounded["page"].decode(Prices.self)
        Issue.record("Rounded amount accepted")
    } catch let error as JSONError {
        #expect(error.reason == .outOfRange)
        #expect(error.path == ["page", "byID", "0", "1"])
    }
}

@Test func integerFieldsRejectFractionalAndUnderflowedTokens() async throws {
    struct Counters: CryoJSONCodable {
        let id: Int64
        let counts: [UInt64]
        let small: UInt8
    }
    let json = try await JSON(string: #"{"id":9223372036854775807.0,"counts":[18446744073709551615,1e2],"small":255}"#)
    let value = try json.decode(Counters.self)
    #expect(value.id == .max && value.counts == [UInt64.max, 100] && value.small == .max)
    for token in ["9007199254740993.2", "1.00000000000000000000000000000000001",
                  "1e-1000", "9223372036854775808", "-9223372036854775809"] {
        let invalid = try await JSON(string: #"{"id":\#(token)}"#)
        #expect((try? invalid.decode(Counters.self)) == nil)
    }
    let quoted = try await JSON(string: #"{"id":"7","counts":[18446744073709551615]}"#)
    #expect(throws: DecodingError.self) { try quoted.decode(Counters.self) }
    let array = try await JSON(string: #"{"counts":[1,9007199254740993.2]}"#)
    #expect(throws: JSONError.self) { try array.decode(Counters.self) }
}

@Test func primitiveEncodingRespectsFieldRulesAndIntegerLimits() throws {
    struct Row: CryoJSONCodable {
        let id: UInt64
        let delta: Int64
        let count: Int
        let active: Bool
        let name: String
        let token: String
        let note: String?
        static let mapping = JSONMapping.keys(CodingKeys.self, [
            .id: "user_id", .active: "enabled", .token: .ignoreEncoding, .note: .encodeNull
        ])
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let row = Row(id: .max, delta: .min, count: 3, active: true, name: "NNNaN🍎", token: "private", note: nil)
    let text = try JSON.stringify(row, using: encoder)
    #expect(text == #"{"count":3,"delta":-9223372036854775808,"enabled":true,"name":"NNNaN🍎","note":null,"user_id":18446744073709551615}"#)
}

@Test func mappedFloatsRespectEncoderStrategyWithoutAllowingBareNaN() throws {
    struct Reading: CryoJSONCodable {
        let temperature: Float
        let speed: Double
        let amount: Decimal
        static let mapping = JSONMapping.keys(CodingKeys.self, [.temperature: "temp"])
    }
    let value = Reading(temperature: .nan, speed: -.infinity, amount: 1)
    #expect(throws: EncodingError.self) { try JSON.encode(value) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    encoder.nonConformingFloatEncodingStrategy = .convertToString(
        positiveInfinity: "inf", negativeInfinity: "-inf", nan: "NaN")
    #expect(try JSON.stringify(value, using: encoder) == #"{"amount":1,"speed":"-inf","temp":"NaN"}"#)
    let invalid = Reading(temperature: .nan, speed: -.infinity, amount: .nan)
    #expect(throws: EncodingError.self) { try JSON.encode(invalid, using: encoder) }
}
