//
//  DS4ToolCallStreamParser+GLM.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension DS4ToolCallStreamParser {
    // MARK: - GLM (agent_glm_tool_parse)

    mutating func parseGLM() {
        guard DS4Bytes.hasPrefix(raw, at: 0, Self.toolCallOpen) else {
            return
        }
        while state == .structural || state == .parameterValue {
            if state == .parameterValue {
                let closeStart = raw.count - Self.argValueClose.count
                guard closeStart >= parameterValueStart, DS4Bytes.hasSuffix(raw, Self.argValueClose) else {
                    return
                }
                endValue(valueRange: parameterValueStart..<closeStart, closeEnd: raw.count)
                continue
            }

            parsePosition = DS4Bytes.skipWhitespace(raw, from: parsePosition)
            guard parsePosition < raw.count else {
                return
            }
            var cursor = parsePosition
            if afterCall {
                if consumeNextCallOpen(at: cursor) { continue }
                return
            }

            if currentName == nil {
                let nameStart = DS4Bytes.skipWhitespace(raw, from: cursor)
                guard let lessThan = DS4Bytes.firstIndex(of: DS4Bytes.lessThan, in: raw, from: nameStart) else {
                    return
                }
                let atArgument = DS4Bytes.hasPrefix(raw, at: lessThan, Self.argKeyOpen)
                let atClose = DS4Bytes.hasPrefix(raw, at: lessThan, Self.toolCallClose)
                if !atArgument, !atClose {
                    if DS4Bytes.isPartialPrefix(raw, at: lessThan, Self.argKeyOpen)
                        || DS4Bytes.isPartialPrefix(raw, at: lessThan, Self.toolCallClose) {
                        return
                    }
                    fail("expected <arg_key> or </tool_call> in GLM tool call")
                    return
                }
                let name = DS4Bytes.trimmedRange(raw, nameStart..<lessThan)
                guard !name.isEmpty else {
                    fail("GLM tool call without function name")
                    return
                }
                resetCurrent()
                beginCall(name: DS4Bytes.string(raw[name]))
                parsePosition = lessThan
                cursor = lessThan
            }

            if DS4Bytes.hasPrefix(raw, at: cursor, Self.toolCallClose) {
                parsePosition += Self.toolCallClose.count
                pushCurrent()
                afterCall = true
                continue
            }
            if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.toolCallClose) {
                return
            }
            guard DS4Bytes.hasPrefix(raw, at: cursor, Self.argKeyOpen) else {
                if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.argKeyOpen) {
                    return
                }
                fail("expected <arg_key> in GLM tool call")
                return
            }
            cursor += Self.argKeyOpen.count
            guard let keyEnd = DS4Bytes.firstIndex(of: Self.argKeyClose, in: raw, from: cursor) else {
                return
            }
            let keyRange = DS4Bytes.trimmedRange(raw, cursor..<keyEnd)
            guard !keyRange.isEmpty else {
                fail("empty <arg_key> in GLM tool call")
                return
            }
            let key = DS4ToolTextEscaping.unescape(DS4Bytes.string(raw[keyRange]), closingTag: "</arg_key>")
            cursor = DS4Bytes.skipWhitespace(raw, from: keyEnd + Self.argKeyClose.count)
            guard DS4Bytes.hasPrefix(raw, at: cursor, Self.argValueOpen) else {
                if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.argValueOpen) {
                    return
                }
                fail("expected <arg_value> in GLM tool call")
                return
            }
            beginValue(name: key, isString: false, start: cursor + Self.argValueOpen.count)
        }
    }
}
