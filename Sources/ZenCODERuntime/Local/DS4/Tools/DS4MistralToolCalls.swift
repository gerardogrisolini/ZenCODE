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

    enum State: Sendable {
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

    var state: State = .call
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
