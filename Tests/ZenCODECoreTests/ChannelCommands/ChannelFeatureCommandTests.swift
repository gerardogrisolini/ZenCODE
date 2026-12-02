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

    @Test("The wizard asks through the host, scaffolds a disabled draft, and runs the Builder's prompt")
    func theWizardScaffoldsADraftAndRunsTheImplementationPrompt() async throws {
        try await withFeatureHarness { harness, featuresURL, _ in
            for answer in ["Add two numbers", "sum-tools", "", "", ""] {
                await harness.host.answerReadLine(answer)
            }
            await harness.host.answerChooseOne("basic")
            await harness.host.answerChooseOne("no")
            let recorder = ChannelOutputRecorder()

            let followUp = await ChannelFeatureCommand.run(
                "/feature",
                controller: harness.controller,
                output: recorder.sink
            )

            let interactions = await harness.host.interactions
            #expect(interactions.count == 7)
            #expect(interactions.first == .readLine(prompt: "Goal / requirements (optional): "))
            guard interactions.count == 7 else { return }
            guard case let .chooseOne(templateTitle, templates, templateSelection) = interactions[1] else {
                Issue.record("expected the template menu, got \(interactions[1])")
                return
            }
            #expect(templateTitle == "Feature template")
            #expect(templates.map(\.id) == ["basic", "mcp-bridge"])
            #expect(templateSelection == "basic")
            #expect(Array(interactions[2...5]) == [
                .readLine(prompt: "Feature id: "),
                .readLine(prompt: "Display name [Sum Tools]: "),
                .readLine(prompt: "Description [Add two numbers]: "),
                .readLine(prompt: "Tool name [sum_tools.run]: "),
            ])
            #expect(interactions[6] == .chooseOne(
                title: "Enable feature after implementation and a successful build?",
                items: [ChatChoiceItem(id: "yes", title: "Yes"), ChatChoiceItem(id: "no", title: "No")],
                selectedID: "yes"
            ))

            guard case let .runPrompt(prompt) = followUp else {
                Issue.record("expected the implementation prompt to run, got \(followUp)")
                return
            }
            #expect(prompt.contains("Implement the Swift feature \"Sum Tools\" (`sum-tools`)."))
            #expect(prompt.contains("- Tool: sum_tools.run"))
            #expect(prompt.contains("Leave `sum-tools` disabled after the successful build."))
            #expect(prompt.hasSuffix("Goal / requirements:\nAdd two numbers"))
            #expect(FileManager.default.fileExists(
                atPath: featuresURL
                    .appendingPathComponent("sum-tools", isDirectory: true)
                    .appendingPathComponent(SwiftFeatureRegistry.manifestFilename)
                    .path
            ))
            #expect(recorder.all.last == .message(ChannelCommandOutput.trimmingTrailingNewlines(
                TerminalChat.renderFeatureDraftCompletion(id: "sum-tools", enableAfterBuild: false)
            )))
            #expect(!recorder.all.contains { if case .failure = $0 { true } else { false } })
        }
    }

    @Test("A question the operator cancels cancels the wizard, and nothing is scaffolded")
    func aCancelledQuestionCancelsTheWizard() async throws {
        try await withFeatureHarness { harness, featuresURL, _ in
            await harness.host.answerReadLine("")
            await harness.host.answerChooseOne("basic")
            await harness.host.answerReadLine(nil)
            let recorder = ChannelOutputRecorder()

            let followUp = await ChannelFeatureCommand.run(
                "/feature",
                controller: harness.controller,
                output: recorder.sink
            )

            #expect(followUp == .none)
            #expect(recorder.all == [.message("Feature creation cancelled.")])
            #expect(await harness.host.interactions.last == .readLine(prompt: "Feature id: "))
            let created = (try? FileManager.default.contentsOfDirectory(atPath: featuresURL.path)) ?? []
            #expect(created.isEmpty)
        }
    }

    @Test("A required answer left empty is asked again with the terminal's failure")
    func aRequiredAnswerIsAskedAgain() async throws {
        try await withFeatureHarness { harness, _, _ in
            await harness.host.answerReadLine("")
            await harness.host.answerChooseOne("basic")
            await harness.host.answerReadLine("  ")
            await harness.host.answerReadLine(nil)
            let recorder = ChannelOutputRecorder()

            _ = await ChannelFeatureCommand.run("/feature", controller: harness.controller, output: recorder.sink)

            #expect(recorder.all == [
                .failure("ZenCODE: Feature id is required."),
                .message("Feature creation cancelled."),
            ])
            let interactions = await harness.host.interactions
            #expect(interactions.suffix(2) == [.readLine(prompt: "Feature id: "), .readLine(prompt: "Feature id: ")])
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

    @Test("An unknown action and a missing id answer the terminal's failures and the usage")
    func unknownActionsAnswerTheUsage() async throws {
        try await withFeatureHarness { harness, _, _ in
            let recorder = ChannelOutputRecorder()

            _ = await ChannelFeatureCommand.run("/feature frobnicate", controller: harness.controller, output: recorder.sink)
            _ = await ChannelFeatureCommand.run("/feature enable", controller: harness.controller, output: recorder.sink)
            _ = await ChannelFeatureCommand.run("/feature list now", controller: harness.controller, output: recorder.sink)

            #expect(recorder.all == [
                .failure("ZenCODE: unknown /feature command 'frobnicate'."),
                Self.usage,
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
