import Foundation

public struct SchemaError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public var description: String { message }
    init(_ message: String) { self.message = message }
}

/// A JSON value that keeps object keys in document order. Foundation's parsers
/// lose that order, and forced output writes fields in the order the Crystal
/// class declares them.
indirect enum OrderedJSON {
    case object([(key: String, value: OrderedJSON)])
    case array([OrderedJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    subscript(_ key: String) -> OrderedJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    static func parse(_ text: String) throws -> OrderedJSON {
        var parser = OrderedJSONParser(bytes: Array(text.utf8))
        let value = try parser.value()
        parser.skipWhitespace()
        guard parser.isAtEnd else { throw SchemaError("schema has text after its JSON value") }
        return value
    }
}

private struct OrderedJSONParser {
    let bytes: [UInt8]
    var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { position >= bytes.count }
    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }
    private func malformed() -> SchemaError { SchemaError("schema is not valid JSON at byte \(position)") }

    mutating func skipWhitespace() {
        while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { position += 1 }
    }

    private mutating func expect(_ text: String) throws {
        let expected = Array(text.utf8)
        guard position <= bytes.count, bytes[position...].starts(with: expected) else { throw malformed() }
        position += expected.count
    }

    mutating func value() throws -> OrderedJSON {
        skipWhitespace()
        switch current {
        case UInt8(ascii: "{"): return try object()
        case UInt8(ascii: "["): return try array()
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try expect("true"); return .bool(true)
        case UInt8(ascii: "f"): try expect("false"); return .bool(false)
        case UInt8(ascii: "n"): try expect("null"); return .null
        default:
            let start = position
            while let byte = current, "+-.0123456789eE".utf8.contains(byte) { position += 1 }
            let number = String(decoding: bytes[start..<position], as: UTF8.self)
            guard Double(number) != nil else { throw malformed() }
            return .number(number)
        }
    }

    private mutating func object() throws -> OrderedJSON {
        var members: [(key: String, value: OrderedJSON)] = []
        try expect("{")
        skipWhitespace()
        if current == UInt8(ascii: "}") { position += 1; return .object(members) }
        while true {
            skipWhitespace()
            let key = try string()
            skipWhitespace()
            try expect(":")
            members.append((key: key, value: try value()))
            skipWhitespace()
            if current == UInt8(ascii: ",") { position += 1; continue }
            try expect("}")
            return .object(members)
        }
    }

    private mutating func array() throws -> OrderedJSON {
        var items: [OrderedJSON] = []
        try expect("[")
        skipWhitespace()
        if current == UInt8(ascii: "]") { position += 1; return .array(items) }
        while true {
            items.append(try value())
            skipWhitespace()
            if current == UInt8(ascii: ",") { position += 1; continue }
            try expect("]")
            return .array(items)
        }
    }

    private mutating func string() throws -> String {
        let start = position
        try expect("\"")
        while let byte = current, byte != UInt8(ascii: "\"") {
            position += byte == UInt8(ascii: "\\") ? 2 : 1
        }
        try expect("\"")
        let quoted = Data(bytes[start..<position])
        guard let decoded = try? JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed) as? String
        else { throw malformed() }
        return decoded
    }
}
