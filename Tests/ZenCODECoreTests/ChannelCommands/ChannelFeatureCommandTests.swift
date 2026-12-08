//
//  ChannelFeatureCommandTests.swift
//  ZenCODE
//
//  `/feature` for a channel without a terminal (ChannelFeatureCommand): the
//  questions asked through the controller's interaction host, the reports,
//  and the Builder's prompts, over a feature root named by a UUID.
//

import Foundation
import Synchronization
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Records what a channel command shows, in order.
private final class ChannelOutputRecorder: Sendable {
    private let outputs = Mutex<[ChannelCommandOutput]>([])

    var all: [ChannelCommandOutput] {
        outputs.withLock { $0 }
    }

    var sink: ChannelCommandOutputSink {
        { output in
            self.outputs.withLock { $0.append(output) }
        }
    }
}

@Suite("Channel /feature")
struct ChannelFeatureCommandTests {
    /// A host that asks texts, choices, and menus, as the app's does.
    private static let interactive: ChatChannelCapabilities = [.textInput, .singleChoice, .multipleChoice]

    private static var usage: ChannelCommandOutput {
        .message(ChannelCommandOutput.trimmingTrailingNewlines(TerminalChat.renderFeatureCommandUsage()))
    }

    @Test("The terminal and the channels declare the same /feature")
    func theTerminalDeclaresTheSharedDescriptor() {
        #expect(TerminalChat.commandRegistry.descriptor(forLine: "/feature list") == ChannelFeatureCommand.descriptor)
        #expect(ChannelFeatureCommand.descriptor.scope == .channel)
        #expect(ChannelFeatureCommand.descriptor.availability == .builderAgent)
        #expect(!ChannelFeatureCommand.descriptor.availableDuringGeneration)
    }

    @Test("Without a feature runtime /feature answers that features are unavailable")
    func withoutAFeatureRuntimeTheCommandIsUnavailable() async throws {
        try await withChatHarness(hostCapabilities: Self.interactive) { harness in
            let recorder = ChannelOutputRecorder()

            let followUp = await ChannelFeatureCommand.run(
                "/feature status",
                controller: harness.controller,
                output: recorder.sink
            )

            #expect(followUp == .none)
            #expect(recorder.all == [.failure(ChannelFeatureCommand.unavailableMessage)])
            #expect(await harness.host.interactions.isEmpty)
        }
    }

    @Test("/feature <goal> runs the creation prompt: no question, no scaffold, no failure")
    func aGoalRunsTheCreationPromptWithoutAskingOrScaffolding() async throws {
        try await withFeatureHarness { harness, featuresURL, _ in
            let recorder = ChannelOutputRecorder()

            let followUp = await ChannelFeatureCommand.run(
                "/feature Add two numbers",
                controller: harness.controller,
                output: recorder.sink
            )

            #expect(followUp == .runPrompt(TerminalChat.featureCreationPrompt(goal: "Add two numbers")))
            #expect(await harness.host.interactions.isEmpty)
            #expect(!recorder.all.contains { if case .failure = $0 { true } else { false } })
            let created = (try? FileManager.default.contentsOfDirectory(atPath: featuresURL.path)) ?? []
            #expect(created.isEmpty)

            // The goal is the text after `/feature`, trimmed, not rebuilt from
            // its tokens.
            let spaced = await ChannelFeatureCommand.run(
                "/feature   Add  two\tnumbers, then  multiply them  ",
                controller: harness.controller,
                output: recorder.sink
            )
            #expect(spaced == .runPrompt(
                TerminalChat.featureCreationPrompt(goal: "Add  two\tnumbers, then  multiply them")
            ))
            #expect(await harness.host.interactions.isEmpty)
        }
    }

    @Test("The creation prompt ends with the goal and names the tools of the workflow")
    func theCreationPromptEndsWithTheGoalAndNamesTheFeatureTools() {
        let prompt = TerminalChat.featureCreationPrompt(goal: "Add two numbers")

        #expect(prompt.hasSuffix("Goal / requirements:\nAdd two numbers"))
        for tool in ["feature.list", "feature.scaffold", "feature.validate", "feature.build", "feature.enable"] {
            #expect(prompt.contains(tool), "the creation prompt does not name \(tool)")
        }
    }

    @Test("/feature list ticks the enabled features and disables what the operator unticked")
    func theMenuDisablesAnUntickedFeature() async throws {
        try await withFeatureHarness { harness, featuresURL, runtime in
            _ = try await SwiftFeatureSessionExposureTests.loadedScaffold(
                "menu-fixture",
                toolName: "menu_fixture.run",
                in: runtime,
                featuresURL: featuresURL
            )
            let key = TerminalToolSelectionCatalog.featurePackageKey(id: "menu-fixture")
            harness.controller.selection.toolKeys.insert(key)
            let enabledIDs = Set(
                await runtime.featureStatuses(includeTools: false, includeDisabled: true)
                    .filter(\.enabled)
                    .map(\.id)
            )
            #expect(enabledIDs.contains("menu-fixture"))
            await harness.host.answerChooseMany(enabledIDs.subtracting(["menu-fixture"]))
            let recorder = ChannelOutputRecorder()

            let followUp = await ChannelFeatureCommand.run(
                "/feature list",
                controller: harness.controller,
                output: recorder.sink
            )

            #expect(followUp == .none)
            let interactions = await harness.host.interactions
            guard case let .chooseMany(title, items, selectedIDs) = interactions.first else {
                Issue.record("expected the features menu, got \(interactions)")
                return
            }
            #expect(title == "Features")
            #expect(selectedIDs == enabledIDs)
            let fixture = try #require(
                await runtime.featureStatuses(includeTools: true, includeDisabled: true)
                    .first { $0.id == "menu-fixture" }
            )
            // The row the terminal's checkbox menu shows.
            #expect(items.first { $0.id == "menu-fixture" } == ChatChoiceItem(
                id: "menu-fixture",
                title: "\(TerminalChat.featureDisplayName(fixture)) [menu-fixture]",
                detail: TerminalChat.featureMenuDetail(fixture)
            ))
            let status = await runtime.featureStatuses(includeTools: false, includeDisabled: true)
                .first { $0.id == "menu-fixture" }
            #expect(status?.enabled == false)
            #expect(!harness.controller.selection.toolKeys.contains(key))
            #expect(!recorder.all.contains { if case .failure = $0 { true } else { false } })
        }
    }

    @Test("/feature edit runs the modification prompt with requirements, and leaves it in the draft without")
    func editHandsTheBuilderTheModificationPrompt() async throws {
        try await withFeatureHarness { harness, _, runtime in
            _ = try await runtime.executeManagementTool(
                toolCall: SwiftFeatureSessionExposureTests.managementCall(
                    "feature.scaffold",
                    ["id": "edit-fixture", "toolName": "edit_fixture.run"]
                )
            )
            let recorder = ChannelOutputRecorder()

            let withRequirements = await ChannelFeatureCommand.run(
                "/feature edit edit-fixture Add a --verbose flag",
                controller: harness.controller,
                output: recorder.sink
            )
            let withoutRequirements = await ChannelFeatureCommand.run(
                "/feature edit edit-fixture",
                controller: harness.controller,
                output: recorder.sink
            )

            guard case let .runPrompt(prompt) = withRequirements else {
                Issue.record("expected the modification prompt to run, got \(withRequirements)")
                return
            }
            #expect(prompt.contains("Modify the Swift feature `edit-fixture`."))
            #expect(prompt.hasSuffix("Goal / requirements:\nAdd a --verbose flag"))
            guard case let .prefillPrompt(draft) = withoutRequirements else {
                Issue.record("expected the modification prompt in the draft, got \(withoutRequirements)")
                return
            }
            #expect(draft.contains("Modify the Swift feature `edit-fixture`."))
            #expect(draft.hasSuffix("Goal / requirements:"))
            #expect(await harness.host.interactions.isEmpty)
        }
    }

    @Test("/feature delete asks first: No keeps the feature, Yes deletes it")
    func deleteAsksForAConfirmation() async throws {
        try await withFeatureHarness { harness, featuresURL, runtime in
            _ = try await runtime.executeManagementTool(
                toolCall: SwiftFeatureSessionExposureTests.managementCall(
                    "feature.scaffold",
                    ["id": "delete-fixture", "toolName": "delete_fixture.run"]
                )
            )
            let directory = featuresURL.appendingPathComponent("delete-fixture", isDirectory: true)
            await harness.host.answerChooseOne("no")
            await harness.host.answerChooseOne("yes")
            let recorder = ChannelOutputRecorder()

            _ = await ChannelFeatureCommand.run(
                "/feature delete delete-fixture",
                controller: harness.controller,
                output: recorder.sink
            )
            #expect(recorder.all == [.message("Feature deletion cancelled.")])
            #expect(FileManager.default.fileExists(atPath: directory.path))

            _ = await ChannelFeatureCommand.run(
                "/feature delete delete-fixture",
                controller: harness.controller,
                output: recorder.sink
            )
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            let questions = await harness.host.interactions.compactMap { interaction -> String? in
                guard case let .chooseOne(title, _, selectedID) = interaction else { return nil }
                return "\(title) [\(selectedID ?? "-")]"
            }
            #expect(questions == [
                "Delete generated feature 'delete-fixture' permanently? [no]",
                "Delete generated feature 'delete-fixture' permanently? [no]",
            ])
        }
    }

    @Test("A host that cannot ask runs /feature as the terminal does without a terminal")
    func aHostThatCannotAskListsTheFeatures() async throws {
        try await withFeatureHarness(hostCapabilities: []) { harness, _, _ in
            let recorder = ChannelOutputRecorder()

            let bare = await ChannelFeatureCommand.run("/feature", controller: harness.controller, output: recorder.sink)
            #expect(bare == .none)
            #expect(recorder.all.last == Self.usage)

            let list = await ChannelFeatureCommand.run("/feature list", controller: harness.controller, output: recorder.sink)
            #expect(list == .none)
            #expect(recorder.all.last == .failure("ZenCODE: /feature list requires an interactive channel."))
            #expect(await harness.host.interactions.isEmpty)
        }
    }

    @Test("Bare /feature lists the features and the usage on an interactive host too, asking nothing")
    func bareFeatureListsTheFeaturesOnAnInteractiveHost() async throws {
        try await withFeatureHarness { harness, featuresURL, runtime in
            _ = try await SwiftFeatureSessionExposureTests.loadedScaffold(
                "bare-fixture",
                toolName: "bare_fixture.run",
                in: runtime,
                featuresURL: featuresURL
            )
            let recorder = ChannelOutputRecorder()

            let bare = await ChannelFeatureCommand.run("/feature", controller: harness.controller, output: recorder.sink)

            #expect(bare == .none)
            #expect(recorder.all.count == 2)
            #expect(recorder.all.last == Self.usage)
            guard case let .message(list)? = recorder.all.first else {
                Issue.record("expected the list of the features first, got \(recorder.all)")
                return
            }
            #expect(list.contains("bare-fixture"))
            #expect(!recorder.all.contains { if case .failure = $0 { true } else { false } })
            #expect(await harness.host.interactions.isEmpty)
        }
    }

    @Test("A missing id and arguments to list answer the terminal's failures and the usage")
    func aMissingIDAndListArgumentsAnswerTheUsage() async throws {
        try await withFeatureHarness { harness, _, _ in
            let recorder = ChannelOutputRecorder()

            _ = await ChannelFeatureCommand.run("/feature enable", controller: harness.controller, output: recorder.sink)
            _ = await ChannelFeatureCommand.run("/feature list now", controller: harness.controller, output: recorder.sink)

            #expect(recorder.all == [
                .failure("ZenCODE: /feature enable requires a feature id, name, or list number."),
                Self.usage,
                .failure("ZenCODE: /feature list does not accept arguments."),
                Self.usage,
            ])
        }
    }

    // MARK: - Helpers

    /// Runs `body` with a controller whose feature runtime discovers and
    /// scaffolds features under a feature root named by a UUID, inside a
    /// support directory named by a UUID: no test reads or writes the real
    /// features or settings.
    private func withFeatureHarness(
        hostCapabilities: ChatChannelCapabilities = Self.interactive,
        _ body: @escaping @Sendable @ChatSessionActor (ChatManagementHarness, URL, SwiftFeatureRuntime) async throws -> Void
    ) async throws {
        let rootURL = try SwiftFeatureSessionExposureTests.temporaryDirectory("channel-feature")
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let featuresURL = rootURL.appendingPathComponent("features", isDirectory: true)
        try FileManager.default.createDirectory(at: featuresURL, withIntermediateDirectories: true)
        try await AppStorageDirectory.withSupportDirectoryURL(rootURL.appendingPathComponent("support")) {
            let runtime = SwiftFeatureRuntime(featureSearchRoots: [featuresURL])
            try await withChatHarness(hostCapabilities: hostCapabilities, featureRuntime: runtime) { harness in
                try await body(harness, featuresURL, runtime)
            }
        }
    }
}
