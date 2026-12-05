//
//  ZenChoiceMenuStateTests.swift
//  ZenApp
//
//  The pure logic of the single, multiple and focused choice menus.
//

import Foundation
import Testing
import ZenCODECore

@testable import ZenAppControls

@Suite("ZenChoiceMenuState")
struct ZenChoiceMenuStateTests {
    private let items: [ChatChoiceItem] = [
        ChatChoiceItem(id: "qwen", title: "Qwen3-Coder", detail: "local 4bit", group: "MLX"),
        ChatChoiceItem(id: "devstral", title: "Devstral", detail: "local 8bit", group: "MLX", isCurrent: true),
        ChatChoiceItem(id: "gpt", title: "gpt-5", detail: "subscription", group: "OpenAI"),
        ChatChoiceItem(id: "mini", title: "gpt-5-mini", group: "OpenAI"),
        ChatChoiceItem(id: "loose", title: "Ungrouped")
    ]

    // MARK: - Kinds

    @Test("a menu exists for the three menu kinds only")
    func menuKinds() throws {
        let single = try #require(ZenChoiceMenuState(kind: .chooseOne(title: "Model", items: items, selectedID: "gpt")))
        #expect(single.mode == .single)
        #expect(single.title == "Model")
        #expect(single.highlightedID == "gpt")

        let multiple = try #require(ZenChoiceMenuState(kind: .chooseMany(title: "Tools", items: items, selectedIDs: ["qwen"])))
        #expect(multiple.mode == .multiple)
        #expect(multiple.selectedIDs == ["qwen"])

        let focused = try #require(ZenChoiceMenuState(kind: .chooseManyWithFocus(
            title: "Agents",
            items: items,
            selectedIDs: ["mini"],
            focusedID: "gpt",
            toggleLabel: "agents",
            confirmLabel: "use agent"
        )))
        #expect(focused.mode == .focused(toggleLabel: "agents", confirmLabel: "use agent"))
        #expect(focused.highlightedID == "gpt")
        #expect(focused.selectedIDs == ["mini"])

        #expect(ZenChoiceMenuState(kind: .readLine(prompt: "Name")) == nil)
        #expect(ZenChoiceMenuState(kind: .pickAttachment(startingAt: URL(filePath: "/tmp"))) == nil)
        #expect(ZenChoiceMenuState(kind: .pickAttachments(startingAt: URL(filePath: "/tmp"))) == nil)
        #expect(ZenChoiceMenuState(kind: .workspaceAccess(
            ChatWorkspaceAccessRequest(workspaceURL: URL(filePath: "/tmp"), toolTitles: [])
        )) == nil)
    }

    // MARK: - Initial highlight


    // MARK: - Navigation and toggling



    // MARK: - Answers


    @Test("a multiple menu answers the ticked items")
    func multipleAnswer() {
        var state = ZenChoiceMenuState(title: "", items: items, mode: .multiple, selectedIDs: ["qwen", "outside"])
        state.toggle("mini")
        #expect(state.confirmAnswer == .choices(["qwen", "outside", "mini"]))
        #expect(state.activationAnswer(for: "qwen") == nil)
        // An empty menu still confirms its (empty) selection.
        #expect(ZenChoiceMenuState(title: "", items: [], mode: .multiple).confirmAnswer == .choices([]))
    }


    // MARK: - Filtering and sections




}
