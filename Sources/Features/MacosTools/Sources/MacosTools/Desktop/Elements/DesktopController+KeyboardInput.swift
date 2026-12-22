import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ToolCore

extension DesktopController {
    // MARK: type_text and press_key

    static func typeTextAction(_ input: DesktopRunInput, action: String) async throws -> DesktopRunOutput {
        let text = try boundedText(input.text, action: action)
        let interval = try boundedDouble(input.interval ?? 0.01, name: "interval", range: 0...1)
        try DesktopSafetyPolicy.validateTypingBudget(characterCount: text.count, interval: interval)
        try requireEventPosting()

        if hasElementSelectors(input) {
            let target = try resolveElementTarget(input, action: action)
            // This refusal must precede every AX mutation and CGEvent: focusing
            // the element may fall back to a real click.
            try enforceHostPolicy(targetPID: target.pid, input: input, kind: .typeIntoElement)
            let method = try await focusResolvedElement(target)
            let focused = describeFocusedElement(of: target.pid)
            try typeText(text, interval: interval, focusCheck: keyboardFocusCheck(
                expectedPID: target.pid, appName: target.scope.appLabel, input: .typing(total: text.count)
            ))
            return DesktopRunOutput(
                action: action,
                summary: "Typed \(text.count) character(s) into \(DesktopElementPolicy.describe(target.info)) of \(target.scope.appLabel) (focused via \(method)).",
                count: text.count,
                note: target.relocationNote,
                element: describeElement(target.element, scope: target.scope, path: target.path) ?? target.info,
                focused_element: focused?.info ?? target.info,
                focus_method: method
            )
        }

        let receiver = try await keyboardReceiver(input, purpose: "typing", kind: .typeText)
        let focused = receiver.flatMap { describeFocusedElement(of: $0.pid) }
        try typeText(text, interval: interval, focusCheck: receiver.flatMap { receiver in
            keyboardFocusCheck(expectedPID: receiver.pid, appName: receiver.name, input: .typing(total: text.count))
        })
        return DesktopRunOutput(
            action: action,
            summary: "Typed \(text.count) character(s) into \(keyboardTargetPhrase(receiver: receiver, focused: focused)).",
            count: text.count,
            focused_element: focused?.info
        )
    }

    static func pressKeyAction(_ input: DesktopRunInput, action: String) async throws -> DesktopRunOutput {
        try requireEventPosting()
        guard !hasElementSelectors(input) else {
            throw DesktopControlError.invalidArgument(
                "element_ref/query/identifier", "press_key does not target elements; call focus_element first, then press_key."
            )
        }
        let key = try requiredNonempty(input.key, name: "key", action: action)
        let repeatCount = try boundedInteger(input.repeat_count ?? 1, name: "repeat_count", range: 1...100)
        let interval = try boundedDouble(input.interval ?? 0.05, name: "interval", range: 0...1)
        let flags = try modifierFlags(input.modifiers ?? [])
        // Resolve the key before activating anything, so a bad key sends no input.
        _ = try DesktopKeyResolver.resolve(key, translator: CarbonKeyTranslator())
        let receiver = try await keyboardReceiver(input, purpose: "pressing keys", kind: .pressKey)
        let focused = receiver.flatMap { describeFocusedElement(of: $0.pid) }
        try pressKey(key, modifiers: flags, repeatCount: repeatCount, interval: interval, focusCheck: receiver.flatMap { receiver in
            keyboardFocusCheck(expectedPID: receiver.pid, appName: receiver.name, input: .keyPresses(total: repeatCount))
        })
        return DesktopRunOutput(
            action: action,
            summary: "Pressed key '\(key)' \(repeatCount) time(s) in \(keyboardTargetPhrase(receiver: receiver, focused: focused)).",
            count: repeatCount,
            focused_element: focused?.info
        )
    }

    struct KeyboardReceiver {
        let pid: pid_t
        let name: String
    }

    /// The app that will receive keyboard input, checked against the host
    /// policy before anything is activated or sent. Explicit app or window
    /// selectors activate that app (and raise the window) first, and
    /// activation failure throws before any input. Otherwise it is the app
    /// with the keyboard focus: the focused application from Accessibility
    /// (NSWorkspace can be stale in this one-shot worker), and only without
    /// Accessibility the frontmost app.
    static func keyboardReceiver(
        _ input: DesktopRunInput, purpose: String, kind: DesktopHostInputPolicy.Kind
    ) async throws -> KeyboardReceiver? {
        func receiver(_ pid: pid_t) -> KeyboardReceiver {
            KeyboardReceiver(pid: pid, name: applicationName(of: pid))
        }

        if hasAppSelectors(input) || hasWindowSelectors(input) {
            var window: AXWindowSelection?
            let app: NSRunningApplication
            if hasWindowSelectors(input) {
                let selection = try selectedAXWindow(input)
                guard let owner = NSRunningApplication(processIdentifier: selection.pid) else { throw DesktopControlError.appNotFound }
                window = selection
                app = owner
            } else {
                guard let owner = matchingRunningApp(input, defaultToFrontmost: false) else { throw DesktopControlError.appNotFound }
                app = owner
            }
            let name = app.localizedName ?? app.bundleIdentifier ?? "the selected application"
            try enforceHostPolicy(targetPID: app.processIdentifier, input: input, kind: kind)
            guard try await activateApplication(app) != nil else {
                throw DesktopControlError.operationFailed(
                    "Could not activate \(name) before \(purpose); no input was sent."
                        + (AXIsProcessTrusted() ? "" : " Granting Accessibility permission lets macos.run use a fallback.")
                )
            }
            if let window {
                let raise = AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
                guard raise == .success else {
                    throw DesktopControlError.operationFailed(
                        "Could not raise the selected window of \(name) before \(purpose) (AXError \(raise.rawValue)); no input was sent."
                    )
                }
                _ = AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(window.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
            return receiver(app.processIdentifier)
        }

        let pid: pid_t?
        if AXIsProcessTrusted() {
            // With Accessibility the focused app comes from Accessibility only:
            // NSWorkspace can be stale in this one-shot worker, so an error
            // here sends nothing (the host protection could not be applied).
            prepareAXMessaging()
            guard let focusedPID = systemFocusedApplicationPID() else {
                throw DesktopControlError.operationFailed(
                    "Could not read which application has the keyboard focus (Accessibility did not answer), so no input was sent. Retry, or select the target with pid, bundle_id, app_name, or window_id, or move the focus with focus_element."
                )
            }
            pid = focusedPID
        } else {
            // Without Accessibility there is nothing else to ask: the same
            // frontmost app as everywhere else, from NSWorkspace.
            pid = currentFrontmostApplication()?.processIdentifier
        }
        try enforceHostPolicy(targetPID: pid, input: input, kind: kind)
        return pid.map(receiver)
    }

    static func keyboardTargetPhrase(receiver: KeyboardReceiver?, focused: ResolvedElement?) -> String {
        let control = focused.map { DesktopElementPolicy.describe($0.info) } ?? "the focused control"
        guard let receiver else { return control }
        return "\(control) of \(receiver.name)"
    }

    /// The re-check run right before keyboard input and while it is sent (before
    /// the first character, every 20 characters, before every line break or tab,
    /// and before every key press): it stops the input when the focused
    /// application is no longer `expectedPID`, including when Accessibility
    /// cannot tell. Nil without Accessibility, which keeps the unchecked behavior.
    static func keyboardFocusCheck(
        expectedPID: pid_t, appName: String, input: DesktopKeyboardFocusPolicy.Input
    ) -> KeyboardFocusCheck? {
        guard AXIsProcessTrusted() else { return nil }
        prepareAXMessaging()
        return { sent in
            let focusedPID = keyboardFocusPID()
            guard focusedPID != expectedPID else { return }
            let focus = DesktopKeyboardFocusPolicy.focusPhrase(
                appName: focusedPID.map(applicationName(of:)),
                element: focusedPID.flatMap(focusedUIElement(of:)).flatMap(briefDescription(of:))
            )
            throw DesktopControlError.operationFailed(DesktopKeyboardFocusPolicy.focusLostMessage(
                input: input, sent: sent, expectedApp: appName, focus: focus
            ))
        }
    }
}
