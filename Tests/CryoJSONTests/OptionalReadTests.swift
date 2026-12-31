import Foundation
import Testing
import CryoJSON

@Test func quotedNumbersMatchTokens() async throws {
    let tokens = ["0", "-0", "0.00", "-0.0", "19.99", "-10.50", "999999999",
                  "-999999999", "1000000000", "-1000000000",
                  "9223372036854775807", "-9223372036854775808", "18446744073709551615",
                  "999999999999999999", "900719925474099.99", "9007199254740993.99",
                  "1.00e2", "1e-1", "-1e2", "1e999"]
    for token in tokens {
        let escaped = token.replacingOccurrences(of: "0", with: #"\u0030"#)
        let data = Data(#"skip[\#(token),"\#(token)","\#(escaped)"]"#.utf8).dropFirst(4)
        let doc = try await JSON(data: data)
        let reference = doc[0]
        for i in [1, 2] {
            let node = doc[i]
            #expect(node.string == token)
            #expect(node.int == reference.int)
            #expect((try? node.read(UInt64.self)) == (try? reference.read(UInt64.self)))
            #expect(node.decimal == reference.decimal)
            #expect(node.decimal?.exponent == reference.decimal?.exponent)
            #expect(node.double?.bitPattern == reference.double?.bitPattern)
        }
    }
}

@Test func malformedQuotedNumbersRemainInvalid() async throws {
    for token in ["", " ", ".", "-", "01", "-01", ".5", "1.", "1.2.3", "+4",
                  "1e", "1e+", " 0", "12 ", "19.99a", "1,000", "１２", "NaN", "1\n"] {
        let doc = try await JSON(data: JSONEncoder().encode(["a.b": [token]]))
        let list = doc[key: "a.b"]
        let node = list[0]
        let amount: Decimal = list[0]
        let quantity: Int = list[0]
        #expect(amount == 0 && quantity == 0)
        #expect(node.decimal == nil && node.int == nil && node.string == token)
        do {
            _ = try node.read(Decimal.self)
            Issue.record("Invalid amount accepted")
        } catch let error as JSONError {
            #expect(error.reason == .invalidFormat && error.path == ["a.b", "0"])
        }
    }
}

@Test func errorPrefixesSurviveOptionalReads() async throws {
    struct Inspect: JSONScalar {
        let path: [String]
        static func read(from node: JSON) throws -> Self {
            do {
                _ = try node.read(Int.self)
                return Inspect(path: [])
            } catch let error as JSONError { return Inspect(path: error.path) }
        }
    }
    let doc = try await JSON(string: #"{"data":{"rows":[[{"a.b":{"value":null}}]]}}"#)
    let row = doc["data.rows"][0][0]
    let value = row[key: "a.b"]
    #expect(value["value.child"].decimal == nil)
    let inspected: Inspect? = value["value.child"]
    #expect(inspected?.path == ["data", "rows", "0", "0", "a.b", "value"])
    let missing: Inspect? = row["missing.child"]
    #expect(missing?.path == ["data", "rows", "0", "0", "missing"])
    let root = try await JSON(string: "null")
    do {
        _ = try root["x.y"].read(Int.self)
        Issue.record("Expected null")
    } catch let error as JSONError {
        #expect(error.path.isEmpty && error.reason == .null)
    }
}

@Test func decimalRejectsSilentRounding() async throws {
    for text in ["340282366920938463463374607431768211456", "1.000000000000000000000000000000000000001",
                 "-3.40282366920938463463374607431768211456e2", String(repeating: "9", count: 39)] {
        let root = try await JSON(string: #"{"amount":[\#(text),"\#(text)"]}"#)
        for i in 0...1 {
            let row = root["amount"]
            let fallback: Decimal = row[i]
            #expect(fallback == 0 && row[i].decimal == nil && row[i].string == text)
            do {
                _ = try row[i].read(Decimal.self)
                Issue.record("Accepted a rounded amount")
            } catch let error as JSONError {
                #expect(error.reason == .outOfRange && error.targetType == "Decimal")
                #expect(error.path == ["amount", String(i)])
            }
        }
    }
    for token in ["340282366920938463463374607431768211455", "-1." + String(repeating: "0", count: 48) + "e2",
                  "0." + String(repeating: "0", count: 40) + "1", "1" + String(repeating: "0", count: 44)] {
        let doc = try await JSON(string: token)
        let value = try doc.read(Decimal.self)
        #expect(value == Decimal(string: token))
    }
}
