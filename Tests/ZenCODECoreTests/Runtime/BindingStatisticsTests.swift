//
//  BindingStatisticsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  The binding advice of `/stats bindings` and the verdicts it reads.
//

import Foundation
import Testing
@testable import ZenCODERuntime

struct BindingStatisticsTests {
    @Test
    func bindingAdviceFollowsTheVerdictsAroundTheCapability() {
        func advice(_ judged: [BindingVerdict], capability: Int = 6) -> String {
            BindingStatistics.advice(capability: capability, verdicts: judged)
        }

        #expect(advice(Self.verdicts(3, complexity: 4) + Self.verdicts(2, complexity: 4, accepted: false)) == "lower to 5")
        #expect(advice(Self.verdicts(5, complexity: 6)) == "raise to 7")
        #expect(advice(Self.verdicts(5, complexity: 4)) == "keep")
        #expect(advice(Self.verdicts(4, complexity: 6)) == "not enough data (4/5)")
        // Raised to 7, rejected there and back to 6: those rejections block the next raise.
        #expect(advice(Self.verdicts(12, complexity: 6) + Self.verdicts(2, complexity: 7, accepted: false)) == "keep")
        // The ends of the range have no further step.
        #expect(advice(Self.verdicts(5, complexity: 1, accepted: false), capability: 1) == "keep")
        #expect(advice(Self.verdicts(5, complexity: 10), capability: 10) == "keep")
    }

    @Test
    func aBindingTakesTheVerdictsOfTheModelItRefersToNow() {
        let models = ["haiku", "sonnet"].map { name in
            AgentSettingsModelManifest(
                id: "claude:\(name)", kind: .remoteAPI, modelID: name,
                provider: AgentRemoteProvider(id: "claude", modelID: name)
            )
        }
        // The binding kept the ID of its previous model and names the new one by an alias.
        let profile = AgentProfile(
            id: "developer", name: "Developer", role: .developer,
            modelBindings: [AgentModelBinding(id: "claude:haiku", modelID: "Sonnet", capability: 3)]
        )

        let markdown = BindingStatistics.markdown(
            profiles: [profile],
            models: models,
            verdicts: Self.verdicts(5, model: "claude:haiku", accepted: false)
                + Self.verdicts(2, model: "claude:sonnet"),
            isRecordingEnabled: true
        )

        #expect(markdown.contains("| Developer | Sonnet | 3 | 2 | 0 |"))
    }

    @Test
    func onlyTheLatestVerdictsCount() {
        let profile = AgentProfile(
            id: "developer", name: "Developer", role: .developer,
            modelBindings: [AgentModelBinding(id: "low", modelID: "model-a", capability: 3)]
        )

        let markdown = BindingStatistics.markdown(
            profiles: [profile],
            models: [],
            verdicts: Self.verdicts(5, accepted: false) + Self.verdicts(20),
            isRecordingEnabled: true
        )

        #expect(markdown.contains("| Developer | model-a | 3 | 20 | 0 | raise to 4 |"))
    }

    @Test
    func loadingVerdictsIgnoresTheLinesItCannotTrust() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BindingStatisticsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func line(
            _ model: String,
            complexity: Int = 3,
            day: String = "2026-12-20",
            version: String = #","v":1"#
        ) -> String {
            #"{"accepted":true,"complexity":\#(complexity),"day":"\#(day)","model":"\#(model)","profile":"Developer"\#(version)}"#
        }

        try [
            line("valid"),
            line("unversioned", version: ""),
            line("newer", version: #","v":2"#),
            line("too low", complexity: 0),
            line("too high", complexity: 11),
            line("no such day", day: "2026-13-01")
        ].joined(separator: "\n").write(
            to: directory.appendingPathComponent(UsageStatisticsStore.fileName(month: "2026-12")),
            atomically: true,
            encoding: .utf8
        )

        #expect(try UsageStatisticsStore(directory: directory).loadVerdicts().map(\.model) == ["valid"])
    }

    @Test
    func statsBindingsCountsAVerdictStillInMemory() async throws {
        try await ChatFixture.run { fixture in
            try AgentProfileStore.save([AgentProfile(
                id: "developer", name: "Developer", role: .developer,
                modelBindings: [AgentModelBinding(id: "low", modelID: "haiku", capability: 3)]
            )])
            // The binding names the model by its provider's ID: only settings.json links the two.
            try AgentSettingsManifestStore.save(AgentSettingsManifest(models: [
                AgentSettingsModelManifest(
                    id: "claude:haiku", kind: .remoteAPI, modelID: "haiku",
                    provider: AgentRemoteProvider(id: "claude", modelID: "haiku")
                )
            ]))
            let recorder = UsageStatisticsRecorder(
                directory: { fixture.support.appendingPathComponent("usage", isDirectory: true) },
                isEnabled: true
            )
            let controller = try fixture.makeController()

            await UsageStatisticsRecorder.$current.withValue(recorder) {
                recorder.recordVerdict(accepted: true, complexity: 3, model: "claude:haiku", profile: "Developer")
                let outcome = await controller.runStatsCommand(line: "/stats bindings")

                guard case let .bindingStatistics(markdown)? = outcome.notices.first else {
                    Issue.record("Expected the binding statistics, got \(outcome.notices).")
                    return
                }
                #expect(markdown.contains("| Developer | haiku | 3 | 1 | 0 |"))
            }
        }
    }

    private static func verdicts(
        _ count: Int,
        complexity: Int = 3,
        model: String = "model-a",
        accepted: Bool = true
    ) -> [BindingVerdict] {
        Array(repeating: BindingVerdict(
            accepted: accepted, complexity: complexity, day: "2026-12-20",
            model: model, profile: "Developer"
        ), count: count)
    }
}
