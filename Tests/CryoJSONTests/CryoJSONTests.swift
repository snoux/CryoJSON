import Foundation
import Testing
import CryoJSON

private struct Order: Codable {
    let id: Int
    let amount: Decimal
}

private struct User: CryoJSONCodable {
    static var mapping: JSONMapping { .manual(Self.init(json:)) }
    let id: String
    let avatar: String?
    let age: Int
    init?(json: JSON) {
        id = json["id"]
        avatar = json["avatar"]
        guard let age: Int = json["age"] else { return nil }
        self.age = age
    }
}

private struct Auto: CryoJSONCodable {
    let id: Int
}

private struct Cart: CryoJSONCodable {
    static var mapping: JSONMapping { .manual(Self.init(json:)) }
    let orders: [Order]
    init?(json: JSON) {
        guard let orders: [Order] = try? json["orders"].decode() else { return nil }
        self.orders = orders
    }
}

private let sample = #"{"user.name":"别名","data":{"user":{"id":10086,"name":"小明","age":"18","avatar":null},"orders":[{"id":1,"amount":19.99}]}}"#

@Test func contextualReads() async throws {
    let json = try await JSON(data: Data(sample.utf8))
    let user = json["data.user"]
    let name: String = user["name"]
    let age: Int? = user["age"]
    let alias: String? = json[key: "user.name"]
    let nickname: String = user["nickname"] ?? "游客"
    let amount: Decimal = json["data.orders.0.amount"]
    let profile: User = try user.decode()
    #expect(name == "小明" && alias == "别名" && nickname == "游客")
    #expect(age == 18 && user["age"].int == age)
    #expect(profile.id == "10086" && profile.avatar == nil)
    #expect(user["avatar"].isNull && !user["avatar"].isMissing)
    #expect(!user["nickname"].isNull && user["nickname"].isMissing)
    #expect(amount == json["data"]["orders"][0]["amount"].decimal)
    #expect(json["user.name"].isMissing)
}

private func checkError(_ node: JSON, _ reason: JSONError.Reason, _ path: [String]) throws {
    do {
        _ = try node.read(Decimal.self)
        Issue.record("Unexpected success")
    } catch let error as JSONError {
        #expect(error.reason == reason && error.path == path)
    }
}

@Test func paths() async throws {
    let json = try await JSON(string: #"{"a.b":4,"a":{"b":2},"":3,"0":1,"x":[null,true,[],{"0":7},8]}"#)
    #expect(json[key: "a.b"].int == 4 && json["a.b"].int == 2)
    #expect(json[key: ""].int == 3 && json["0"].int == 1)
    #expect(json["x.3.0"].int == 7 && json["x.4"].int == 8)
    #expect(json["x.2"].array?.isEmpty == true && json["a"].array == nil)
    #expect(json["x"].array?.compactMap { $0.int }.filter { $0 > 5 } == [8])
    for key in ["01", "+1", "-1", "", "99999999999999999999999"] {
        try checkError(json["x." + key], .invalidPath, ["x", key])
    }
    try checkError(json["x"][-1], .invalidPath, ["x", "-1"])
    try checkError(json["x.10.name"], .outOfBounds, ["x", "10"])
    try checkError(json["no.such.key"], .missing, ["no"])
    try checkError(json["x.0.y"], .null, ["x", "0"])
    try checkError(json["x.1"], .typeMismatch, ["x", "1"])
    try checkError(json[0], .typeMismatch, ["0"])
}

@Test func scalarRoots() async throws {
    #expect(try await JSON(string: #" "雪\n\uD83D\uDE00" "#).string == "雪\n😀")
    #expect(try await JSON(string: "true").bool == true)
    #expect(try await JSON(string: "null").isNull)
    #expect(try await JSON(string: "1").bool == true)
    #expect(try await JSON(string: #"["a",1]"#)["1"].int == 1)
    #expect(try await JSON(string: "18446744073709551615").read(UInt64.self) == UInt64.max)
    #expect(try await JSON(string: "-9223372036854775808").int == Int.min)
    #expect(try await JSON(string: "9007199254740993").string == "9007199254740993")
    #expect(try await JSON(string: "9.99").read(Decimal.self) * 2 == Decimal(string: "19.98"))
    #expect(try await JSON(string: "-1.02e3").int == -1020)
    #expect(try await JSON(string: "1.2").int == nil)
}

@Test func money() async throws {
    let json = try await JSON(string: #"{"n":null,"x":"19.99abc","huge":"1e999","big":"9223372036854775808","zero":"0"}"#)
    for key in ["n", "missing", "x", "huge"] {
        let optional: Decimal? = json[key]
        #expect(optional == nil)
        let amount: Decimal = json[key]
        let fallback: Decimal = json[key] ?? 42
        #expect(amount == 0 && fallback == 42)
        #expect(throws: JSONError.self) { try json[key].read(Decimal.self) }
        let display: Int = json[key]
        let custom: Int = json[key] ?? 42
        #expect(display == 0 && custom == 42)
    }
    let literal: Decimal = json[key: "x"]
    let list = try await JSON(string: #"[19.99,"bad"]"#)
    let valid: Decimal = list[0]
    let invalid: Decimal = list[1]
    #expect(literal == 0 && valid == Decimal(string: "19.99") && invalid == 0)
    try checkError(json["x"], .invalidFormat, ["x"])
    try checkError(json["huge"], .outOfRange, ["huge"])
    #expect(json["big"].int == nil && json["zero"].decimal == 0)
    for value in [" 1","NaN","Infinity","+1","01","1.","1e", "1\n", "2.3.4"] {
        let node = try await JSON(data: JSONEncoder().encode(value))
        #expect(node.decimal == nil)
    }
}

@Test func malformed() async {
    for text in ["", "null junk", "[1", "[01]", "[1,]", #"{"v":"\q"}"#, #"{"x":"\uD800"}"#,
                 "[1.]", "[--1]", "1 true", "1\u{0}"] {
        await #expect(throws: DecodingError.self) { try await JSON(string: text) }
    }
    await #expect(throws: DecodingError.self) { try await JSON(data: Data([34, 255, 34])) }
}

@Test func models() async throws {
    let root = try await JSON(string: sample)
    let cart: Cart = try root["data"].decode()
    let orders = try root["data.orders"].decode([Order].self)
    let automatic: [Auto] = try root["data.orders"].decode()
    let first = try root["data.orders.0"].decode(Auto.self)
    #expect(cart.orders.first?.amount == orders.first?.amount)
    #expect(automatic.first?.id == 1 && first.id == 1)
    let users = try await JSON(string: #"[{"age":"18"},{"age":"bad"}]"#)
    do {
        _ = try users.decode([User].self)
        Issue.record("Missing rejection")
    } catch let error as JSONError {
        #expect(error.path == ["1"])
        guard case .rejected(let model) = error.reason, model.contains("User") else {
            Issue.record("Wrong model error")
            return
        }
    }
    #expect(throws: DecodingError.self) { try users.decode([Order].self) }
}

@Test func decoderStrategies() async throws {
    struct Event: Decodable {
        enum CodingKeys: String, CodingKey { case date = "created" }
        let date: Date
        let infoCount: Int
        init(from decoder: any Decoder) throws {
            infoCount = decoder.userInfo.count
            date = try decoder.container(keyedBy: CodingKeys.self).decode(Date.self, forKey: .date)
        }
    }
    let json = try await JSON(string: #"{"event_data":{"created":123000}}"#)
    let decoder = JSONDecoder()
    let key = try #require(CodingUserInfoKey(rawValue: "app"))
    decoder.userInfo[key] = "keep"
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .millisecondsSince1970
    let event: Event = try json["event_data"].decode(using: decoder)
    #expect(event.date.timeIntervalSince1970 == 123 && event.infoCount == 1)
    #expect(decoder.userInfo.count == 1 && decoder.userInfo[key] as? String == "keep")
    let date: Date = try json["event_data.created"].decode(using: decoder)
    #expect(date == event.date)
}

@Test func concurrentReads() async throws {
    let json = try await JSON(string: sample)
    try await withThrowingTaskGroup(of: Bool.self) { group in
        for _ in 0..<1000 {
            group.addTask {
                let model: Order = try json["data.orders.0"].decode()
                return model.amount == json["data.orders.0.amount"].decimal && json["data.user.age"].int == 18
            }
        }
        for try await ok in group { #expect(ok) }
    }
}

@Test func sharedArrayNodes() async throws {
    let json = try await JSON(string: #"""
    { "ignored": [0], "a\u002eb": [ "x,:{}[]\"\\", [ { "rows": [
      {"id": 1, "amount": 9007199254740993.99}, {"id": 2, "amount": 1.25e-2}
    ] } ] ] }
    """#)
    let rows = json[key: "a.b"][1][0]["rows"]
    let native = try rows.decode([Order].self)
    let nodes = try #require(rows.array)
    #expect(nodes.map { $0["amount"].decimal } == native.map { Optional($0.amount) })
    #expect(nodes.first?["amount"].decimal == Decimal(string: "9007199254740993.99"))
    try checkError(nodes[1]["missing"], .missing, ["a.b", "1", "0", "rows", "1", "missing"])
    let outer = try #require(json[key: "a.b"].array)
    #expect(outer[1][0]["rows"].array?.count == 2)
}

@Test func integerAndExponentBoundaries() async throws {
    for text in ["0", "-0", "9.9900", "1e-128", "1e127", "12345678901234567890123456789012345678",
                 "340282366920938463463374607431768211455", "0.000000000000000000000000000001"] {
        let node = try await JSON(string: text)
        #expect(node.decimal == Decimal(string: text))
    }
}

@Test func nativeNumericEquivalence() async throws {
    for text in ["-0", "-0.0", "1e128", "1e-129", "1.25e200", "-2.5e-200", "1e999",
                 "340282366920938463463374607431768211456", "1.000000000000000000000000000000000000001",
                 String(repeating: "9", count: 39), "9007199254740993", "1.0000000596046448",
                 "3.4028235e38", "1.7976931348623157e308", "5e-324"] {
        let bytes = Data(text.utf8)
        let decoder = JSONDecoder()
        // Older JSONDecoder traps on overflow. Use the POSIX initializer as an independent reference there.
        // 旧系统的原生解码器遇到溢出会崩溃，改用 POSIX 初始化方法核对。
        let expected: Decimal?
        if #available(iOS 18.4, macOS 15.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *) {
            expected = try? decoder.decode(Decimal.self, from: bytes)
        } else {
            expected = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
        }
        let float = try? decoder.decode(Float.self, from: bytes)
        let double = try? decoder.decode(Double.self, from: bytes)
        let json = try await JSON(string: "{\"v\":\(text)}")
        let node = json["v"]
        // Dynamic amounts reject loss of precision. Native Codable keeps Foundation semantics.
        // 动态金额拒绝精度丢失，原生模型保持系统行为。
        let losesPrecision = ["340282366920938463463374607431768211456",
                              "1.000000000000000000000000000000000000001",
                              String(repeating: "9", count: 39)].contains(text)
        let exact = losesPrecision ? nil : expected
        #expect(node.decimal == exact)
        #expect(node.float?.bitPattern == float?.bitPattern)
        #expect(node.double?.bitPattern == double?.bitPattern)
        #expect((try? node.decode(Decimal.self)) == expected)
        #expect((try? node.decode(Double.self))?.bitPattern == double?.bitPattern)
        let string = try await JSON(data: JSONEncoder().encode(text))
        #expect(string.decimal == exact)
        #expect(string.float?.bitPattern == float?.bitPattern)
        #expect(string.double?.bitPattern == double?.bitPattern)
    }
}

@Test func unrelatedHugeNumber() async throws {
    struct Code: Decodable { let code: Int }
    let huge = String(repeating: "9", count: 4096)
    let doc = try await JSON(string: "{\"code\":200,\"other\":[\(huge),1e999],\"value\":1e200}")
    let before = try? doc.decode(Code.self)
    #expect(doc["code"].int == 200)
    #expect(doc["value"].double == 1e200)
    #expect(doc["other.1"].double == nil)
    try checkError(doc["other.1"], .outOfRange, ["other", "1"])
    let after = try? doc.decode(Code.self)
    if #available(iOS 18.4, macOS 15.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *) {
        #expect(before?.code == 200 && after?.code == before?.code)
    } else {
        #expect(before == nil && after == nil)
        #expect(throws: JSONError.self) { try doc.decode(Code.self) }
    }
    #expect(try doc["code"].decode(Int.self) == 200)
}

@Test func isolatedDocuments() async throws {
    var inputs: [JSON] = []
    for i in 0..<8 { inputs.append(try await JSON(string: "{\"items\":[{\"id\":\(i)}]}")) }
    let docs = inputs
    try await withThrowingTaskGroup(of: Bool.self) { group in
        for i in 0..<512 {
            group.addTask {
                let k = i % docs.count
                let row = docs[k]["items.0"]
                let id: Int = row["id"]
                let native: Int = try row["id"].decode()
                return id == k && native == k
            }
        }
        for try await ok in group { #expect(ok) }
    }
}

@Test func mixedIntegerBoundaries() async throws {
    for suffix in ["19.99", "9e-2", "1.0000000000000000001"] {
        let text = "[-9223372036854775808,9223372036854775807,18446744073709551615,-0,\(suffix)]"
        let root = try await JSON(string: text)
        let low: Int64? = root[0]
        let high: Int64? = root[1]
        let unsigned: UInt64? = root[2]
        #expect(low == Int64.min && high == Int64.max && unsigned == UInt64.max)
        #expect(root[2].int == nil && root[4].int == nil)
        let bytes = Data(text.utf8)
        let floats = try JSONDecoder().decode([Float].self, from: bytes)
        let doubles = try JSONDecoder().decode([Double].self, from: bytes)
        let decimals = try JSONDecoder().decode([Decimal].self, from: bytes)
        for i in floats.indices {
            #expect(root[i].float?.bitPattern == floats[i].bitPattern)
            #expect(root[i].double?.bitPattern == doubles[i].bitPattern)
            #expect(root[i].decimal == decimals[i])
        }
    }
}
