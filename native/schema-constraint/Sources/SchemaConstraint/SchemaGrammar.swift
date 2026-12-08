/// Follows JSON text byte by byte and knows whether each next byte still fits a
/// JSON Schema.
///
/// What forced output looks like:
/// - Object fields come in schema order. Optional fields may be left out.
/// - An object that declares properties accepts only those properties.
/// - Whitespace is limited to `maxWhitespace` bytes in a row, and only where
///   pretty-printed JSON puts it, so a model cannot loop on spaces.
/// - Numbers hold at most `maxDigits` digits after the point. A longer whole
///   part or exponent gives up (see `State.hasGivenUp`), never cuts the number.
/// - Strings are valid UTF-8. `\u` escapes of surrogates are left out, since an
///   unpaired one cannot be decoded; those characters are written directly.
///
/// A schema keyword this type cannot enforce is an error, never ignored.
public final class SchemaGrammar: Sendable {
    static let maxWhitespace: UInt8 = 20
    static let maxDigits: UInt8 = 40
    /// A schema whose `anyOf` choices overlap more than this gives up.
    static let maxThreads = 128

    struct Property {
        /// The JSON-encoded name followed by its closing quote.
        let encodedName: [UInt8]
        let value: Int
        let isRequired: Bool
    }

    struct ObjectRule {
        let properties: [Property]
        /// Value rule for free-form keys (a Crystal `Hash`).
        let freeValue: Int?

        func canClose(from next: Int) -> Bool { !properties[next...].contains { $0.isRequired } }
    }

    enum Rule {
        case pending
        case string
        case dateTime
        case number(isInteger: Bool)
        case literals([Int])
        case object(Int)
        case array(item: Int)
        case anyOf([Int])
    }

    enum NumberPhase: UInt8 { case minus, zero, integer, point, fraction, exponentMark, exponentSign, exponent }

    /// One unfinished piece of JSON. A thread's stack holds the innermost last.
    enum Frame: Hashable {
        case value(Int)
        /// `typed` is the first literal of the rule that fits the text so far.
        case literal(rule: Int, typed: Int, position: Int)
        case string(utf8: UInt8)
        case escape
        case hex(left: UInt8, afterD: Bool)
        case number(NumberPhase, digits: UInt8, isInteger: Bool)
        case dateTime(position: UInt8, previous: UInt8)
        case beforeKey(Int, next: Int, mayClose: Bool)
        /// `typed` is the first property from `next` on that fits the text so far.
        case key(Int, next: Int, typed: Int, position: Int)
        case colon(value: Int)
        case afterMember(Int, next: Int)
        case arrayStart(item: Int)
        case afterItem(item: Int)
        case numberTooLong
    }

    struct Thread: Hashable {
        var stack: [Frame]
        var whitespace: UInt8
    }

    /// Every way the text so far can still be read. More than one thread is
    /// alive only while alternatives share a beginning.
    public struct State: Hashable {
        var threads: [Thread]
        /// The text went past what the checker can follow: an overlong number
        /// or too many overlapping choices. The caller must report an error.
        public internal(set) var hasGivenUp = false
        public var isDead: Bool { threads.isEmpty && !hasGivenUp }
    }

    let rules: [Rule]
    let objects: [ObjectRule]
    let literals: [[UInt8]]
    let root: Int

    public convenience init(schema text: String) throws {
        var compiler = SchemaCompiler(document: try OrderedJSON.parse(text))
        let root = try compiler.compileDocument()
        self.init(rules: compiler.rules, objects: compiler.objects, literals: compiler.literals, root: root)
    }

    private init(rules: [Rule], objects: [ObjectRule], literals: [[UInt8]], root: Int) {
        self.rules = rules
        self.objects = objects
        self.literals = literals
        self.root = root
    }

    /// The state before any text. Leading whitespace is already used up.
    public var start: State {
        State(threads: [Thread(stack: [.value(root)], whitespace: Self.maxWhitespace)])
    }

    /// True when the text so far is a whole value that fits the schema.
    public func isComplete(_ state: State) -> Bool {
        state.threads.contains { thread in
            if thread.stack.isEmpty { return true }
            guard thread.stack.count == 1, case .number(let phase, _, _) = thread.stack[0] else { return false }
            return Self.canEnd(phase)
        }
    }

    public func advance(_ state: State, _ byte: UInt8) -> State {
        if state.hasGivenUp { return state }
        var next: [Thread] = []
        for thread in state.threads { step(thread, byte, &next) }
        if next.count > Self.maxThreads || next.contains(where: { $0.stack.last == .numberTooLong }) {
            return State(threads: [], hasGivenUp: true)
        }
        return State(threads: next)
    }

    public func advance<Bytes: Sequence>(_ state: State, bytes: Bytes) -> State where Bytes.Element == UInt8 {
        var state = state
        for byte in bytes {
            state = advance(state, byte)
            if state.isDead { break }
        }
        return state
    }

    // MARK: - One byte

    private func step(_ thread: Thread, _ byte: UInt8, _ out: inout [Thread]) {
        guard let top = thread.stack.last else { return }

        func replaceTop(_ frames: Frame...) {
            var stack = thread.stack
            stack.removeLast()
            stack.append(contentsOf: frames)
            emit(stack, &out)
        }
        func acceptWhitespace() -> Bool {
            guard byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 else { return false }
            if thread.whitespace < Self.maxWhitespace {
                out.append(Thread(stack: thread.stack, whitespace: thread.whitespace + 1))
            }
            return true
        }

        switch top {
        case .value(let rule):
            if acceptWhitespace() { return }
            begin(rule, byte, under: Array(thread.stack.dropLast()), &out)

        case .literal(let rule, let typed, let position):
            continueLiteral(rule, typed: typed, position, byte, under: Array(thread.stack.dropLast()), &out)

        case .string(let utf8):
            if utf8 == 0, byte == UInt8(ascii: "\"") { return replaceTop() }
            if utf8 == 0, byte == UInt8(ascii: "\\") { return replaceTop(.escape) }
            guard let next = Self.nextUTF8(utf8, byte) else { return }
            if next == utf8 { out.append(thread) } else { replaceTop(.string(utf8: next)) }

        case .escape:
            if byte == UInt8(ascii: "u") { return replaceTop(.hex(left: 4, afterD: false)) }
            if "\"\\/bfnrt".utf8.contains(byte) { replaceTop(.string(utf8: 0)) }

        case .hex(let left, let afterD):
            guard Self.isHex(byte) else { return }
            if left == 3, afterD, !(0x30...0x37).contains(byte) { return }
            if left == 1 { return replaceTop(.string(utf8: 0)) }
            replaceTop(.hex(left: left - 1, afterD: left == 4 && (byte | 0x20) == UInt8(ascii: "d")))

        case .number(let phase, let digits, let isInteger):
            if let next = Self.nextNumber(phase, digits, isInteger, byte) { return replaceTop(next) }
            if Self.isDigit(byte), phase == .integer || phase == .exponent { return replaceTop(.numberTooLong) }
            // A number has no closing mark: this byte belongs to what follows it.
            if Self.canEnd(phase) {
                step(Thread(stack: Array(thread.stack.dropLast()), whitespace: 0), byte, &out)
            }

        case .dateTime(let position, let previous):
            guard let next = Self.nextDateTime(position, previous, byte) else { return }
            if next == Self.dateTimeEnd { return replaceTop() }
            replaceTop(.dateTime(position: next, previous: [6, 9, 12].contains(next) ? byte : 0))

        case .beforeKey(let id, let next, let mayClose):
            if acceptWhitespace() { return }
            let object = objects[id]
            if byte == UInt8(ascii: "}"), mayClose, object.canClose(from: next) { return replaceTop() }
            guard byte == UInt8(ascii: "\"") else { return }
            if let freeValue = object.freeValue {
                return replaceTop(.afterMember(id, next: next), .colon(value: freeValue), .string(utf8: 0))
            }
            if next < object.properties.count { replaceTop(.key(id, next: next, typed: next, position: 0)) }

        case .key(let id, let next, let typed, let position):
            let properties = objects[id].properties
            let soFar = properties[typed].encodedName.prefix(position)
            // Optional properties may be skipped, up to the next required one.
            for index in next..<properties.count {
                let name = properties[index].encodedName
                if name.count > position, name[position] == byte, name.prefix(position) == soFar {
                    if position + 1 < name.count { return replaceTop(.key(id, next: next, typed: index, position: position + 1)) }
                    return replaceTop(.afterMember(id, next: index + 1), .colon(value: properties[index].value))
                }
                if properties[index].isRequired { return }
            }

        case .colon(let value):
            if byte == UInt8(ascii: ":") { replaceTop(.value(value)) }

        case .afterMember(let id, let next):
            let object = objects[id]
            // Whitespace here leads only to the closing brace.
            if object.canClose(from: next), acceptWhitespace() { return }
            if byte == UInt8(ascii: ","), thread.whitespace == 0, next < object.properties.count || object.freeValue != nil {
                return replaceTop(.beforeKey(id, next: next, mayClose: false))
            }
            if byte == UInt8(ascii: "}"), object.canClose(from: next) { replaceTop() }

        case .arrayStart(let item):
            if acceptWhitespace() { return }
            if byte == UInt8(ascii: "]") { return replaceTop() }
            begin(item, byte, under: thread.stack.dropLast() + [.afterItem(item: item)], &out)

        case .afterItem(let item):
            if acceptWhitespace() { return }
            if byte == UInt8(ascii: ","), thread.whitespace == 0 { return replaceTop(.afterItem(item: item), .value(item)) }
            if byte == UInt8(ascii: "]") { replaceTop() }

        case .numberTooLong:
            return
        }
    }

    /// Literals that share a beginning are followed together, so an enum of any
    /// size is one thread. Two threads remain where one number begins another.
    private func continueLiteral(_ rule: Int, typed: Int, _ position: Int, _ byte: UInt8, under stack: [Frame], _ out: inout [Thread]) {
        guard case .literals(let ids) = rules[rule] else { return }
        let soFar = literals[typed].prefix(position)
        let fitting = ids.filter { literals[$0].count > position && literals[$0][position] == byte && literals[$0].prefix(position) == soFar }
        if fitting.contains(where: { literals[$0].count == position + 1 }) { emit(stack, &out) }
        if let longer = fitting.first(where: { literals[$0].count > position + 1 }) {
            emit(stack + [.literal(rule: rule, typed: longer, position: position + 1)], &out)
        }
    }

    /// Starts a value of `rule` with its first byte, above `stack`.
    private func begin(_ rule: Int, _ byte: UInt8, under stack: [Frame], _ out: inout [Thread]) {
        switch rules[rule] {
        case .pending:
            return
        case .string:
            if byte == UInt8(ascii: "\"") { emit(stack + [.string(utf8: 0)], &out) }
        case .dateTime:
            if byte == UInt8(ascii: "\"") { emit(stack + [.dateTime(position: 0, previous: 0)], &out) }
        case .number(let isInteger):
            switch byte {
            case UInt8(ascii: "-"): emit(stack + [.number(.minus, digits: 0, isInteger: isInteger)], &out)
            case UInt8(ascii: "0"): emit(stack + [.number(.zero, digits: 1, isInteger: isInteger)], &out)
            case UInt8(ascii: "1")...UInt8(ascii: "9"): emit(stack + [.number(.integer, digits: 1, isInteger: isInteger)], &out)
            default: return
            }
        case .literals(let ids):
            continueLiteral(rule, typed: ids[0], 0, byte, under: stack, &out)
        case .object(let id):
            if byte == UInt8(ascii: "{") { emit(stack + [.beforeKey(id, next: 0, mayClose: true)], &out) }
        case .array(let item):
            if byte == UInt8(ascii: "[") { emit(stack + [.arrayStart(item: item)], &out) }
        case .anyOf(let options):
            for option in options { begin(option, byte, under: stack, &out) }
        }
    }

    private func emit(_ stack: [Frame], _ out: inout [Thread]) {
        let thread = Thread(stack: stack, whitespace: 0)
        if out.isEmpty || !out.contains(thread) { out.append(thread) }
    }

    // MARK: - Byte tables

    static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    static func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || (0x61...0x66).contains(byte | 0x20) }

    /// UTF-8 progress inside a string: 0 is between characters, 1 to 3 are plain
    /// continuation bytes still due, 4 to 7 are the second byte after E0, ED, F0
    /// and F4, whose ranges are narrower. Nil when the byte does not fit.
    static func nextUTF8(_ state: UInt8, _ byte: UInt8) -> UInt8? {
        switch state {
        case 0:
            switch byte {
            case 0x20...0x7F: return 0
            case 0xC2...0xDF: return 1
            case 0xE0: return 4
            case 0xED: return 5
            case 0xE1...0xEF: return 2
            case 0xF0: return 6
            case 0xF1...0xF3: return 3
            case 0xF4: return 7
            default: return nil
            }
        case 4: return (0xA0...0xBF).contains(byte) ? 1 : nil
        case 5: return (0x80...0x9F).contains(byte) ? 1 : nil
        case 6: return (0x90...0xBF).contains(byte) ? 2 : nil
        case 7: return (0x80...0x8F).contains(byte) ? 2 : nil
        default: return (0x80...0xBF).contains(byte) ? state - 1 : nil
        }
    }

    static func canEnd(_ phase: NumberPhase) -> Bool {
        phase == .zero || phase == .integer || phase == .fraction || phase == .exponent
    }

    private static func nextNumber(_ phase: NumberPhase, _ digits: UInt8, _ isInteger: Bool, _ byte: UInt8) -> Frame? {
        func to(_ next: NumberPhase, _ digits: UInt8) -> Frame { .number(next, digits: digits, isInteger: isInteger) }
        if isDigit(byte) {
            switch phase {
            case .minus: return to(byte == 0x30 ? .zero : .integer, 1)
            case .zero: return nil
            case .integer, .fraction, .exponent: return digits < maxDigits ? to(phase, digits + 1) : nil
            case .point: return to(.fraction, 1)
            case .exponentMark, .exponentSign: return to(.exponent, 1)
            }
        }
        if isInteger { return nil }
        if byte == UInt8(ascii: "."), phase == .zero || phase == .integer { return to(.point, 0) }
        if byte | 0x20 == UInt8(ascii: "e"), phase == .zero || phase == .integer || phase == .fraction { return to(.exponentMark, 0) }
        if byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-"), phase == .exponentMark { return to(.exponentSign, 0) }
        return nil
    }

    private static let dateTimeEnd: UInt8 = 255

    /// `2026-12-08T14:30:00Z` or with an offset such as `-05:00`. Every field is
    /// in range; a day past the end of a short month is not caught.
    private static func nextDateTime(_ position: UInt8, _ previous: UInt8, _ byte: UInt8) -> UInt8? {
        func digit(_ range: ClosedRange<UInt8>) -> UInt8? { range.contains(byte &- 0x30) ? position + 1 : nil }
        func mark(_ character: Unicode.Scalar) -> UInt8? { byte == UInt8(ascii: character) ? position + 1 : nil }
        let tens = previous &- 0x30
        switch position {
        case 0...3, 15, 18: return digit(0...9)
        case 4, 7: return mark("-")
        case 5: return digit(0...1)
        case 6: return tens == 0 ? digit(1...9) : digit(0...2)
        case 8: return digit(0...3)
        case 9: return tens == 0 ? digit(1...9) : tens == 3 ? digit(0...1) : digit(0...9)
        case 10: return mark("T")
        case 11: return digit(0...2)
        case 12: return tens == 2 ? digit(0...3) : digit(0...9)
        case 13, 16, 23: return mark(":")
        case 14, 17, 24: return digit(0...5)
        case 19:
            if byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-") { return 21 }
            return mark("Z")
        case 20: return byte == UInt8(ascii: "\"") ? dateTimeEnd : nil
        case 21: return byte == UInt8(ascii: "0") ? 22 : byte == UInt8(ascii: "1") ? 26 : nil
        case 22: return digit(0...9)
        case 25: return digit(0...9) == nil ? nil : 20
        case 26: return (0x30...0x34).contains(byte) ? 23 : nil
        default: return nil
        }
    }
}

// MARK: - Schema to rules

private struct SchemaCompiler {
    let document: OrderedJSON
    var rules: [SchemaGrammar.Rule] = []
    var objects: [SchemaGrammar.ObjectRule] = []
    var literals: [[UInt8]] = []
    private var ruleForReference: [String: Int] = [:]
    private var anyValueRule: Int?

    private static let enforced: Set<String> = [
        "type", "properties", "required", "additionalProperties", "items", "enum", "const", "anyOf", "$ref", "format",
    ]
    private static let descriptive: Set<String> = [
        "$schema", "$id", "$defs", "definitions", "title", "description", "default", "examples", "$comment",
    ]

    init(document: OrderedJSON) { self.document = document }

    mutating func compileDocument() throws -> Int {
        let root = try reference("#")
        for index in rules.indices { try rejectEndlessChoice(index, visiting: []) }
        return root
    }

    private mutating func add(_ rule: SchemaGrammar.Rule) -> Int {
        rules.append(rule)
        return rules.count - 1
    }

    private mutating func addLiterals(_ texts: [String]) -> Int {
        let first = literals.count
        literals.append(contentsOf: texts.map { Array($0.utf8) })
        return add(.literals(Array(first..<literals.count)))
    }

    private mutating func reference(_ path: String) throws -> Int {
        if let known = ruleForReference[path] { return known }
        let target: OrderedJSON?
        if path == "#" {
            target = document
        } else {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == "#", parts[1] == "$defs" || parts[1] == "definitions" else {
                throw SchemaError("schema reference \(path) is not supported")
            }
            target = document[parts[1]]?[parts[2]]
        }
        guard let target else { throw SchemaError("schema reference \(path) does not exist") }
        // Reserved first, so a type that contains itself points back here.
        let reserved = add(.pending)
        ruleForReference[path] = reserved
        rules[reserved] = .anyOf([try compile(target)])
        return reserved
    }

    private mutating func compile(_ schema: OrderedJSON) throws -> Int {
        if case .bool(true) = schema { return anyValue() }
        guard case .object(let members) = schema else { throw SchemaError("schema must be a JSON object") }
        for (key, _) in members where !Self.enforced.contains(key) && !Self.descriptive.contains(key) {
            throw SchemaError("schema keyword \(key) cannot be enforced")
        }
        let constraints = Set(members.map(\.key)).intersection(Self.enforced)
        func requireAlone(_ key: String, with allowed: Set<String> = []) throws {
            let others = constraints.subtracting(allowed).subtracting([key])
            if !others.isEmpty { throw SchemaError("schema keyword \(key) cannot be combined with \(others.sorted().joined(separator: ", "))") }
        }

        if let target = schema["$ref"] {
            try requireAlone("$ref")
            guard let path = target.stringValue else { throw SchemaError("$ref must be text") }
            return try reference(path)
        }
        if let anyOf = schema["anyOf"] {
            try requireAlone("anyOf")
            guard case .array(let options) = anyOf, !options.isEmpty else { throw SchemaError("anyOf must be a list with choices") }
            var choices: [Int] = []
            for option in options { choices.append(try compile(option)) }
            return add(.anyOf(choices))
        }
        if let list = schema["enum"] {
            try requireAlone("enum", with: ["type"])
            guard case .array(let values) = list, !values.isEmpty else { throw SchemaError("enum must be a list with values") }
            for value in values { try Self.requireType(of: value, in: schema) }
            return addLiterals(try values.map(Self.encode))
        }
        if let value = schema["const"] {
            try requireAlone("const", with: ["type"])
            try Self.requireType(of: value, in: schema)
            return addLiterals([try Self.encode(value)])
        }

        switch schema["type"] {
        case .string(let type)?:
            return try compile(type: type, schema)
        case .array(let types)?:
            var choices: [Int] = []
            for type in types {
                guard let name = type.stringValue else { throw SchemaError("schema type must be text") }
                choices.append(try compile(type: name, schema))
            }
            guard !choices.isEmpty else { throw SchemaError("schema type list is empty") }
            return add(.anyOf(choices))
        case nil:
            if constraints.isEmpty { return anyValue() }
            throw SchemaError("schema needs a type beside \(constraints.sorted().joined(separator: ", "))")
        default:
            throw SchemaError("schema type must be text or a list")
        }
    }

    private mutating func compile(type: String, _ schema: OrderedJSON) throws -> Int {
        if type != "string", type != "null", schema["format"] != nil { throw SchemaError("format cannot be enforced on type \(type)") }
        switch type {
        case "string":
            switch schema["format"]?.stringValue {
            case nil:
                guard schema["format"] == nil else { throw SchemaError("string format must be text") }
                return add(.string)
            case "date-time": return add(.dateTime)
            case let format?: throw SchemaError("string format \(format) cannot be enforced")
            }
        case "integer": return add(.number(isInteger: true))
        case "number": return add(.number(isInteger: false))
        case "boolean": return addLiterals(["true", "false"])
        case "null": return addLiterals(["null"])
        case "array": return add(.array(item: try schema["items"].map { try compile($0) } ?? anyValue()))
        case "object": return try compileObject(schema)
        default: throw SchemaError("schema type \(type) is not supported")
        }
    }

    private mutating func compileObject(_ schema: OrderedJSON) throws -> Int {
        var requiredNames: Set<String> = []
        if let required = schema["required"] {
            guard case .array(let names) = required, names.allSatisfy({ $0.stringValue != nil }) else { throw SchemaError("required must be a list of names") }
            requiredNames = Set(names.compactMap(\.stringValue))
        }
        var properties: [SchemaGrammar.Property] = []
        if let declared = schema["properties"] {
            guard case .object(let members) = declared else { throw SchemaError("properties must be an object") }
            for (name, value) in members {
                let encodedName = Array(Self.encode(name).utf8.dropFirst())
                properties.append(.init(encodedName: encodedName, value: try compile(value), isRequired: requiredNames.contains(name)))
                requiredNames.remove(name)
            }
        }
        if let missing = requiredNames.sorted().first { throw SchemaError("required property \(missing) is not declared") }

        var freeValue: Int?
        switch schema["additionalProperties"] {
        case .bool(false)?: break
        case .object?:
            guard properties.isEmpty else { throw SchemaError("additionalProperties cannot be combined with properties") }
            freeValue = try schema["additionalProperties"].map { try compile($0) }
        case nil, .bool(true)?:
            if properties.isEmpty { freeValue = anyValue() }
        default:
            throw SchemaError("additionalProperties must be a schema, true or false")
        }
        objects.append(.init(properties: properties, freeValue: freeValue))
        return add(.object(objects.count - 1))
    }

    private mutating func anyValue() -> Int {
        if let known = anyValueRule { return known }
        let any = add(.pending)
        anyValueRule = any
        objects.append(.init(properties: [], freeValue: any))
        let object = add(.object(objects.count - 1))
        let choices = [add(.string), add(.number(isInteger: false)), addLiterals(["true", "false", "null"]), object, add(.array(item: any))]
        rules[any] = .anyOf(choices)
        return any
    }

    private func rejectEndlessChoice(_ index: Int, visiting: Set<Int>) throws {
        guard case .anyOf(let choices) = rules[index] else { return }
        if visiting.contains(index) { throw SchemaError("schema refers to itself without a value in between") }
        for choice in choices { try rejectEndlessChoice(choice, visiting: visiting.union([index])) }
    }

    private static func requireType(of value: OrderedJSON, in schema: OrderedJSON) throws {
        let types: [String]
        switch schema["type"] {
        case nil: return
        case .string(let type)?: types = [type]
        case .array(let list)?: types = list.compactMap(\.stringValue)
        default: throw SchemaError("schema type must be text or a list")
        }
        let fits: Bool
        switch value {
        case .string: fits = types.contains("string")
        case .bool: fits = types.contains("boolean")
        case .null: fits = types.contains("null")
        case .number(let text): fits = types.contains("number") || (types.contains("integer") && Int(text) != nil)
        case .object, .array: fits = false
        }
        if !fits { throw SchemaError("an enum or const value does not match type \(types.joined(separator: ", "))") }
    }

    private static func encode(_ value: OrderedJSON) throws -> String {
        switch value {
        case .string(let text): return encode(text)
        case .number(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return "null"
        case .object, .array: throw SchemaError("enum and const support text, numbers, booleans and null")
        }
    }

    private static func encode(_ text: String) -> String {
        var encoded = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": encoded += "\\\""
            case "\\": encoded += "\\\\"
            case "\n": encoded += "\\n"
            case "\r": encoded += "\\r"
            case "\t": encoded += "\\t"
            case "\u{0}"..<"\u{20}":
                let hex = String(scalar.value, radix: 16)
                encoded += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: encoded.unicodeScalars.append(scalar)
            }
        }
        return encoded + "\""
    }
}
