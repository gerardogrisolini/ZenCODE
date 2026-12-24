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
                #"{"action":"press_key","key":"return"}"#,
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

    /// A line break presses Return: the text is a shell command, which follows
    /// the host's policy for them.
    @Test
    func typingALineBreakIsAShellCommand() async throws {
        try await withSession { context in
            for (text, command) in [
                (#"rm -rf tmp\r\n"#, "rm -rf tmp\n"), (#"git push --force\rls"#, "git push --force\nls"),
                (#"a\tb\n"#, "a\tb\n"),
            ] {
                let asked = try await authorization(#"{"action":"type_text","text":"\#(text)"}"#, context)
                #expect(asked == .shellCommand(command: command), "\(text)")
            }
            // Text on one line is not submitted, and blank lines run nothing.
            for text in ["rm -rf tmp", #"a\tb"#, #"\t"#, #"\n"#, #" \r\n\n"#, ""] {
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
