//
//  DS4ToolCallStreamParser+Qwen.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

extension DS4ToolCallStreamParser {
    // MARK: - Qwen (agent_qwen_tool_parse)

    mutating func parseQwen() {
        guard DS4Bytes.hasPrefix(raw, at: 0, Self.toolCallOpen) else {
            return
        }
        while state == .structural || state == .parameterValue {
            if state == .parameterValue {
                // The value may contain literal tool/reasoning tags; only its
                // own delimiter ends it. An unfinished value is rejected at EOF.
                let closeStart = raw.count - Self.qwenParameterClose.count
                guard closeStart >= parameterValueStart, DS4Bytes.hasSuffix(raw, Self.qwenParameterClose) else {
                    return
                }
                var valueStart = parameterValueStart
                var valueEnd = closeStart
                if valueStart < valueEnd, raw[valueStart] == DS4Bytes.newline {
                    valueStart += 1
                }
                if valueEnd > valueStart, raw[valueEnd - 1] == DS4Bytes.newline {
                    valueEnd -= 1
                }
                endValue(valueRange: valueStart..<valueEnd, closeEnd: raw.count)
                continue
            }

            parsePosition = DS4Bytes.skipWhitespace(raw, from: parsePosition)
            guard parsePosition < raw.count else {
                return
            }
            let cursor = parsePosition
            if afterCall {
                if consumeNextCallOpen(at: cursor) { continue }
                return
            }

            if currentName == nil {
                guard DS4Bytes.hasPrefix(raw, at: cursor, Self.functionOpen) else {
                    if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.functionOpen) {
                        return
                    }
                    fail("expected <function=...> in Qwen tool call")
                    return
                }
                let nameStart = cursor + Self.functionOpen.count
                guard let greaterThan = DS4Bytes.firstIndex(of: DS4Bytes.greaterThan, in: raw, from: nameStart) else {
                    return
                }
                let name = DS4Bytes.trimmedRange(raw, nameStart..<greaterThan)
                guard !name.isEmpty else {
                    fail("Qwen tool call without function name")
                    return
                }
                resetCurrent()
                beginCall(name: DS4Bytes.string(raw[name]))
                parsePosition = greaterThan + 1
                continue
            }

            if DS4Bytes.hasPrefix(raw, at: cursor, Self.functionClose) {
                let after = DS4Bytes.skipWhitespace(raw, from: cursor + Self.functionClose.count)
                if after >= raw.count || DS4Bytes.isPartialPrefix(raw, at: after, Self.toolCallClose) {
                    return
                }
                guard DS4Bytes.hasPrefix(raw, at: after, Self.toolCallClose) else {
                    fail("expected </tool_call> after </function>")
                    return
                }
                parsePosition = after + Self.toolCallClose.count
                pushCurrent()
                afterCall = true
                continue
            }
            if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.functionClose) {
                return
            }
            guard DS4Bytes.hasPrefix(raw, at: cursor, Self.qwenParameterOpen) else {
                if DS4Bytes.isPartialPrefix(raw, at: cursor, Self.qwenParameterOpen) {
                    return
                }
                fail("expected <parameter=...> or </function> in Qwen tool call")
                return
            }
            let keyStart = cursor + Self.qwenParameterOpen.count
            guard let greaterThan = DS4Bytes.firstIndex(of: DS4Bytes.greaterThan, in: raw, from: keyStart) else {
                return
            }
            let key = DS4Bytes.trimmedRange(raw, keyStart..<greaterThan)
            guard !key.isEmpty else {
                fail("empty <parameter=> name in Qwen tool call")
                return
            }
            beginValue(name: DS4Bytes.string(raw[key]), isString: false, start: greaterThan + 1)
        }
    }

    /// After a call of GLM or Qwen: `true` when another call opens, its opening tag consumed. Otherwise the
    /// parser waits for the rest of a partial tag or, when anything else follows, is done.
    mutating func consumeNextCallOpen(at cursor: Int) -> Bool {
        if DS4Bytes.hasPrefix(raw, at: cursor, Self.toolCallOpen) {
            parsePosition += Self.toolCallOpen.count
            afterCall = false
            return true
        }
        if !DS4Bytes.isPartialPrefix(raw, at: cursor, Self.toolCallOpen) {
            afterCall = false
            state = .done
        }
        return false
    }
}
