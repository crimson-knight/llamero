import Foundation

/// The exact bytes of every ordinary token of a model, read from its
/// `tokenizer.json`, arranged so the tokens a grammar allows next are found
/// quickly.
public final class TokenVocabulary: @unchecked Sendable {
    public let bytesByID: [Int: [UInt8]]

    /// Tokens in byte order, and how many leading bytes each shares with the one before.
    private let sorted: [(id: Int, bytes: [UInt8])]
    private let sharedPrefix: [Int]

    /// Tokens that keep an open string open, whatever the schema.
    private let insideString: [Int]
    /// Tokens that close an open string, with the bytes after the closing quote.
    private let closingString: [(id: Int, rest: ArraySlice<UInt8>)]

    public init(tokens: [Int: [UInt8]]) {
        bytesByID = tokens.filter { !$0.value.isEmpty }
        sorted = bytesByID.map { (id: $0.key, bytes: $0.value) }
            .sorted { $0.bytes.lexicographicallyPrecedes($1.bytes) }
        var shared = [Int](repeating: 0, count: sorted.count)
        for index in sorted.indices.dropFirst() {
            let (before, bytes) = (sorted[index - 1].bytes, sorted[index].bytes)
            var count = 0
            while count < before.count, count < bytes.count, before[count] == bytes[count] { count += 1 }
            shared[index] = count
        }
        sharedPrefix = shared

        var inside: [Int] = []
        var closing: [(id: Int, rest: ArraySlice<UInt8>)] = []
        for (id, bytes) in sorted {
            switch Self.readInsideString(bytes) {
            case .staysOpen: inside.append(id)
            case .closes(let after): closing.append((id: id, rest: bytes[after...]))
            case .invalid: break
            }
        }
        insideString = inside
        closingString = closing
    }

    /// The tokens that may come next. Empty only when the text is complete.
    public func allowedTokens(_ grammar: SchemaGrammar, _ state: SchemaGrammar.State) -> [Int] {
        // The usual case for long text: one open string, between characters.
        if state.threads.count == 1, case .string(utf8: 0)? = state.threads[0].stack.last {
            let closed = grammar.advance(state, UInt8(ascii: "\""))
            return insideString + closingString.lazy
                .filter { !grammar.advance(closed, bytes: $0.rest).isDead }.map(\.id)
        }

        var allowed: [Int] = []
        // states[n] is the state after the current token's first n bytes.
        var states = [state]
        var deadAfter = Int.max
        for index in sorted.indices {
            let shared = sharedPrefix[index]
            // Still inside the run of tokens that begins with a refused prefix.
            if shared >= deadAfter { continue }
            deadAfter = Int.max
            let bytes = sorted[index].bytes
            if states.count > shared + 1 { states.removeLast(states.count - shared - 1) }
            for position in (states.count - 1)..<bytes.count {
                let next = grammar.advance(states[position], bytes[position])
                if next.isDead {
                    deadAfter = position + 1
                    break
                }
                states.append(next)
            }
            if deadAfter == Int.max { allowed.append(sorted[index].id) }
        }
        return allowed
    }

    private enum StringReading {
        case staysOpen
        case closes(after: Int)
        case invalid
    }

    private static let stringGrammar = try? SchemaGrammar(schema: #"{"type":"string"}"#)

    private static func readInsideString(_ bytes: [UInt8]) -> StringReading {
        // Most tokens hold no escape, so they need only the UTF-8 table. This
        // runs once for each of 100,000 or more tokens.
        if !bytes.contains(UInt8(ascii: "\\")) {
            var utf8: UInt8 = 0
            for (position, byte) in bytes.enumerated() {
                if utf8 == 0, byte == UInt8(ascii: "\"") { return .closes(after: position + 1) }
                guard let next = SchemaGrammar.nextUTF8(utf8, byte) else { return .invalid }
                utf8 = next
            }
            return .staysOpen
        }
        guard let grammar = stringGrammar else { return .invalid }
        var state = grammar.advance(grammar.start, UInt8(ascii: "\""))
        for (position, byte) in bytes.enumerated() {
            state = grammar.advance(state, byte)
            if state.isDead { return .invalid }
            if grammar.isComplete(state) { return .closes(after: position + 1) }
        }
        return .staysOpen
    }
}

// MARK: - tokenizer.json

extension TokenVocabulary {
    public convenience init(modelDirectory: URL) throws {
        let file = modelDirectory.appendingPathComponent("tokenizer.json")
        guard let data = try? Data(contentsOf: file),
            let tokenizer = try? JSONSerialization.jsonObject(with: data) as? NSDictionary,
            let model = tokenizer["model"] as? NSDictionary
        else { throw SchemaError("cannot read \(file.path)") }

        let decoders = Self.decoderTypes(tokenizer["decoder"])
        let decode: (String) -> [UInt8]?
        // Added tokens are plain text, except that SentencePiece models write
        // their spaces as U+2581 there too (Gemma's indentation tokens).
        var decodeAdded: (String) -> [UInt8]? = { Array($0.utf8) }
        if decoders.contains("ByteLevel") {
            decode = Self.byteLevelBytes
        } else if !decoders.isDisjoint(with: ["ByteFallback", "Metaspace"]) {
            decode = Self.sentencePieceBytes
            decodeAdded = Self.sentencePieceBytes
        } else {
            throw SchemaError("tokenizer decoder \(decoders.sorted().joined(separator: ", ")) is not supported")
        }

        // Control tokens such as <|im_start|> are never part of a JSON answer.
        var controlIDs: Set<Int> = []
        var tokens: [Int: [UInt8]] = [:]
        for added in tokenizer["added_tokens"] as? [NSDictionary] ?? [] {
            guard let id = added["id"] as? Int, let content = added["content"] as? String else { continue }
            if added["special"] as? Bool == true || content.hasPrefix("<") || content.hasPrefix("[") {
                controlIDs.insert(id)
            } else {
                tokens[id] = decodeAdded(content)
            }
        }
        // NSDictionary keeps tokens apart that Swift's String calls equal, such
        // as a composed and a decomposed accent.
        if let vocabulary = model["vocab"] as? NSDictionary {
            for (piece, id) in vocabulary {
                guard let piece = piece as? String, let id = id as? Int, tokens[id] == nil, !controlIDs.contains(id) else { continue }
                tokens[id] = decode(piece)
            }
        } else if let vocabulary = model["vocab"] as? [NSArray] {
            for (id, entry) in vocabulary.enumerated() {
                guard let piece = entry.firstObject as? String, tokens[id] == nil, !controlIDs.contains(id) else { continue }
                tokens[id] = decode(piece)
            }
        } else {
            throw SchemaError("tokenizer vocabulary is not supported")
        }
        self.init(tokens: tokens)
    }

    private static func decoderTypes(_ decoder: Any?) -> Set<String> {
        guard let decoder = decoder as? NSDictionary, let type = decoder["type"] as? String else { return [] }
        return (decoder["decoders"] as? [Any] ?? []).reduce([type]) { $0.union(decoderTypes($1)) }
    }

    /// GPT-2 style vocabularies write each byte as one printable character.
    private static let byteForScalar: [Unicode.Scalar: UInt8] = {
        var table: [Unicode.Scalar: UInt8] = [:]
        var substitute: UInt32 = 256
        for byte in UInt8.min...UInt8.max {
            switch byte {
            case 0x21...0x7E, 0xA1...0xAC, 0xAE...0xFF:
                table[Unicode.Scalar(byte)] = byte
            default:
                table[Unicode.Scalar(substitute)!] = byte
                substitute += 1
            }
        }
        return table
    }()

    static func byteLevelBytes(_ piece: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        for scalar in piece.unicodeScalars {
            guard let byte = byteForScalar[scalar] else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    static func sentencePieceBytes(_ piece: String) -> [UInt8]? {
        if piece.utf8.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"), let byte = UInt8(piece.dropFirst(3).dropLast(), radix: 16) {
            return [byte]
        }
        return Array(piece.replacingOccurrences(of: "\u{2581}", with: " ").utf8)
    }
}
