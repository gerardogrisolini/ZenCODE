import CoreGraphics
import FeatureKit
import Foundation
import Testing

@testable import desktop_tools_feature

@Suite
struct DesktopBatchPolicyTests {
    private func input(_ json: String) throws -> DesktopRunInput {
        try JSONDecoder().decode(DesktopRunInput.self, from: Data(json.utf8))
    }

    private func batch(_ steps: [String], extra: String = "") throws -> DesktopRunInput {
        try input(#"{"action":"batch"\#(extra),"steps":[\#(steps.joined(separator: ","))]}"#)
    }

    private func object(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    /// The reason `plan` gives for refusing `steps`, or nil when it accepts them.
    private func planError(_ steps: [String]) throws -> String? {
        do {
            _ = try DesktopBatchPolicy.plan(try batch(steps))
            return nil
        } catch let error as DesktopControlError {
            return error.errorDescription
        }
    }

    // MARK: Allowlist

    @Test
    func allowlistIsClosedAndExcludesEveryGatedOrImageAction() {
        let excluded: Set<DesktopAction> = [
            .batch, .screenshot, .zoom, .requestPermissions, .open, .launchApp, .terminateApp, .pressKey
        ]
        #expect(DesktopBatchPolicy.allowedActions == Set(DesktopAction.allCases).subtracting(excluded))
        for action in excluded {
            let reason = DesktopBatchPolicy.actionRefusal(action)
            #expect(reason?.hasPrefix("is not allowed in a batch") == true, "\(action)")
        }
        for action in DesktopBatchPolicy.allowedActions {
            #expect(DesktopBatchPolicy.actionRefusal(action) == nil, "\(action)")
        }
        #expect(DesktopBatchPolicy.allowedActionNames == DesktopAction.allCases.filter(DesktopBatchPolicy.allowedActions.contains).map(\.rawValue))
    }



    @Test
    func pressKeyCannotBypassConsentWithReturnOrApplicationShortcuts() throws {
        for key in ["return", "keypad_enter", "q"] {
            let step = DesktopRunInput(action: "press_key", key: key, modifiers: key == "q" ? ["command"] : nil)
            let reason = try #require(DesktopBatchPolicy.refusal(of: step))
            #expect(reason.contains("is not allowed in a batch"))
            #expect(reason.contains("top-level gate"))
        }
        #expect(!DesktopBatchPolicy.allowedActions.contains(.pressKey))
        #expect(!DesktopBatchPolicy.allowedActionNames.contains("press_key"))
    }






    // MARK: Validation before execution





    // MARK: Execution (wait steps only: nothing touches the desktop)



    // MARK: Inheritance





    // MARK: Decoding


    // MARK: Time budget





    // MARK: Summary and notes

    private func ran(_ index: Int, _ action: String = "press_element") -> DesktopBatchStepResult {
        DesktopBatchStepResult(index: index, action: action, ok: true, summary: "Done.")
    }

    private func failed(_ index: Int, _ action: String = "press_element", error: String = "Element reference is stale.") -> DesktopBatchStepResult {
        DesktopBatchStepResult(index: index, action: action, ok: false, error: error)
    }




    // MARK: Size budget

    private func element(_ label: String) -> DesktopElementInfo {
        DesktopElementPolicy.makeInfo(
            role: "AXButton", subrole: "AXSubrole", roleDescription: "button", title: label, description: label + " description",
            identifier: label + "-id", enabled: true, focused: false, valueSettable: false,
            frame: CGRect(x: 10, y: 20, width: 30, height: 40), actions: ["AXPress", "AXShowMenu", "AXScrollToVisible"],
            pid: 42, appName: "Calculator", windowTitle: "Calculator", ref: "p42.w7:0.\(label.count):AXButton:fbbf52e3"
        )
    }

    private func listing(_ index: Int, elements count: Int) -> DesktopBatchStepResult {
        var step = DesktopBatchStepResult(index: index, action: "list_elements", ok: true, summary: "Listed \(count) element(s).")
        step.elements = (0..<count).map { element("Item \($0)") }
        return step
    }

    private func total(_ steps: [DesktopBatchStepResult]) -> Int {
        steps.reduce(0) { $0 + DesktopListPaging.encodedLength($1) }
    }








    // MARK: Schema

    @Test
    func stepsSchemaMatchesTheAllowlist() throws {
        let properties = try #require(try object(DesktopRunTool.inputSchema)["properties"] as? [String: Any])
        let steps = try #require(properties["steps"] as? [String: Any])
        #expect(steps["type"] as? String == "array")
        #expect(steps["minItems"] as? Int == DesktopBatchPolicy.stepCountRange.lowerBound)
        #expect(steps["maxItems"] as? Int == DesktopBatchPolicy.maximumSteps)
        let items = try #require(steps["items"] as? [String: Any])
        #expect(items["type"] as? String == "object")
        #expect(items["required"] as? [String] == ["action"])
        #expect((items["description"] as? String)?.contains("nested schema constrains action") == true)
        #expect((items["description"] as? String)?.contains("top-level types") == true)
        let action = try #require((items["properties"] as? [String: Any])?["action"] as? [String: Any])
        #expect(action["enum"] as? [String] == DesktopBatchPolicy.allowedActionNames)
        let description = try #require(steps["description"] as? String)
        for excluded in ["batch", "press_key", "screenshot", "zoom", "request_permissions", "open", "launch_app", "terminate_app", "launch_if_needed=true", "line break"] {
            #expect(description.contains(excluded), "\(excluded)")
        }
        let stopOnError = try #require(properties["stop_on_error"] as? [String: Any])
        #expect(stopOnError["type"] as? String == "boolean")
        let rootActions = try #require((properties["action"] as? [String: Any])?["enum"] as? [String])
        #expect(rootActions.contains("batch"))
        #expect(rootActions.contains("read_text"))
        #expect(try planError([#"{"action":"read_text","role":"AXStaticText","limit":20}"#]) == nil)
    }

}
