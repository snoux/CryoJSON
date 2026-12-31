import Foundation
import Testing
import CryoJSON

private struct Account: CryoJSONCodable, Hashable {
    let id: UInt64
    let title: String
    let retries: Int
    let price: Decimal
    let enabled: Bool
    let avatar: URL?
    let token: String?
    let note: String?

    static var mapping: JSONMapping {
        .keys(CodingKeys.self, [
            .id: "account_id",
            .title: .fallback("Guest"),
            .retries: .key("retry_count").fallback(3),
            .avatar: .key("photo.url").encodeNull,
            .token: .ignoreEncoding
        ])
    }
}

@Test func mappingDefaultsRoundTrip() async throws {
    let input = try await JSON(string: #"[{"account_id":18446744073709551615,"token":"secret","price":19.9900,"title":null},{"title":"","retry_count":0,"photo.url":"https://example.com"}]"#)
    let rows = try input.decode([Account].self)
    #expect(rows[0].id == UInt64.max && rows[0].price == Decimal(1999) / 100)
    #expect(rows[0].title == "Guest" && rows[0].retries == 3 && !rows[0].enabled)
    #expect(rows[0].note == nil && rows[0].token == "secret")
    #expect(rows[1].title == "" && rows[1].retries == 0 && rows[1].avatar?.host == "example.com")
    let out = try await JSON(data: JSON.encode(rows))
    #expect(out[0]["account_id"].string == String(UInt64.max))
    #expect(out[0]["token"].isMissing && out[0]["note"].isMissing && out[0][key: "photo.url"].isNull)
    #expect(out[0]["id"].isMissing && out[1]["retry_count"].int == 0)
    #expect(out[1][key: "photo.url"].string == "https://example.com")
    #expect(try out[1].decode(Account.self) == rows[1])
}

@Test func mappingCollectionsAndIsolation() async throws {
    struct Page: CryoJSONCodable {
        let id: Int
        let owner: Account?
        let rows: [Account]
        let groups: [[Account?]]
        let unique: Set<Account>
        let lookup: [String: Account]
        static var mapping: JSONMapping { .keys(CodingKeys.self, [.id: "page_id", .rows: "items"]) }
    }
    let root = try await JSON(string: #"{"data":{"page_id":4,"owner":{"account_id":1},"items":[{"account_id":2}],"groups":[[null,{"account_id":3}]],"lookup":{"x":{"account_id":5}}}}"#)
    let page: Page = try root["data"].decode()
    #expect(page.id == 4 && page.owner?.id == 1 && page.rows.first?.id == 2)
    #expect(page.groups[0][0] == nil && page.groups[0][1]?.id == 3)
    #expect(page.unique.isEmpty && page.lookup["x"]?.id == 5)
    let copy = try await JSON(string: JSON.stringify(page))
    #expect(copy["items.0.account_id"].int == 2 && copy["lookup.x.account_id"].int == 5)
    let empty = try await JSON(string: #"{"unique":null,"lookup":null}"#).decode(Page.self)
    #expect(empty.rows.isEmpty && empty.groups.isEmpty && empty.lookup.isEmpty && empty.unique.isEmpty)
    #expect(empty.id == 0 && empty.owner == nil)
}

@Test func mappingErrorsAreNotDefaults() async throws {
    let json = try await JSON(string: #"{"rows":[{},{"retry_count":"3"}],"negative":{"account_id":-1},"badOptional":{"note":false}}"#)
    let rows: [Account]? = json["rows"]
    #expect(rows == nil)
    do {
        _ = try json["rows"].decode([Account].self)
        Issue.record("Expected a type mismatch")
    } catch DecodingError.typeMismatch(_, let context) {
        #expect(context.codingPath.first?.intValue == 1 && context.codingPath.last?.stringValue == "retry_count")
    }
    #expect(throws: DecodingError.self) { try json["negative"].decode(Account.self) }
    #expect(throws: DecodingError.self) { try json["badOptional"].decode(Account.self) }
    struct Required: CryoJSONCodable { let avatar: URL }
    #expect(throws: DecodingError.self) { try json.decode(Required.self) }
    struct Mistake: CryoJSONCodable {
        let count: Int
        static var mapping: JSONMapping { .keys(CodingKeys.self, [.count: .fallback("0")]) }
    }
    #expect(throws: DecodingError.self) { try json.decode(Mistake.self) }
}

@Test func conflictsThrowInBothDirections() async throws {
    struct Bad: CryoJSONCodable {
        let id: Int
        let other: Int
        static var mapping: JSONMapping { .keys(CodingKeys.self, [.id: "other"]) }
    }
    let root = try await JSON(string: #"{"other":1}"#)
    #expect(throws: DecodingError.self) { try root.decode(Bad.self) }
    #expect(throws: EncodingError.self) { try JSON.encode(Bad(id: 1, other: 2)) }
}

@Test func explicitNullAndDirectionalRules() async throws {
    struct Direction: CryoJSONCodable {
        let name: String?
        let flag: Bool?
        let count: Int?
        let score: Double?
        let local: String?
        let age: Int
        static var mapping: JSONMapping {
            .keys(CodingKeys.self, [
                .name: .encodeNull, .flag: .encodeNull, .count: .encodeNull, .score: .encodeNull,
                .local: .ignoreDecoding, .age: .fallback(7).ignoreDecoding
            ])
        }
    }
    let root = try await JSON(string: #"{"age":19,"local":"ignored","score":0.5}"#)
    let config = try root.decode(Direction.self)
    #expect(config.local == nil && config.age == 7)
    let encoded = try await JSON(data: JSON.encode(config))
    #expect(encoded["name"].isNull && encoded["flag"].isNull && encoded["count"].isNull)
    #expect(encoded["local"].isMissing && encoded["score"].double == 0.5)
}

@Test func nativeCodingAndCustomInitializer() async throws {
    struct Config: CryoJSONCodable {
        let timeout: Int
        let retries: Int
        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            timeout = try fields.decodeIfPresent(Int.self, forKey: .timeout) ?? 30
            retries = try fields.decodeIfPresent(Int.self, forKey: .retries) ?? 3
        }
    }
    struct Plain: Codable { let timeout: Int }
    let root = try await JSON(string: #"{"retries":0}"#)
    let config = try root.decode(Config.self)
    #expect(config.timeout == 30 && config.retries == 0)
    #expect(throws: DecodingError.self) { try root.decode(Plain.self) }
    #expect(try JSONDecoder().decode(Plain.self, from: JSON.encode(config)).timeout == 30)
    #expect(try JSONDecoder().decode(Plain.self, from: JSON.encode(Plain(timeout: 9))).timeout == 9)
}

@Test func foundationStrategiesPassThrough() async throws {
    struct Log: CryoJSONCodable {
        let created: Date
        let payload: Data
        static var mapping: JSONMapping { .keys(CodingKeys.self, [.created: "stamp"]) }
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    let json = try await JSON(string: #"{"stamp":123000,"payload":"YWJj"}"#)
    let log = try json.decode(Log.self, using: decoder)
    #expect(log.created.timeIntervalSince1970 == 123 && log.payload == Data("abc".utf8))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    let encoded = try await JSON(data: JSON.encode(log, using: encoder))
    #expect(encoded["stamp"].int == 123000 && encoded["payload"].string == "YWJj")
}

@Test func manualNestedPathsAndConcurrentDocuments() async throws {
    struct Entry: CryoJSONCodable {
        let id: Int
        static var mapping: JSONMapping { .manual(Self.init(json:)) }
        init(json: JSON) throws { id = try json["info.id"].read() }
    }
    struct Group: CryoJSONCodable {
        let entries: [Entry]
        static var mapping: JSONMapping { .keys(CodingKeys.self, [.entries: "e.list"]) }
    }
    let root = try await JSON(string: #"{"box":{"e.list":[{"info":{"id":"bad"}}]}}"#)
    do {
        _ = try root["box"].decode(Group.self)
        Issue.record("Invalid row accepted")
    } catch let error as JSONError {
        #expect(error.path == ["box", "e.list", "0", "info", "id"])
    }
    try await withThrowingTaskGroup(of: Bool.self) { tasks in
        for i in 0..<100 {
            tasks.addTask {
                let doc = try await JSON(string: #"{"box":{"e.list":[{"info":{"id":"\#(i)"}}]}}"#)
                let group: Group = try doc["box"].decode()
                return group.entries.first?.id == i
            }
        }
        for try await valid in tasks { #expect(valid) }
    }
}
