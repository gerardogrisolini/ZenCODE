//
//  DS4JSONReader.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 19/12/26.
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
