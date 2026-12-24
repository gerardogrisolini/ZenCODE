//  Created by Gerardo Grisolini on 24/12/26.
//
import Darwin
import FeatureKit
import Foundation
import ToolCore

/// Pure rules of the preflight of `macos.run`: which actions need the
/// operator's consent, what they ask, and how a call depends on the frames of a
/// screen share.
///
/// The actions that need it run code or end processes: opening anything but a
/// plain web address, launching an app from a path, terminating an app, and
/// typing text that submits a line. The other actions, `press_key` included,
/// run without it. What is shown is resolved like the call resolves it, so the
/// operator approves what runs.
enum DesktopConsentPolicy {
    /// Throws for a call that would fail anyway: nobody is asked about it.
    static func preflight(_ input: DesktopRunInput, context: FeatureContext) throws -> FeatureToolPreflight {
        FeatureToolPreflight(
            authorization: try authorization(for: input, context: context),
            liveFrames: liveFrames(for: input)
        )
    }

    // MARK: Consent

    static func authorization(for input: DesktopRunInput, context: FeatureContext) throws -> FeatureToolAuthorization? {
        switch DesktopAction(rawValue: DesktopAction.normalizedName(input.action)) {
        case .open:
            return try openAuthorization(input, context: context)
        case .launchApp:
            return launchAuthorization(input, context: context)
        case .activateApp where input.launch_if_needed == true:
            return launchAuthorization(input, context: context)
        case .terminateApp:
            return terminationAuthorization(input)
        case .typeText:
            return typingAuthorization(input.text)
        case .batch:
            // No step of a batch needs consent: one that would is refused here,
            // as it is when the batch runs.
            _ = try DesktopBatchPolicy.plan(input)
            return nil
        default:
            return nil
        }
    }

    private static func openAuthorization(
        _ input: DesktopRunInput, context: FeatureContext
    ) throws -> FeatureToolAuthorization? {
        guard let target = input.target, target.nilIfBlank != nil else { return nil }
        let selector = DesktopController.appSelectorArguments(input)
        let opened: String
        switch try DesktopOpenTarget.resolve(
            target, context: context, fileExists: { FileManager.default.fileExists(atPath: $0) }
        ) {
        case let .url(url):
            let isWebAddress = ["http", "https"].contains(URL(string: url)?.scheme?.lowercased())
            if isWebAddress, pathLikeAppName(in: selector) == nil { return nil }
            opened = url
        case let .file(path):
            opened = path
        }
        return .operation(
            title: "Open \(opened)",
            command: commandLine(["open"] + selector + [opened]),
            destructive: false
        )
    }

    /// An app chosen by its bundle ID or its name is one macOS already knows;
    /// one chosen by a path can be any code.
    private static func launchAuthorization(
        _ input: DesktopRunInput, context: FeatureContext
    ) -> FeatureToolAuthorization? {
        if let appPath = input.app_path?.nilIfBlank {
            let path = context.resolvePath(appPath).path
            return .operation(title: "Launch \(path)", command: commandLine(["open", path]), destructive: false)
        }
        let selector = DesktopController.appSelectorArguments(input)
        guard let name = pathLikeAppName(in: selector) else { return nil }
        return .operation(title: "Launch \(name)", command: commandLine(["open"] + selector), destructive: false)
    }

    private static func terminationAuthorization(_ input: DesktopRunInput) -> FeatureToolAuthorization {
        let isForced = input.force == true
        var words = ["terminate_app"] + (isForced ? ["--force"] : [])
        var target = "application"
        var comment = ""
        if let pid = input.pid {
            words += ["--pid", String(pid)]
            target = "pid \(pid)"
            comment = " # \(processName(pid) ?? "no such process")"
        } else {
            let selector = DesktopController.appSelectorArguments(input)
            words += selector
            target = selector.last ?? target
        }
        return .operation(
            title: isForced ? "Force-terminate \(target)" : "Terminate \(target)",
            command: commandLine(words) + comment,
            destructive: true
        )
    }

    /// Typing a line break presses Return, which submits the line to a focused
    /// shell, so such text is a shell command and follows the host's policy for
    /// them. Text with another control character always asks: a terminal may take
    /// it as a key that submits or edits the line, so what would run cannot be
    /// read from the text. Tabs, and text on one line, only edit the input; blank
    /// lines run nothing.
    private static func typingAuthorization(_ text: String?) -> FeatureToolAuthorization? {
        guard let text else { return nil }
        let controls = text.unicodeScalars.filter(DesktopBatchPolicy.isRefusedInTypedText)
        guard controls.allSatisfy({ $0 == "\n" || $0 == "\r" }) else {
            return .operation(
                title: "Type text with control characters",
                command: "type_text \(visibleText(text))",
                destructive: false
            )
        }
        guard !controls.isEmpty, text.nilIfBlank != nil else { return nil }
        return .shellCommand(command: text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n"))
    }

    /// `text` in double quotes with every control character spelled out, as a
    /// Swift string literal, so that it can be read and no two texts look the
    /// same.
    static func visibleText(_ text: String) -> String {
        var visible = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": visible += "\\\\"
            case "\"": visible += "\\\""
            case "\n": visible += "\\n"
            case "\r": visible += "\\r"
            case "\t": visible += "\\t"
            case _ where DesktopBatchPolicy.isRefusedInTypedText(scalar):
                visible += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default: visible.unicodeScalars.append(scalar)
            }
        }
        return visible + "\""
    }

    private static func pathLikeAppName(in selector: [String]) -> String? {
        guard selector.first == "-a", let name = selector.last, name.contains("/") || name.hasPrefix("~") else {
            return nil
        }
        return name
    }

    private static func commandLine(_ words: [String]) -> String {
        words.map(FeatureShellQuoting.quoted).joined(separator: " ")
    }

    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // MARK: Screen share

    /// The actions that only read, wait, or use the clipboard: they never change
    /// what the screen shows.
    static let readOnlyActions: Set<DesktopAction> = [
        .permissions, .systemInfo, .listApps, .listWindows, .listElements, .readText,
        .screenshot, .zoom, .readClipboard, .writeClipboard, .wait, .waitFor
    ]

    /// How the call depends on the frames of a screen share; `nil` when it does
    /// not.
    static func liveFrames(for input: DesktopRunInput) -> FeatureLiveFrameUse? {
        let use = FeatureLiveFrameUse(
            requiresActiveCapture: usesFrameCoordinates(input),
            mayChangeFrames: mayChangeScreen(input)
        )
        return use.requiresActiveCapture || use.mayChangeFrames ? use : nil
    }

    /// Normalized coordinates are fractions of the shared frame. A batch
    /// specifies the coordinate space on each step, not on the batch.
    private static func usesFrameCoordinates(_ input: DesktopRunInput) -> Bool {
        input.coordinate_space == .screenNormalized
            || input.steps?.contains { $0.coordinate_space == .screenNormalized } == true
    }

    /// A batch may change the screen when one of its steps may. An unknown
    /// action, or a batch without steps, counts as one that may.
    private static func mayChangeScreen(_ input: DesktopRunInput) -> Bool {
        guard let action = DesktopAction(rawValue: DesktopAction.normalizedName(input.action)) else { return true }
        guard action == .batch else { return !readOnlyActions.contains(action) }
        return input.steps?.contains(where: mayChangeScreen) ?? true
    }
}
