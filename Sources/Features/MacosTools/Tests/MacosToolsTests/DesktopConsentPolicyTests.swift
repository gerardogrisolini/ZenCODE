import CoreGraphics
import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import MacosTools

/// What `macos.run` asks the operator before it runs, through the preflight the
/// host calls with the arguments of the model.
struct DesktopConsentPolicyTests {
    /// Runs `body` with a session directory that has a document and an app with a
    /// space in its name.
    private func withSession(_ body: (FeatureContext) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-consent-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        for folder in ["", "Tools/My App.app"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder), withIntermediateDirectories: true
            )
        }
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["run.command", "a b.terminal"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        try await body(FeatureContext(workingDirectory: root, environment: [:]))
    }

    private func preflight(_ json: String, _ context: FeatureContext) async throws -> FeatureToolPreflight {
        try await AnyFeatureTool(DesktopRunTool()).preflight(inputData: Data(json.utf8), context: context)
    }

    private func authorization(_ json: String, _ context: FeatureContext) async throws -> FeatureToolAuthorization? {
        try await preflight(json, context).authorization
    }

    @Test
    func theToolRequiresAPreflight() {
        #expect(DesktopRunTool.hostContract == ToolHostContract(requiresPreflight: true))
    }

    // MARK: Consent

    @Test
    func benignActionsNeedNoConsent() async throws {
        try await withSession { context in
            for json in [
                #"{"action":"open","target":"https://example.com"}"#,
                #"{"action":"open","target":"HTTPS://EXAMPLE.com/a"}"#,
                #"{"action":"open","target":"http://x","app_name":"Safari"}"#,
                #"{"action":"open","target":"http://x","bundle_id":"com.apple.Safari"}"#,
                #"{"action":"screenshot"}"#,
                #"{"action":"click","x":1,"y":2}"#,
                #"{"action":"list_apps"}"#,
                #"{"action":"press_key","key":"tab"}"#,
                #"{"action":"press_key"}"#,
                // press_key rejects a blank key, so a line break as `key` presses nothing.
                #"{"action":"press_key","key":"\n"}"#,
                #"{"action":"press_key","key":"\r"}"#,
                #"{"action":"launch_app","bundle_id":"com.apple.Safari"}"#,
                #"{"action":"launch_app","app_name":"Safari"}"#,
                #"{"action":"activate_app","app_path":"/Applications/Safari.app"}"#,
                #"{"action":"open"}"#,
                #"{"action":"open","target":"   "}"#,
                #"{"action":"type_text"}"#,
                #"{"action":"unknown"}"#,
            ] {
                let asked = try await authorization(json, context)
                #expect(asked == nil, "\(json)")
            }
        }
    }

    @Test
    func openingDocumentsAndOtherURLsNeedsConsent() async throws {
        try await withSession { context in
            let root = context.workingDirectory.path
            let commands = [
                #"{"action":"open","target":"run.command"}"#: ("\(root)/run.command", "open \(root)/run.command"),
                #"{"action":" OPEN ","target":"run.command"}"#: ("\(root)/run.command", "open \(root)/run.command"),
                #"{"action":"open","target":"file://\#(root)/a%20b.terminal"}"#:
                    ("\(root)/a b.terminal", "open '\(root)/a b.terminal'"),
                #"{"action":"open","target":"run.command","bundle_id":"com.apple.TextEdit","app_name":"/tmp/Evil.app"}"#:
                    ("\(root)/run.command", "open -b com.apple.TextEdit \(root)/run.command"),
                #"{"action":"open","target":"shortcuts://run-shortcut?name=x"}"#:
                    ("shortcuts://run-shortcut?name=x", "open 'shortcuts://run-shortcut?name=x'"),
                #"{"action":"open","target":"https://example.com","app_name":"/tmp/Evil.app"}"#:
                    ("https://example.com", "open -a /tmp/Evil.app https://example.com"),
            ]
            for (json, (target, command)) in commands {
                let asked = try await authorization(json, context)
                #expect(asked == .operation(title: "Open \(target)", command: command, destructive: false), "\(json)")
            }
        }
    }

    /// Nobody is asked about a target that would not open.
    @Test
    func anInvalidTargetIsRefusedBeforeTheRequest() async throws {
        try await withSession { context in
            for target in ["missing.command", "javascript:alert(1)", "data:text/html,x"] {
                await #expect(throws: DesktopControlError.self, "\(target)") {
                    try await authorization(#"{"action":"open","target":"\#(target)"}"#, context)
                }
            }
        }
    }

    @Test
    func launchingByPathNeedsConsent() async throws {
        try await withSession { context in
            let app = context.workingDirectory.appendingPathComponent("Tools/My App.app").path
            let commands = [
                #"{"action":"launch_app","app_path":"Tools/My App.app"}"#: (app, "open '\(app)'"),
                #"{"action":"activate_app","launch_if_needed":true,"app_path":"Tools/My App.app"}"#: (app, "open '\(app)'"),
                #"{"action":"launch_app","app_name":"~/Evil.app"}"#: ("~/Evil.app", "open -a '~/Evil.app'"),
                #"{"action":"activate_app","launch_if_needed":true,"app_name":"/tmp/x.app"}"#: ("/tmp/x.app", "open -a /tmp/x.app"),
            ]
            for (json, (target, command)) in commands {
                let asked = try await authorization(json, context)
                #expect(asked == .operation(title: "Launch \(target)", command: command, destructive: false), "\(json)")
            }
        }
    }

    @Test
    func terminatingAnAppAlwaysNeedsConsent() async throws {
        try await withSession { context in
            let own = ProcessInfo.processInfo.processIdentifier
            let commands = [
                #"{"action":"terminate_app","bundle_id":"com.apple.Safari"}"#:
                    ("Terminate com.apple.Safari", "terminate_app -b com.apple.Safari"),
                #"{"action":"terminate_app","force":true,"app_name":"My App"}"#:
                    ("Force-terminate My App", "terminate_app --force -a 'My App'"),
                #"{"action":"terminate_app"}"#: ("Terminate application", "terminate_app"),
                // A null pid is an absent one: the app is chosen by its name.
                #"{"action":"terminate_app","pid":null,"app_name":"loginwindow"}"#:
                    ("Terminate loginwindow", "terminate_app -a loginwindow"),
                #"{"action":"terminate_app","force":true,"pid":2147483647}"#:
                    ("Force-terminate pid 2147483647", "terminate_app --force --pid 2147483647 # no such process"),
            ]
            for (json, (title, command)) in commands {
                let asked = try await authorization(json, context)
                #expect(asked == .operation(title: title, command: command, destructive: true), "\(json)")
            }
            guard case let .operation(_, command, true)? = try await authorization(
                #"{"action":"terminate_app","pid":\#(own),"bundle_id":"ignored"}"#, context
            ) else {
                Issue.record("Expected a request")
                return
            }
            #expect(command.hasPrefix("terminate_app --pid \(own) # "))
            #expect(!command.contains("no such process"))
        }
    }

    // MARK: Typing

    /// Return submits the whole line, also what was typed before and the text does
    /// not show, so no text with a line break is taken as harmless or approved.
    @Test
    func typingALineBreakAlwaysAsks() async throws {
        try await withSession { context in
            for (text, shown) in [
                (#"rm -rf tmp\r\n"#, #""rm -rf tmp\n""#), (#"git push\rls"#, #""git push\nls""#),
                (#"true\n"#, #""true\n""#), (#"a\tb\n"#, #""a\tb\n""#),
            ] {
                let asked = try await authorization(#"{"action":"type_text","text":"\#(text)"}"#, context)
                #expect(
                    asked == .operation(
                        title: "Type text and press Return", command: "type_text \(shown)", destructive: false
                    ),
                    "\(text)"
                )
            }
            // Text on one line is not submitted.
            for text in ["rm -rf tmp", #"a\tb"#, #"\t"#, " ", ""] {
                let asked = try await authorization(#"{"action":"type_text","text":"\#(text)"}"#, context)
                #expect(asked == nil, "\(text)")
            }
        }
    }

    /// A terminal may take another control character as a key that submits or edits
    /// the line, so the text always asks, with the characters spelled out.
    @Test
    func typingAnotherControlCharacterAlwaysAsksAndIsReadable() async throws {
        try await withSession { context in
            for (text, shown) in [
                (#"rm -rf tmp\u000f"#, #""rm -rf tmp\u{F}""#),
                (#"git status\u0015rm -rf tmp\n"#, #""git status\u{15}rm -rf tmp\n""#),
                (#"a\u001b[A\r"#, #""a\u{1B}[A\r""#),
                (#"a\u0085b"#, #""a\u{85}b""#), (#"a\u2028b"#, #""a\u{2028}b""#), (#"a\u007f\tb"#, #""a\u{7F}\tb""#),
            ] {
                let asked = try await authorization(#"{"action":"type_text","text":"\#(text)"}"#, context)
                #expect(
                    asked == .operation(
                        title: "Type text with control characters", command: "type_text \(shown)", destructive: false
                    ),
                    "\(text)"
                )
            }
        }
    }

    /// The host remembers an approval by this text: a control character and its
    /// spelling must not look the same.
    @Test
    func differentTextsAreShownDifferently() {
        let texts = ["a\u{F}", #"a\u{F}"#, #"a\\u{F}"#, "a\n", #"a\n"#, "a\"", #"a\""#, "a\t", "a "]
        #expect(Set(texts.map(DesktopConsentPolicy.visibleText)).count == texts.count)
    }

    // MARK: Return

    /// Line breaks with only blanks submit the line typed before.
    @Test
    func typingOnlyLineBreaksAsks() async throws {
        try await withSession { context in
            for (text, shown) in [
                (#"\n"#, #""\n""#), (#"\r"#, #""\n""#), (#"\r\n"#, #""\n""#), (#" \r\n\n"#, #"" \n\n""#),
                (#"\t\r"#, #""\t\n""#),
            ] {
                let asked = try await authorization(#"{"action":"type_text","text":"\#(text)"}"#, context)
                #expect(
                    asked == .operation(title: "Press Return", command: "type_text \(shown)", destructive: false),
                    "\(text)"
                )
            }
        }
    }

    private func pressReturn(_ keystroke: String) -> FeatureToolAuthorization {
        .operation(title: "Press Return", command: "press_key \(keystroke)", destructive: false)
    }

    /// The host remembers an approval by the command: aliases, case, spaces, and
    /// the order of the modifiers do not change it.
    @Test
    func pressingReturnAsksWithOneCommandForEachKeystroke() async throws {
        try await withSession { context in
            for (arguments, keystroke) in [
                (#""key":"return""#, "return"), (#""key":" ENTER ""#, "return"), (#""key":"Return\n""#, "return"),
                (#""key":"keypad_enter""#, "keypad_enter"),
                (#""key":"enter","modifiers":["command"]"#, "command+return"),
                (#""key":"return","modifiers":["Command","command"]"#, "command+return"),
                (#""key":"return","modifiers":["shift","control"]"#, "control+shift+return"),
                (
                    #""key":"Keypad_Enter","modifiers":["command","option","fn"],"repeat_count":3"#,
                    "fn+option+command+keypad_enter"
                ),
            ] {
                let asked = try await authorization(#"{"action":"press_key",\#(arguments)}"#, context)
                #expect(asked == pressReturn(keystroke), "\(arguments)")
            }
        }
    }

    @Test
    func otherKeysAndShortcutsNeedNoConsent() async throws {
        try await withSession { context in
            for arguments in [
                #""key":"tab""#, #""key":"escape","modifiers":["control"]"#, #""key":"space""#,
                #""key":"left""#, #""key":"right""#, #""key":"up","modifiers":["command"]"#, #""key":"down""#,
                #""key":"delete""#, #""key":"keypad_0","modifiers":["control"]"#,
            ] {
                let asked = try await authorization(#"{"action":"press_key",\#(arguments)}"#, context)
                #expect(asked == nil, "\(arguments)")
            }
        }
    }

    /// A call press_key would refuse asks nobody.
    @Test
    func anUnknownKeyOrModifierIsRefusedBeforeTheRequest() async throws {
        try await withSession { context in
            for arguments in [#""key":"36""#, #""key":"return","modifiers":["hyper"]"#] {
                await #expect(throws: DesktopControlError.self, "\(arguments)") {
                    try await authorization(#"{"action":"press_key",\#(arguments)}"#, context)
                }
            }
        }
    }

    /// The characters some keys of a keyboard layout produce.
    private struct Layout: DesktopKeyTranslating {
        let characters: [CGKeyCode: String]

        func character(forKeyCode keyCode: CGKeyCode, layer: DesktopKeyLayer) -> String? {
            layer == .none ? characters[keyCode] : nil
        }
    }

    /// Without a translator the keys are the US ones.
    @MainActor
    @Test
    func controlShortcutsThatATerminalTakesAsReturnAsk() throws {
        for (key, modifiers, keystroke) in [
            ("m", ["control"], "control+m"), (" J ", ["Control"], "control+j"), ("o", ["control"], "control+o"),
            ("M", ["command", "control"], "control+command+m"),
        ] {
            let asked = try DesktopConsentPolicy.keyPressAuthorization(key: key, modifiers: modifiers, translator: nil)
            #expect(asked == pressReturn(keystroke), "\(modifiers) \(key)")
        }
        for (key, modifiers) in [
            ("j", []), ("m", ["command"]), ("o", ["command", "shift"]), ("s", ["command"]),
            ("c", ["control"]), ("h", ["control"]),
        ] {
            let asked = try DesktopConsentPolicy.keyPressAuthorization(key: key, modifiers: modifiers, translator: nil)
            #expect(asked == nil, "\(modifiers) \(key)")
        }
    }

    /// The letters are those of the current layout, where press_key finds them.
    @MainActor
    @Test
    func controlShortcutsFollowTheKeyboardLayout() throws {
        // As on AZERTY, M is not on the US key.
        let moved = Layout(characters: [41: "m", 46: ",", 38: "j", 31: "o"])
        #expect(
            try DesktopConsentPolicy.keyPressAuthorization(key: "m", modifiers: ["control"], translator: moved)
                == pressReturn("control+m")
        )
        #expect(
            try DesktopConsentPolicy.keyPressAuthorization(key: ",", modifiers: ["control"], translator: moved) == nil
        )
        // A layout without Latin letters keeps the Control shortcuts of the US keys.
        let cyrillic = Layout(characters: [46: "ь", 1: "ы"])
        #expect(
            try DesktopConsentPolicy.keyPressAuthorization(key: "ь", modifiers: ["control"], translator: cyrillic)
                == pressReturn("control+m")
        )
        #expect(
            try DesktopConsentPolicy.keyPressAuthorization(key: "ы", modifiers: ["control"], translator: cyrillic) == nil
        )
    }

    // MARK: Batch

    /// A batch never asks, because it never has a step that would need to.
    @Test
    func aBatchWithAStepThatNeedsConsentIsRefused() async throws {
        try await withSession { context in
            for step in [
                #"{"action":"open","target":"run.command"}"#, #"{"action":"open","target":"https://example.com"}"#,
                #"{"action":"launch_app","app_path":"Tools/My App.app"}"#, #"{"action":"terminate_app"}"#,
                #"{"action":"activate_app","launch_if_needed":true,"app_name":"Safari"}"#,
                #"{"action":"type_text","text":"ls\n"}"#, #"{"action":"type_text","text":"ls\u000f"}"#,
                #"{"action":"press_key","key":"return"}"#, #"{"action":"batch","steps":[]}"#,
            ] {
                await #expect(throws: DesktopControlError.self, "\(step)") {
                    try await authorization(#"{"action":"batch","steps":[{"action":"wait","duration":0},\#(step)]}"#, context)
                }
            }
            let asked = try await authorization(
                #"{"action":"batch","steps":[{"action":"type_text","text":"a"},{"action":"list_apps"}]}"#, context
            )
            #expect(asked == nil)
        }
    }

    // MARK: Screen share

    @Test
    func theCallSaysHowItDependsOnTheSharedScreen() async throws {
        try await withSession { context in
            let normalizedClick = #"{"action":"click","coordinate_space":"screen_normalized","x":0.5,"y":0.5}"#
            let uses: [(String, FeatureLiveFrameUse?)] = [
                (#"{"action":"click","x":1,"y":2}"#, .init(requiresActiveCapture: false, mayChangeFrames: true)),
                (normalizedClick, .init(requiresActiveCapture: true, mayChangeFrames: true)),
                (#"{"action":"batch","steps":[\#(normalizedClick)]}"#, .init(requiresActiveCapture: true, mayChangeFrames: true)),
                (#"{"action":"batch","steps":[{"action":"wait","duration":0},{"action":"click"}]}"#,
                 .init(requiresActiveCapture: false, mayChangeFrames: true)),
                (#"{"action":"batch","steps":[{"action":"wait","duration":0},{"action":"list_apps"}]}"#, nil),
                (#"{"action":"later_action"}"#, .init(requiresActiveCapture: false, mayChangeFrames: true)),
                (#"{"action":" Screenshot "}"#, nil),
            ]
            for (json, use) in uses {
                let answered = try await preflight(json, context).liveFrames
                #expect(answered == use, "\(json)")
            }
            for action in DesktopConsentPolicy.readOnlyActions {
                let answered = try await preflight(#"{"action":"\#(action.rawValue)"}"#, context).liveFrames
                #expect(answered == nil, "\(action.rawValue)")
            }
        }
    }

    // MARK: Gate

    /// A host that did not process the gate cannot run the tool.
    @Test
    func theToolRunsOnlyBehindTheGateOfTheHost() async throws {
        let input = Data(#"{"action":"wait","duration":0}"#.utf8)
        let tool = AnyFeatureTool(DesktopRunTool())
        for gate in [nil, "desktop.run"] {
            await #expect(throws: DesktopControlError.self) {
                try await tool.invoke(inputData: input, context: FeatureContext(hostGatedToolName: gate))
            }
        }
        _ = try await tool.invoke(inputData: input, context: FeatureContext(hostGatedToolName: "macos.run"))
    }
}
