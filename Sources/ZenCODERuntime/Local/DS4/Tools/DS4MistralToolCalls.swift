//
//  DS4MistralToolCalls.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
//
//  Mistral 5 (Tekken v15) tool calls: `[TOOL_CALLS]name[ARGS]{json}`, one or
//  more adjacent calls committed by the end-of-turn token. Ported from ds4:
//  - DS4JSONReader: the byte-level JSON reader of ds4_json.h (json_ws,
//    json_lit, json_string, json_string_escape, json_skip_value, json_number,
//    json_raw_value, json_mistral_header, json_mistral_call), with the input
//    treated as a C string (a NUL byte or the end of the bytes stops it);
//  - DS4MistralToolCalls.parseCalls: agent_mistral_finish/agent_mistral_args
//    (ds4_agent.c), run once on the whole block;
//  - DS4MistralToolCalls.spacedJSON: qwen4_json + json_escape (ds4_server.c),
//    the separators of Python's json.dumps used by append_mistral_calls;
//  - DS4MistralToolPreview: agent_mistral_preview (ds4_agent.c), the live
//    preview of the calls while they stream, which never touches the parse.
//

import Foundation

/// Byte-level JSON reader over `bytes[index..<end]`, a port of ds4_json.h. A
/// position past `end` or on a NUL byte reads as the C string terminator.
struct DS4JSONReader {
    /// `JSON_MAX_NESTING`.
    static let maximumNesting = 256

    let bytes: [UInt8]
    let end: Int
    var index: Int

    init(_ bytes: [UInt8], from start: Int = 0, to end: Int? = nil) {
        self.bytes = bytes
        self.end = min(end ?? bytes.count, bytes.count)
        self.index = start
    }

    /// The byte at `index + offset`, 0 past the end.
    func peek(_ offset: Int = 0) -> UInt8 {
        let position = index + offset
        return position >= 0 && position < end ? bytes[position] : 0
    }

    var current: UInt8 {
        peek()
    }

    /// `isspace` in the C locale.
    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0D).contains(byte)
    }

    /// `json_ws`.
    mutating func skipSpace() {
        while current != 0, Self.isSpace(current) {
            index += 1
        }
    }

    /// `json_lit`: consumes `literal` when the input starts with it.
    mutating func literal(_ literal: [UInt8]) -> Bool {
        for (offset, byte) in literal.enumerated() where peek(offset) != byte {
            return false
        }
        index += literal.count
        return true
    }

    // MARK: - Strings

    /// `json_string`: the decoded bytes of the string at the current
    /// position (leading whitespace skipped), `nil` when it is malformed or
    /// incomplete.
    mutating func string() -> [UInt8]? {
        skipSpace()
        guard current == DS4Bytes.quote else {
            return nil
        }
        index += 1
        var output: [UInt8] = []
        while current != 0, current != DS4Bytes.quote {
            if current < 0x20 {
                return nil
            }
            if current != Self.backslash {
                output.append(current)
                index += 1
            } else if !stringEscape(into: &output) {
                return nil
            }
        }
        guard current == DS4Bytes.quote else {
            return nil
        }
        index += 1
        return output
    }

    /// `json_string_escape`: decodes the escape starting at the backslash
    /// under the cursor. On failure the cursor may have moved.
    mutating func stringEscape(into output: inout [UInt8]) -> Bool {
        guard peek(1) != 0 else {
            return false
        }
        let kind = peek(1)
        if kind == UInt8(ascii: "u") {
            // Neither tool APIs nor request strings can represent embedded NUL.
            guard var codePoint = unicodeEscape(), codePoint != 0 else {
                return false
            }
            if (0xD800...0xDBFF).contains(codePoint) {
                let low = index
                if current == 0 || (current == Self.backslash && peek(1) == 0) {
                    return false
                }
                if current == Self.backslash, peek(1) == UInt8(ascii: "u") {
                    guard let trailing = unicodeEscape() else {
                        return false
                    }
                    if (0xDC00...0xDFFF).contains(trailing) {
                        codePoint = 0x10000 + ((codePoint - 0xD800) << 10) + (trailing - 0xDC00)
                    } else {
                        index = low
                    }
                }
            }
            Self.appendUTF8(codePoint, to: &output)
            return true
        }
        let decoded: UInt8
        switch kind {
        case DS4Bytes.quote, Self.backslash, UInt8(ascii: "/"):
            decoded = kind
        case UInt8(ascii: "b"):
            decoded = 0x08
        case UInt8(ascii: "f"):
            decoded = 0x0C
        case UInt8(ascii: "n"):
            decoded = 0x0A
        case UInt8(ascii: "r"):
            decoded = 0x0D
        case UInt8(ascii: "t"):
            decoded = 0x09
        default:
            return false
        }
        output.append(decoded)
        index += 2
        return true
    }

    /// `json_u16`: `\uXXXX` under the cursor.
    private mutating func unicodeEscape() -> UInt32? {
        guard current == Self.backslash, peek(1) == UInt8(ascii: "u") else {
            return nil
        }
        var value: UInt32 = 0
        for offset in 2..<6 {
            guard let digit = Self.hexValue(peek(offset)) else {
                return nil
            }
            value = (value << 4) | digit
        }
        index += 6
        return value
    }

    /// `json_utf8_put`: surrogates and values beyond U+10FFFF become U+FFFD.
    static func appendUTF8(_ codePoint: UInt32, to output: inout [UInt8]) {
        var value = codePoint
        if value > 0x10FFFF || (0xD800...0xDFFF).contains(value) {
            value = 0xFFFD
        }
        if value <= 0x7F {
            output.append(UInt8(value))
        } else if value <= 0x7FF {
            output.append(UInt8(0xC0 | (value >> 6)))
            output.append(UInt8(0x80 | (value & 0x3F)))
        } else if value <= 0xFFFF {
            output.append(UInt8(0xE0 | (value >> 12)))
            output.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            output.append(UInt8(0x80 | (value & 0x3F)))
        } else {
            output.append(UInt8(0xF0 | (value >> 18)))
            output.append(UInt8(0x80 | ((value >> 12) & 0x3F)))
            output.append(UInt8(0x80 | ((value >> 6) & 0x3F)))
            output.append(UInt8(0x80 | (value & 0x3F)))
        }
    }

    private static func hexValue(_ byte: UInt8) -> UInt32? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            UInt32(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            UInt32(byte - UInt8(ascii: "a") + 10)
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            UInt32(byte - UInt8(ascii: "A") + 10)
        default:
            nil
        }
    }

    // MARK: - Values

    /// `json_skip_value_depth`.
    mutating func skipValue(depth: Int = 0) -> Bool {
        skipSpace()
        switch current {
        case DS4Bytes.quote:
            return string() != nil
        case UInt8(ascii: "{"):
            return skipObject(depth: depth)
        case UInt8(ascii: "["):
            return skipArray(depth: depth)
        default:
            if literal(Array("true".utf8)) || literal(Array("false".utf8)) || literal(Array("null".utf8)) {
                return true
            }
            return number()
        }
    }

    /// `json_skip_array_depth`.
    private mutating func skipArray(depth: Int) -> Bool {
        guard depth < Self.maximumNesting else {
            return false
        }
        skipSpace()
        guard current == UInt8(ascii: "[") else {
            return false
        }
        index += 1
        skipSpace()
        if current == UInt8(ascii: "]") {
            index += 1
            return true
        }
        while true {
            guard skipValue(depth: depth + 1) else {
                return false
            }
            skipSpace()
            if current == UInt8(ascii: "]") {
                index += 1
                return true
            }
            guard current == UInt8(ascii: ",") else {
                return false
            }
            index += 1
        }
    }

    /// `json_skip_object_depth`.
    private mutating func skipObject(depth: Int) -> Bool {
        guard depth < Self.maximumNesting else {
            return false
        }
        skipSpace()
        guard current == UInt8(ascii: "{") else {
            return false
        }
        index += 1
        skipSpace()
        if current == UInt8(ascii: "}") {
            index += 1
            return true
        }
        while true {
            guard string() != nil else {
                return false
            }
            skipSpace()
            guard current == UInt8(ascii: ":") else {
                return false
            }
            index += 1
            guard skipValue(depth: depth + 1) else {
                return false
            }
            skipSpace()
            if current == UInt8(ascii: "}") {
                index += 1
                return true
            }
            guard current == UInt8(ascii: ",") else {
                return false
            }
            index += 1
        }
    }

    /// `json_number`: the extent `strtod` accepts in the C locale (decimal and
    /// hexadecimal floats, `inf`, `infinity`, `nan`, `nan(…)`, with a sign).
    mutating func number() -> Bool {
        skipSpace()
        let bytes = self.bytes
        let end = self.end
        var cursor = index
        func byte(_ position: Int) -> UInt8 {
            position < end ? bytes[position] : 0
        }
        func isDigit(_ value: UInt8) -> Bool {
            value >= UInt8(ascii: "0") && value <= UInt8(ascii: "9")
        }
        func isHexDigit(_ value: UInt8) -> Bool {
            Self.hexValue(value) != nil
        }
        func matchesWord(_ word: String, at position: Int) -> Bool {
            for (offset, letter) in word.utf8.enumerated() where byte(position + offset) | 0x20 != letter {
                return false
            }
            return true
        }
        if byte(cursor) == UInt8(ascii: "+") || byte(cursor) == UInt8(ascii: "-") {
            cursor += 1
        }
        if matchesWord("infinity", at: cursor) {
            index = cursor + 8
            return true
        }
        if matchesWord("inf", at: cursor) {
            index = cursor + 3
            return true
        }
        if matchesWord("nan", at: cursor) {
            cursor += 3
            if byte(cursor) == UInt8(ascii: "(") {
                var close = cursor + 1
                while byte(close) == UInt8(ascii: "_") || isDigit(byte(close))
                    || (byte(close) | 0x20 >= UInt8(ascii: "a") && byte(close) | 0x20 <= UInt8(ascii: "z")) {
                    close += 1
                }
                if byte(close) == UInt8(ascii: ")") {
                    cursor = close + 1
                }
            }
            index = cursor
            return true
        }
        if byte(cursor) == UInt8(ascii: "0"), byte(cursor + 1) | 0x20 == UInt8(ascii: "x") {
            var hex = cursor + 2
            var digits = 0
            while isHexDigit(byte(hex)) {
                hex += 1
                digits += 1
            }
            if byte(hex) == UInt8(ascii: ".") {
                hex += 1
                while isHexDigit(byte(hex)) {
                    hex += 1
                    digits += 1
                }
            }
            if digits > 0 {
                index = Self.exponentEnd(after: hex, marker: UInt8(ascii: "p"), byte: byte)
                return true
            }
            // `0x` without digits: strtod reads the `0` only.
            index = cursor + 1
            return true
        }
        var digits = 0
        while isDigit(byte(cursor)) {
            cursor += 1
            digits += 1
        }
        if byte(cursor) == UInt8(ascii: ".") {
            cursor += 1
            while isDigit(byte(cursor)) {
                cursor += 1
                digits += 1
            }
        }
        guard digits > 0 else {
            return false
        }
        index = Self.exponentEnd(after: cursor, marker: UInt8(ascii: "e"), byte: byte)
        return true
    }

    /// The end of an optional exponent (`e`/`p`, an optional sign, at least
    /// one decimal digit) starting at `position`; `position` when absent.
    private static func exponentEnd(after position: Int, marker: UInt8, byte: (Int) -> UInt8) -> Int {
        guard byte(position) | 0x20 == marker else {
            return position
        }
        var cursor = position + 1
        if byte(cursor) == UInt8(ascii: "+") || byte(cursor) == UInt8(ascii: "-") {
            cursor += 1
        }
        let digitsStart = cursor
        while byte(cursor) >= UInt8(ascii: "0"), byte(cursor) <= UInt8(ascii: "9") {
            cursor += 1
        }
        return cursor > digitsStart ? cursor : position
    }

    /// `json_raw_value`: the extent of the value at the current position,
    /// leading whitespace excluded.
    mutating func rawValue() -> Range<Int>? {
        skipSpace()
        let start = index
        guard skipValue() else {
            return nil
        }
        return start..<index
    }

    // MARK: - Mistral

    /// `json_mistral_header`: `[TOOL_CALLS]name[ARGS]`, with whitespace
    /// allowed around each part, followed by `{`. Returns the name.
    mutating func mistralHeader() -> Range<Int>? {
        skipSpace()
        guard literal(DS4MistralToolCalls.callMarker) else {
            return nil
        }
        skipSpace()
        let start = index
        while current != 0, current != UInt8(ascii: "["), !Self.isSpace(current) {
            index += 1
        }
        let name = start..<index
        skipSpace()
        guard !name.isEmpty, literal(DS4MistralToolCalls.argumentsMarker) else {
            return nil
        }
        skipSpace()
        return current == UInt8(ascii: "{") ? name : nil
    }

    /// `json_mistral_call`: one call and the whitespace after it.
    mutating func mistralCall() -> (name: Range<Int>, arguments: Range<Int>)? {
        guard let name = mistralHeader(), let arguments = rawValue() else {
            return nil
        }
        skipSpace()
        return (name, arguments)
    }

    static let backslash = UInt8(ascii: "\\")
}

enum DS4MistralToolCalls {
    static let callMarker = Array("[TOOL_CALLS]".utf8)
    static let argumentsMarker = Array("[ARGS]".utf8)
    /// The error of a malformed block (`agent_mistral_finish`).
    static let malformedDetail = "expected [TOOL_CALLS]name[ARGS] followed by one JSON object"
    /// The error of a block not followed by the end-of-turn token
    /// (ds4_agent.c worker_run_turn): Mistral commits its calls with it.
    static let missingEndOfTurnDetail = "missing end of turn after tool call"

    /// `agent_mistral_finish`: every call of the block (`raw` starts with
    /// the `[TOOL_CALLS]` marker), or `nil` when any call is malformed, so a
    /// broken call never lets a valid one run.
    static func parseCalls(_ raw: [UInt8]) -> [DS4ToolCallStreamParser.Call]? {
        var reader = DS4JSONReader(raw)
        var calls: [DS4ToolCallStreamParser.Call] = []
        while reader.current != 0 {
            guard let call = reader.mistralCall(),
                  let arguments = parseArguments(raw, range: call.arguments) else {
                return nil
            }
            calls.append(DS4ToolCallStreamParser.Call(name: DS4Bytes.string(raw[call.name]), arguments: arguments))
        }
        return calls
    }

    /// `agent_mistral_args`: the members of a flat JSON object, keys not empty
    /// and not repeated. String values are decoded (`markedString`); the other
    /// values keep their raw JSON text.
    static func parseArguments(_ bytes: [UInt8], range: Range<Int>) -> [DS4ToolCallStreamParser.Argument]? {
        var reader = DS4JSONReader(bytes, from: range.lowerBound, to: range.upperBound)
        guard reader.literal(Array("{".utf8)) else {
            return nil
        }
        reader.skipSpace()
        var arguments: [DS4ToolCallStreamParser.Argument] = []
        if reader.current == UInt8(ascii: "}") {
            return arguments
        }
        var keys = Set<[UInt8]>()
        while true {
            guard let key = reader.string() else {
                return nil
            }
            reader.skipSpace()
            guard !key.isEmpty, !keys.contains(key), reader.literal(Array(":".utf8)) else {
                return nil
            }
            keys.insert(key)
            reader.skipSpace()
            let isString = reader.current == DS4Bytes.quote
            let value: String
            if isString {
                guard let decoded = reader.string() else {
                    return nil
                }
                value = DS4Bytes.string(decoded)
            } else {
                guard let raw = reader.rawValue() else {
                    return nil
                }
                value = DS4Bytes.string(bytes[raw])
            }
            arguments.append(
                DS4ToolCallStreamParser.Argument(name: DS4Bytes.string(key), rawValue: value, markedString: isString)
            )
            reader.skipSpace()
            if reader.current == UInt8(ascii: "}") {
                return arguments
            }
            guard reader.literal(Array(",".utf8)) else {
                return nil
            }
        }
    }

    /// `qwen4_json` (ds4_server.c): `json` with the separators of Python's
    /// `json.dumps(ensure_ascii=False)` (a space after `:` and `,` outside
    /// strings), every string decoded and escaped again, the key order kept.
    /// A malformed string ends the output there, like ds4_server.c.
    static func spacedJSON(_ json: String) -> String {
        let bytes = Array(json.utf8)
        var reader = DS4JSONReader(bytes)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + bytes.count / 8)
        while reader.current != 0 {
            if reader.current == DS4Bytes.quote {
                guard let value = reader.string() else {
                    break
                }
                appendEscaped(value, to: &output)
                continue
            }
            let byte = reader.current
            reader.index += 1
            if DS4JSONReader.isSpace(byte) {
                continue
            }
            output.append(byte)
            if byte == UInt8(ascii: ":") || byte == UInt8(ascii: ",") {
                output.append(0x20)
            }
        }
        return DS4Bytes.string(output)
    }

    /// `json_escape` (ds4_server.c): `"` and `\` get a backslash, newline,
    /// carriage return and tab their short escape, the other control bytes
    /// `\u00xx`; everything else, non-ASCII included, is written as is.
    static func appendEscaped(_ value: [UInt8], to output: inout [UInt8]) {
        output.append(DS4Bytes.quote)
        for byte in value {
            switch byte {
            case DS4Bytes.quote, DS4JSONReader.backslash:
                output.append(DS4JSONReader.backslash)
                output.append(byte)
            case 0x0A:
                output.append(contentsOf: Array("\\n".utf8))
            case 0x0D:
                output.append(contentsOf: Array("\\r".utf8))
            case 0x09:
                output.append(contentsOf: Array("\\t".utf8))
            case ..<0x20:
                output.append(contentsOf: Array(String(format: "\\u%04x", UInt32(byte)).utf8))
            default:
                output.append(byte)
            }
        }
        output.append(DS4Bytes.quote)
    }
}

/// `agent_mistral_preview`: the live preview of a Mistral block. Mistral
/// commits its calls only at the end of the turn, so the block is parsed once
/// by `DS4MistralToolCalls.parseCalls`; this projection shows the flat
/// arguments as they arrive without touching that parse. Offsets into the
/// growing block keep even a long string argument linear.
///
/// Differences from ds4-agent, which paints a terminal: the output is the
/// `DirectAgentToolCallPreview` fragments (`toolStarted`, `parameterStarted`,
/// the value bytes, `parameterEnded`), it is always produced, and an array or
/// object value is shown as raw JSON once complete instead of stopping the
/// preview. Anything unexpected stops the preview; the parse at the end of the
/// turn reports the error.
struct DS4MistralToolPreview: Sendable {
    enum Output: Sendable, Equatable {
        case toolStarted(String)
        case parameterStarted(String)
        /// Display bytes of the open value: decoded string bytes (control
        /// characters other than newline and tab stay escaped) or raw JSON.
        case valueBytes([UInt8])
        case parameterEnded
    }

    private enum State: Sendable {
        /// Before `[TOOL_CALLS]name[ARGS]{`.
        case call
        /// Before a key or the `}` that closes the arguments.
        case key
        /// Before a value.
        case value
        /// Inside a string value.
        case string
        /// Inside a non-string value starting at `start`.
        case other(start: Int)
        /// After a value, before `,` or `}`.
        case afterValue
        case stop
    }

    /// The tool and argument names ds4-agent can display (`tool_name`,
    /// `param_name`: 64-byte buffers).
    private static let nameLimit = 64

    private var state: State = .call
    /// Raw index up to which the block was consumed.
    private var position = 0
    /// Raw index up to which a delimiter search already looked.
    private var scanned = 0
    /// Nesting, string and escape state of an open array or object value.
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var output: [Output] = []

    /// Consumes the bytes of `raw` (the block, `[TOOL_CALLS]` included)
    /// added since the last call. Every step returns whether it consumed
    /// bytes or changed state; the loop ends when one has to wait.
    mutating func advance(_ raw: [UInt8]) {
        var progressing = true
        while progressing {
            switch state {
            case .call:
                progressing = advanceCall(raw)
            case .key:
                progressing = advanceKey(raw)
            case .value:
                progressing = advanceValue(raw)
            case .string:
                progressing = advanceString(raw)
            case let .other(start):
                progressing = advanceOther(raw, start: start)
            case .afterValue:
                progressing = advanceAfterValue(raw)
            case .stop:
                return
            }
        }
    }

    /// The fragments produced since the last call.
    mutating func takeOutput() -> [Output] {
        defer { output.removeAll() }
        return output
    }

    // MARK: - States

    /// The header is read once its `{` arrived.
    private mutating func advanceCall(_ raw: [UInt8]) -> Bool {
        guard let brace = DS4Bytes.firstIndex(of: UInt8(ascii: "{"), in: raw, from: max(position, scanned)) else {
            scanned = raw.count
            return false
        }
        var reader = DS4JSONReader(raw, from: position, to: brace + 1)
        guard let name = reader.mistralHeader(), name.count < Self.nameLimit,
              !raw[name].contains(where: Self.isControl) else {
            state = .stop
            return false
        }
        output.append(.toolStarted(DS4Bytes.string(raw[name])))
        position = brace + 1
        scanned = position
        state = .key
        return true
    }

    /// A key is read once a `:` after it arrived.
    private mutating func advanceKey(_ raw: [UInt8]) -> Bool {
        position = DS4Bytes.skipWhitespace(raw, from: position)
        guard position < raw.count else {
            return false
        }
        if raw[position] == UInt8(ascii: "}") {
            position += 1
            state = .call
            return true
        }
        guard raw[position] == DS4Bytes.quote else {
            state = .stop
            return false
        }
        // A quoted key within the limit, `:` and the whitespace around.
        let longest = Self.nameLimit * 6 + 16
        guard let colon = DS4Bytes.firstIndex(of: UInt8(ascii: ":"), in: raw, from: max(position, scanned)) else {
            scanned = raw.count
            if raw.count - position > longest {
                state = .stop
            }
            return false
        }
        var reader = DS4JSONReader(raw, from: position, to: colon + 1)
        guard let key = reader.string() else {
            // The `:` may be part of the key: look for the next one.
            scanned = colon + 1
            if scanned - position > longest {
                state = .stop
                return false
            }
            return true
        }
        reader.skipSpace()
        guard reader.index == colon, !key.isEmpty, key.count < Self.nameLimit,
              !key.contains(where: Self.isControl) else {
            state = .stop
            return false
        }
        output.append(.parameterStarted(DS4Bytes.string(key)))
        position = colon + 1
        scanned = position
        state = .value
        return true
    }

    private mutating func advanceValue(_ raw: [UInt8]) -> Bool {
        position = DS4Bytes.skipWhitespace(raw, from: position)
        guard position < raw.count else {
            return false
        }
        if raw[position] == DS4Bytes.quote {
            position += 1
            state = .string
            return true
        }
        depth = 0
        inString = false
        escaped = false
        state = .other(start: position)
        return true
    }

    /// `agent_mistral_preview_string`: one scalar or escape at a time, so a
    /// fragment never splits a UTF-8 scalar.
    private mutating func advanceString(_ raw: [UInt8]) -> Bool {
        var bytes: [UInt8] = []
        defer {
            if !bytes.isEmpty {
                output.append(.valueBytes(bytes))
            }
        }
        while position < raw.count {
            let byte = raw[position]
            if byte == DS4Bytes.quote {
                if !bytes.isEmpty {
                    output.append(.valueBytes(bytes))
                    bytes.removeAll()
                }
                output.append(.parameterEnded)
                position += 1
                state = .afterValue
                return true
            }
            if byte == DS4JSONReader.backslash {
                var reader = DS4JSONReader(raw, from: position)
                var decoded: [UInt8] = []
                guard reader.stringEscape(into: &decoded) else {
                    // Incomplete until twelve bytes (a surrogate pair) are there.
                    if raw.count - position >= 12 {
                        state = .stop
                    }
                    return false
                }
                let escape = raw[position..<reader.index]
                position = reader.index
                // Terminal controls stay escaped, even when written as \u.
                if let first = decoded.first, Self.isControl(first), first != 0x0A, first != 0x09 {
                    bytes.append(contentsOf: escape)
                } else {
                    bytes.append(contentsOf: decoded)
                }
                continue
            }
            let length = Self.utf8Length(byte)
            guard raw.count - position >= length else {
                return false
            }
            let scalar = raw[position..<(position + length)]
            if scalar.contains(where: Self.isControl) {
                state = .stop
                return false
            }
            bytes.append(contentsOf: scalar)
            position += length
        }
        return false
    }

    /// A non-string value: a number or literal ends before the first `,`,
    /// `}` or whitespace, an array or object after its closing bracket. It is
    /// shown once complete and valid (`json_skip_value`).
    private mutating func advanceOther(_ raw: [UInt8], start: Int) -> Bool {
        let nested = raw[start] == UInt8(ascii: "[") || raw[start] == UInt8(ascii: "{")
        var valueEnd: Int?
        while position < raw.count, valueEnd == nil {
            let byte = raw[position]
            if !nested {
                if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || DS4Bytes.isWhitespace(byte) {
                    valueEnd = position
                } else {
                    position += 1
                }
                continue
            }
            position += 1
            if inString {
                if escaped {
                    escaped = false
                } else if byte == DS4JSONReader.backslash {
                    escaped = true
                } else if byte == DS4Bytes.quote {
                    inString = false
                }
            } else if byte == DS4Bytes.quote {
                inString = true
            } else if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{") {
                depth += 1
            } else if byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 {
                    valueEnd = position
                }
            }
        }
        guard let valueEnd else {
            return false
        }
        var reader = DS4JSONReader(raw, from: start, to: valueEnd)
        guard reader.skipValue(), reader.index == valueEnd else {
            state = .stop
            return false
        }
        output.append(.valueBytes(Array(raw[start..<valueEnd])))
        output.append(.parameterEnded)
        position = valueEnd
        state = .afterValue
        return true
    }

    private mutating func advanceAfterValue(_ raw: [UInt8]) -> Bool {
        position = DS4Bytes.skipWhitespace(raw, from: position)
        guard position < raw.count else {
            return false
        }
        switch raw[position] {
        case UInt8(ascii: ","):
            position += 1
            state = .key
            return true
        case UInt8(ascii: "}"):
            position += 1
            state = .call
            return true
        default:
            state = .stop
            return false
        }
    }

    // MARK: - Helpers

    /// `iscntrl` in the C locale.
    private static func isControl(_ byte: UInt8) -> Bool {
        byte < 0x20 || byte == 0x7F
    }

    /// `renderer_utf8_need`: the length of the scalar a lead byte starts
    /// (1 for ASCII, a continuation or an invalid byte).
    private static func utf8Length(_ byte: UInt8) -> Int {
        switch byte {
        case 0xC2...0xDF:
            2
        case 0xE0...0xEF:
            3
        case 0xF0...0xF4:
            4
        default:
            1
        }
    }
}
