import Foundation
@testable import BrowserToolsFeature
import FeatureKit
import Testing

extension BrowserToolsFeatureTests {

    @Test
    func controlledInteractionGuardsSensitiveInputsAndKeys() throws {
        let password = BrowserDOMElementInfo(tagName: "input", attributes: ["type": "password"])
        let upload = BrowserDOMElementInfo(tagName: "input", attributes: ["type": "file"])
        let textArea = BrowserDOMElementInfo(tagName: "textarea", attributes: [:])
        let contentEditable = BrowserDOMElementInfo(tagName: "div", attributes: ["contenteditable": ""])

        #expect(password.isPasswordLike)
        #expect(!password.isFileInput)
        #expect(upload.isFileInput)
        #expect(!textArea.isPasswordLike)
        #expect(!contentEditable.isPasswordLike)
        #expect(try BrowserActionKind.resolve("CLICK") == .click)
        #expect(try BrowserDialogAction.resolve("dismiss") == .dismiss)
        #expect(try BrowserKeyStroke.resolve("Arrow_Down").key == "ArrowDown")
        #expect(throws: BrowserInteractionError.unsupportedKey("a")) {
            try BrowserKeyStroke.resolve("a")
        }
    }



    @Test
    func browserInspectAndExtendedActionContractsUseClosedEnums() throws {
        #expect(try BrowserActionKind.resolve("hover") == .hover)
        #expect(try BrowserActionKind.resolve("DOUBLE_CLICK") == .doubleClick)
        #expect(try BrowserActionKind.resolve("scroll_into_view") == .scrollIntoView)
        #expect(try BrowserActionKind.resolve("select_option") == .selectOption)
        #expect(try BrowserActionKind.resolve("check") == .check)
        #expect(try BrowserActionKind.resolve("uncheck") == .uncheck)
        #expect(throws: BrowserToolsFeatureError.self) {
            try BrowserActionKind.resolve("evaluate")
        }

        let actionSchema = try schemaObject(BrowserActTool.inputSchema)
        let actionProperties = try #require(actionSchema["properties"] as? [String: Any])
        let action = try #require(actionProperties["action"] as? [String: Any])
        let actionValues = try #require(action["enum"] as? [String])
        let expectedActionValues: Set<String> = [
            "click", "fill", "press", "hover", "double_click", "scroll", "scroll_into_view", "select_option", "check", "uncheck",
        ]
        #expect(Set(actionValues) == expectedActionValues)
        let direction = try #require(actionProperties["direction"] as? [String: Any])
        #expect(Set(try #require(direction["enum"] as? [String])) == ["up", "down", "left", "right"])
        #expect(actionProperties["amount"] != nil)

        let inspectSchema = try schemaObject(BrowserInspectTool.inputSchema)
        let required = try #require(inspectSchema["required"] as? [String])
        let expectedRequired: Set<String> = ["pageId", "snapshotId", "ref"]
        #expect(Set(required) == expectedRequired)
        let inspectProperties = try #require(inspectSchema["properties"] as? [String: Any])
        #expect(inspectProperties["selector"] == nil)
        #expect(inspectProperties["javascript"] == nil)
        #expect(inspectProperties["cdp"] == nil)
    }



}
