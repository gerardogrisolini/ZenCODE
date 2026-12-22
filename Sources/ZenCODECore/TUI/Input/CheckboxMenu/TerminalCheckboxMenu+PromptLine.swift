//
//  TerminalCheckboxMenu+PromptLine.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ZenCODERuntime

extension TerminalCheckboxMenu {
    static func promptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> String? {
        let rawInput = TerminalRawInput()
        guard rawInput.beginRawMode() else {
            return fallbackPromptLine(
                title: title, prompt: prompt, defaultValue: defaultValue,
                allowEmpty: allowEmpty, help: help, reservedBottomRows: reservedBottomRows
            )
        }
        let modal = TerminalModalSession()
        let layoutCancelled = modal.cancellationCheck
        let cancel: @Sendable () -> Bool = { layoutCancelled() || shouldCancel?() == true }
        var inputBuffer = ""
        defer {
            rawInput.restoreRawMode()
            modal.close()
        }
        let suffix = defaultValue.map { " [\($0)]" } ?? ""
        let frameTitle = TerminalMenuFrame.title
        func repaint(_ value: String) {
            modal.update(.init(title: title, help: inputHelpLines(help),
                lines: [.init(text: "\(prompt)\(suffix): ", itemIndex: 0)],
                focusedIndex: 0, input: value, frameTitle: frameTitle))
        }
        while true {
            if cancel() { return nil }
            let generation = TerminalResizeCoordinator.shared.currentGeneration()
            repaint(inputBuffer)
            switch readInputLine(rawInput: rawInput, shouldCancel: cancel,
                                 initialValue: inputBuffer, resizeGeneration: generation,
                                 onChange: repaint) {
            case let .resized(value): inputBuffer = value
            case let .submitted(rawValue):
                guard !modal.isCancelled else { return nil }
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                inputBuffer = ""
                if value == "?", help != nil { continue }
                if value.isEmpty, let defaultValue { return modal.accepted(defaultValue) }
                if value.isEmpty, allowEmpty { return modal.accepted("") }
                if !value.isEmpty { return modal.accepted(value) }
            case .cancel, .endOfInput: return nil
            }
        }
    }

    static func fallbackPromptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int
    ) -> String? {
        readPromptLine(
            title: title, prompt: prompt, defaultValue: defaultValue,
            allowEmpty: allowEmpty, help: help, reservedBottomRows: reservedBottomRows
        ) {
            Swift.readLine().map(InputLineReadResult.submitted) ?? .endOfInput
        }
    }

    static func readPromptLine(
        title: String,
        prompt: String,
        defaultValue: String?,
        allowEmpty: Bool,
        help: String?,
        reservedBottomRows: Int,
        screen: TerminalPrimaryScreen? = nil,
        read: () -> InputLineReadResult
    ) -> String? {
        let modal = TerminalModalSession(screen: screen)
        defer { modal.close() }
        let frameTitle = TerminalMenuFrame.title
        var inputBuffer = ""
        while true {
            guard !modal.isCancelled else { return nil }
            let suffix = defaultValue.map { " [\($0)]" } ?? ""
            modal.update(.init(title: title, help: inputHelpLines(help),
                lines: [.init(text: "\(prompt)\(suffix): ", itemIndex: 0)],
                focusedIndex: 0, input: inputBuffer, frameTitle: frameTitle))
            switch read() {
            case let .submitted(rawValue):
                guard !modal.isCancelled else { return nil }
                inputBuffer = ""
                let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if value == "?", help != nil { continue }
                if value.isEmpty, let defaultValue { return modal.accepted(defaultValue) }
                if value.isEmpty, allowEmpty { return modal.accepted("") }
                if !value.isEmpty { return modal.accepted(value) }
            case let .resized(value): inputBuffer = value
            case .cancel, .endOfInput: return nil
            }
        }
    }
}
