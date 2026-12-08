import Foundation
import Testing

@testable import SchemaConstraint

private let person = #"""
    {"$schema":"http://json-schema.org/draft-07/schema#","title":"Person","type":"object",
     "properties":{"zip":{"type":"string"},"age":{"type":"integer"},"email":{"type":["string","null"]},
                   "score":{"type":"number"},"tags":{"type":"array","items":{"type":"string"}},
                   "home":{"anyOf":[{"$ref":"#/$defs/Address"},{"type":"null"}]},"active":{"type":"boolean"}},
     "required":["zip","age","score","tags","active"],"additionalProperties":false,
     "$defs":{"Address":{"title":"Address","type":"object","properties":{"city":{"type":"string"}},"required":["city"],"additionalProperties":false}}}
    """#

private func accepts(_ schema: String, _ text: String) throws -> Bool {
    let grammar = try SchemaGrammar(schema: schema)
    return grammar.isComplete(grammar.advance(grammar.start, bytes: text.utf8))
}

private func expectRefused(_ schema: String, _ texts: String...) throws {
    for text in texts { #expect(try !accepts(schema, text), "accepted \(text)") }
}

private func expectAccepted(_ schema: String, _ texts: String...) throws {
    for text in texts { #expect(try accepts(schema, text), "refused \(text)") }
}

@Suite struct SchemaGrammarTests {
    @Test func objectsFollowSchemaOrderAndMaySkipOptionalFields() throws {
        try expectAccepted(
            person,
            #"{"zip":"03101","age":7,"email":"a@b.c","score":1.5,"tags":[],"home":{"city":"Keene"},"active":true}"#,
            #"{"zip":"03101","age":7,"score":-2e10,"tags":["x","y"],"active":false}"#,
            "{\n  \"zip\": \"1\",\n  \"age\": 0,\n  \"email\": null,\n  \"score\": 0,\n  \"tags\": [\n    \"x\"\n  ],\n  \"home\": null,\n  \"active\": true\n}")
        try expectRefused(
            person,
            #"{}"#, #"{"age":7}"#, #"{"zip":"1"}"#, #"{"zip":"1","name":"#, #"{"zip":1"#,
            #"{"zip":"1","age":7.5"#, #"{"zip":"1","age":7,"score":1,"tags":[],"active":true,"#,
            #" {"#, #"```json"#)
    }

    @Test func textAfterTheValueIsRefused() throws {
        try expectRefused(#"{"type":"object","properties":{},"additionalProperties":false}"#, "{} ", "{}{")
        try expectAccepted(#"{"type":"object","properties":{},"additionalProperties":false}"#, "{}", "{ }")
    }

    @Test func stringsEscapeAndEncodeCorrectly() throws {
        let string = #"{"type":"string"}"#
        try expectAccepted(string, #""""#, #""a\n\"\\\/é퟿""#, "\"h\u{e9}llo \u{1F600} \u{2581}\"")
        try expectRefused(string, "\"a\nb\"", #""\x""#, #""\ud83d""#, #""\u12g4""#, #""open"#)
        let grammar = try SchemaGrammar(schema: string)
        for invalid: [UInt8] in [[0x80], [0xC0, 0x80], [0xE0, 0x80], [0xED, 0xA0], [0xF4, 0x90], [0xFF], [0xC3, 0x22]] {
            #expect(grammar.advance(grammar.start, bytes: [0x22] + invalid).isDead)
        }
    }

    @Test func numbersAreValidAndBounded() throws {
        try expectAccepted(#"{"type":"integer"}"#, "0", "-12", "1234567890123456789", "18446744073709551615")
        try expectRefused(#"{"type":"integer"}"#, "01", "-", "1.0", "1e5", "+1", String(repeating: "9", count: 41))
        try expectAccepted(#"{"type":"number"}"#, "0.25", "-1E+10", "3", "1e100", "2.5e-120", "1.7976931348623157e+308")
        try expectRefused(#"{"type":"number"}"#, "1.", ".5", "1e", "00")
        // A number past the limit is reported, not cut short.
        let grammar = try SchemaGrammar(schema: #"{"type":"number"}"#)
        #expect(!grammar.advance(grammar.start, bytes: String(repeating: "9", count: 40).utf8).hasGivenUp)
        #expect(grammar.advance(grammar.start, bytes: String(repeating: "9", count: 41).utf8).hasGivenUp)
        #expect(!grammar.advance(grammar.start, bytes: "x".utf8).hasGivenUp)
    }

    @Test func enumsDatesMapsAndWhitespace() throws {
        let status = #"{"type":"string","enum":["open","open_late","say \"hi\""]}"#
        try expectAccepted(status, #""open""#, #""open_late""#, #""say \"hi\"""#)
        try expectRefused(status, #""op""#, #""closed""#)

        let time = #"{"type":["string","null"],"format":"date-time"}"#
        try expectAccepted(time, #""2026-12-08T14:30:00Z""#, #""2026-10-31T23:59:59-05:00""#, #""2026-01-01T00:00:00+14:00""#, "null")
        try expectRefused(time, #""2026-13-01T00:00:00Z""#, #""2026-00-01T00:00:00Z""#, #""2026-01-32T00:00:00Z""#, #""2026-01-01T24:00:00Z""#, #""today""#)

        let counts = #"{"type":"object","additionalProperties":{"type":"integer"}}"#
        try expectAccepted(counts, "{}", #"{"any key":1,"other":2}"#)
        try expectRefused(counts, #"{"a":"b"}"#, #"{"a":1,}"#)

        let list = #"{"type":"array","items":{"type":"integer"}}"#
        try expectAccepted(list, "[" + String(repeating: " ", count: 20) + "1]", "[1, 2]")
        try expectRefused(list, "[" + String(repeating: " ", count: 21), "[1,]", "[,")
    }

    @Test func longListsOfChoicesKeepEveryChoice() throws {
        let names = (0..<300).map { "choice\($0)" }
        let quoted = names.map { "\"\($0)\"" }
        let list = #"{"type":"string","enum":[\#(quoted.joined(separator: ","))]}"#
        for name in quoted { #expect(try accepts(list, name)) }
        try expectRefused(list, #""choice300""#, #""choice""#)
        let grammar = try SchemaGrammar(schema: list)
        #expect(grammar.advance(grammar.start, bytes: "\"choice".utf8).threads.count == 1)

        let fields = quoted.map { "\($0):{\"type\":\"integer\"}" }.joined(separator: ",")
        let object = #"{"type":"object","properties":{\#(fields),"id":{"type":"integer"},"late":{"type":"integer"}},"required":["id"],"additionalProperties":false}"#
        try expectAccepted(object, #"{"id":1}"#, #"{"choice299":1,"id":1}"#, #"{"choice1":1,"choice12":1,"id":1,"late":2}"#)
        try expectRefused(object, #"{"late":1"#, #"{"choice12":1,"choice1":"#, #"{"choice1":1}"#)

        try expectAccepted(#"{"enum":[1,12,125,"1"]}"#, "1", "12", "125", #""1""#)
        try expectAccepted(#"{"type":"array","items":{"enum":[12,1]}}"#, "[1,12,1]")
        try expectRefused(#"{"enum":[1,125]}"#, "12", "1255")
    }

    @Test func tooManyOverlappingChoicesGiveUp() throws {
        func state(choices: Int) throws -> SchemaGrammar.State {
            let options = (0..<choices).map { "{\"const\":\"a\($0)\"}" }.joined(separator: ",")
            let grammar = try SchemaGrammar(schema: #"{"anyOf":[\#(options)]}"#)
            return grammar.advance(grammar.start, bytes: "\"a".utf8)
        }
        #expect(try !state(choices: 128).hasGivenUp)
        #expect(try state(choices: 129).hasGivenUp)
        #expect(try !state(choices: 129).isDead)
    }

    @Test func selfContainingTypesWork() throws {
        let tree = ##"{"$ref":"#/$defs/Node","$defs":{"Node":{"type":"object","properties":{"children":{"type":"array","items":{"$ref":"#/$defs/Node"}}},"required":["children"],"additionalProperties":false}}}"##
        try expectAccepted(tree, #"{"children":[{"children":[]},{"children":[{"children":[]}]}]}"#)
        try expectRefused(tree, #"{"children":[{}]}"#)
    }

    @Test func schemasThatCannotBeEnforcedAreErrors() {
        for schema in [
            #"{"type":"string","pattern":"a+"}"#, #"{"type":"string","maxLength":5}"#, #"{"type":"integer","minimum":1}"#,
            #"{"type":"integer","format":"int32"}"#, #"{"type":"string","format":"email"}"#,
            #"{"type":"object","properties":{},"required":["ghost"]}"#, ##"{"$ref":"#/$defs/None"}"##,
            ##"{"anyOf":[{"$ref":"#"}]}"##, #"{"type":"wish"}"#, "[]", "{", "", "{\"a\\",
            #"{"type":"string","enum":["a",1]}"#, #"{"type":"string","format":5}"#, #"{"type":"integer","const":1.5}"#,
            #"{"type":"string","enum":"a"}"#, #"{"anyOf":{}}"#, #"{"$ref":1}"#, #"{"type":"object","properties":[]}"#,
            #"{"type":"object","required":"a"}"#, #"{"type":"object","additionalProperties":1}"#,
        ] {
            #expect(throws: SchemaError.self, "compiled \(schema)") { try SchemaGrammar(schema: schema) }
        }
    }
}

@Suite struct TokenVocabularyTests {
    /// Every single byte, plus tokens that cross JSON boundaries.
    private static func vocabulary() -> TokenVocabulary {
        var tokens: [Int: [UInt8]] = [:]
        for byte in UInt8.min...UInt8.max { tokens[Int(byte)] = [byte] }
        let pieces = [
            "{\"", "\":", "\": \"", "\",", "\",\"", "\"}", "\"]", "\"],", "[]", "null", "true", "false", "zip", "age", "email", "\\n", "\\\"",
            "\\u", "00", "e1", " the", "\n  ", "},", "}", "]}", "caf\u{e9}", "\u{1F600}", "\"\"", "\\", "\\\\\"", "name\":\"", "\"\n}",
        ]
        for (index, piece) in pieces.enumerated() { tokens[300 + index] = Array(piece.utf8) }
        return TokenVocabulary(tokens: tokens)
    }

    /// Small seeded generator, so a failure repeats.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
    }

    @Test func allowedTokensMatchTryingEveryToken() throws {
        let vocabulary = Self.vocabulary()
        let grammar = try SchemaGrammar(schema: person)
        let text = Array(#"{"zip":"a\náé","age":12,"email":null,"score":1.5e3,"tags":["x", "y"],"home":{"city":"z"},"active":true}"#.utf8)
        var state = grammar.start
        for byte in text {
            let expected = vocabulary.bytesByID.filter { !grammar.advance(state, bytes: $0.value).isDead }.map(\.key)
            let allowed = vocabulary.allowedTokens(grammar, state)
            #expect(Set(allowed) == Set(expected))
            #expect(allowed.count == expected.count)
            state = grammar.advance(state, byte)
        }
        #expect(grammar.isComplete(state))
        #expect(vocabulary.allowedTokens(grammar, state).isEmpty)
    }

    @Test func randomAllowedTokensAlwaysMakeAMatchingObject() throws {
        struct Address: Decodable { let city: String }
        struct Person: Decodable {
            let zip: String
            let email: String?
            let tags: [String]
            let home: Address?
            let active: Bool
        }
        let vocabulary = Self.vocabulary()
        let grammar = try SchemaGrammar(schema: person)
        var random = Seeded(state: 20_261_208)
        var finished = 0
        for _ in 0..<300 {
            var state = grammar.start
            var bytes: [UInt8] = []
            while !grammar.isComplete(state), !state.hasGivenUp, bytes.count < 20_000 {
                let allowed = vocabulary.allowedTokens(grammar, state)
                try #require(!allowed.isEmpty, "stuck after \(String(decoding: bytes, as: UTF8.self))")
                // Lean toward tokens that end strings, so the run finishes.
                let closing = allowed.filter { vocabulary.bytesByID[$0]?.first == UInt8(ascii: "\"") || vocabulary.bytesByID[$0]?.first == UInt8(ascii: "]") }
                let choices = !closing.isEmpty && Int.random(in: 0..<4, using: &random) == 0 ? closing : allowed
                let token = try #require(choices.sorted().randomElement(using: &random))
                let tokenBytes = try #require(vocabulary.bytesByID[token])
                bytes += tokenBytes
                state = grammar.advance(state, bytes: tokenBytes)
            }
            if state.hasGivenUp { continue }  // a number past 40 digits
            finished += 1
            try #require(grammar.isComplete(state))
            _ = try JSONDecoder().decode(Person.self, from: Data(bytes))
            // Read apart: JSONDecoder refuses 0.00E15 and integers past Int.
            let object = try OrderedJSON.parse(String(decoding: bytes, as: UTF8.self))
            for name in ["age", "score"] {
                guard case .number? = object[name] else { Issue.record("\(name) is not a number"); return }
            }
        }
        #expect(finished > 250)
    }

    @Test func readsBothVocabularyStyles() throws {
        #expect(TokenVocabulary.byteLevelBytes("\u{120}the\u{10A}") == Array(" the\n".utf8))
        #expect(TokenVocabulary.byteLevelBytes("\u{C3}\u{A9}") == [0xC3, 0xA9])
        #expect(TokenVocabulary.sentencePieceBytes("\u{2581}the") == Array(" the".utf8))
        #expect(TokenVocabulary.sentencePieceBytes("<0x0A>") == [0x0A])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("tokenizer.json")
        try #"{"decoder":{"type":"Sequence","decoders":[{"type":"ByteLevel"}]},"added_tokens":[{"id":2,"content":"<|im_end|>","special":true},{"id":3,"content":"<think>","special":false},{"id":4,"content":"\n\n","special":false}],"model":{"vocab":{"Ġa":0,"b":1,"<think>":3}}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(try TokenVocabulary(modelDirectory: directory).bytesByID == [0: [0x20, 0x61], 1: [0x62], 4: [0x0A, 0x0A]])
        // Gemma keeps runs of spaces as added tokens written with U+2581.
        try #"{"decoder":{"type":"Sequence","decoders":[{"type":"Replace"},{"type":"ByteFallback"}]},"added_tokens":[{"id":7,"content":"▁▁▁▁","special":false}],"model":{"vocab":{"▁a":0,"▁▁▁▁":7}}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(try TokenVocabulary(modelDirectory: directory).bytesByID == [0: [0x20, 0x61], 7: [0x20, 0x20, 0x20, 0x20]])
        try #"{"decoder":{"type":"WordPiece"},"model":{"vocab":{}}}"#.write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: SchemaError.self) { try TokenVocabulary(modelDirectory: directory) }
    }
}
