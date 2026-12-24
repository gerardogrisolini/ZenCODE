import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import MacosTools

/// What the feature tells the host about the shared screen: that `macos.screen`
/// shares it, the words it adds to the host's, and which calls of `macos.run`
/// depend on it or may change it.
struct DesktopLiveFramesTests {
    // MARK: macos.screen

    /// The host puts these words into its own texts for the model and names no
    /// tool by itself: a changed word here changes what the model reads.
    @Test
    func theScreenToolIsASourceOfLiveFrames() {
        #expect(DesktopScreenTool.hostContract == ToolHostContract(liveFrames: ToolLiveFrameSource(
            guidance: "For requested desktop control, prefer Accessibility elements. Otherwise, when macos.run "
                + "supports coordinate_space=screen_normalized, use fractions of the whole frame (0 to 1 from top "
                + "left) for pointer actions, never JPEG pixels as desktop points. Check the result with wait_for "
                + "or a newer frame instead of repeated screenshots.",
            staleFrameHint: "Verify the real state with macos.run (wait_for, list_windows, list_elements) "
                + "before repeating or forcing it.",
            unsupportedModelHint: "use macos.run with action=screenshot to see the screen instead."
        )))
        #expect(AnyFeatureTool(DesktopScreenTool()).descriptor.hostContract == DesktopScreenTool.hostContract)
    }

    /// The host cuts longer texts and puts each one on a single line.
    @Test
    func theWordsOfTheScreenToolFitTheLimitOfTheHost() throws {
        let texts = try #require(DesktopScreenTool.hostContract?.liveFrames)
        for text in [texts.guidance, texts.staleFrameHint, texts.unsupportedModelHint] {
            let text = try #require(text)
            #expect(text.count <= 1_000)
            #expect(text == text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
    }

    // MARK: Which actions may change the screen

    private func mayChangeScreen(_ json: String) throws -> Bool {
        let input = try JSONDecoder().decode(DesktopRunInput.self, from: Data(json.utf8))
        return DesktopConsentPolicy.liveFrames(for: input)?.mayChangeFrames == true
    }

    @Test(arguments: [
        "permissions", "system_info", "list_apps", "list_windows", "list_elements", "read_text",
        "screenshot", "zoom", "read_clipboard", "write_clipboard", "wait", "wait_for"
    ])
    func readOnlyActionsDoNotChangeTheScreen(_ action: String) throws {
        #expect(try !mayChangeScreen(#"{"action":"\#(action)"}"#))
        // Read trimmed and in lowercase.
        #expect(try !mayChangeScreen(#"{"action":"  \#(action.uppercased())\n"}"#))
    }

    @Test(arguments: [
        "click", "close_window", "type_text", "press_key", "open", "drag", "scroll", "move_mouse",
        "set_fullscreen", "request_permissions", "frobnicate", ""
    ])
    func theOtherActionsMayChangeTheScreen(_ action: String) throws {
        #expect(try mayChangeScreen(#"{"action":"\#(action)"}"#))
    }

    /// The preflight cannot read such a call, and the host then does not run it:
    /// there is no action that could change the screen unnoticed.
    @Test
    func aCallWithoutAReadableActionIsRefusedBeforeItRuns() async {
        for json in [
            "{}", #"{"action":42}"#, #"{"action":"batch","steps":[{}]}"#,
            #"{"action":"batch","steps":[{"action":"list_windows"},"close_window"]}"#
        ] {
            await #expect(throws: (any Error).self, "\(json)") {
                try await AnyFeatureTool(DesktopRunTool())
                    .preflight(inputData: Data(json.utf8), context: FeatureContext())
            }
        }
    }

    @Test
    func aBatchMayChangeTheScreenWhenOneOfItsStepsMay() throws {
        let readOnly = #"{"action":"list_windows"},{"action":" Wait_For "},{"action":"screenshot"}"#
        #expect(try !mayChangeScreen(#"{"action":"batch","steps":[\#(readOnly)]}"#))
        #expect(try !mayChangeScreen(#"{"action":" BATCH ","steps":[\#(readOnly)]}"#))
        #expect(try !mayChangeScreen(#"{"action":"batch","steps":[]}"#))

        // A mixed batch, an unknown step, and a batch without steps all may.
        #expect(try mayChangeScreen(#"{"action":"batch","steps":[\#(readOnly),{"action":"close_window"}]}"#))
        #expect(try mayChangeScreen(#"{"action":"batch","steps":[\#(readOnly),{"action":"frobnicate"}]}"#))
        #expect(try mayChangeScreen(#"{"action":"batch"}"#))
    }
}
