//
//  PersistedContractCompatibilityTests+Additions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
import Testing

extension PersistedContractCompatibilityTests {
    @Test
    func responseLanguageRoundTripsAndDecodesAbsence() throws {
        let withLanguage = AgentSettingsManifest(
            models: [],
            responseLanguage: "it"
        )
        let encoded = try JSONEncoder().encode(withLanguage)
        let reloaded = try JSONDecoder().decode(
            AgentSettingsManifest.self,
            from: encoded
        )

        #expect(reloaded.responseLanguage == "it")

        // A manifest without the field decodes to nil.
        let absent = try decode(
            AgentSettingsManifest.self,
            from: #"""
            {
              "version": 10,
              "models": []
            }
            """#
        )
        #expect(absent.responseLanguage == nil)
    }

    @Test
    func savedSessionSnapshotRoundTripsPersistedTranscriptAndPlan() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("persisted-contract-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let workingDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let date = Date(timeIntervalSinceReferenceDate: 123_456)
        let session = TerminalSavedSession(
            name: "Compatibility snapshot",
            sessionID: "session-compatibility",
            cacheKey: "cache-compatibility",
            workingDirectoryPath: workingDirectory.path,
            createdAt: date,
            savedAt: date,
            modelID: "example/model",
            agentID: "reviewer",
            agentName: "Reviewer",
            selectedTools: ["files", "git"],
            selectedSkillNames: ["review-skill"],
            thinkingSelection: "high",
            contextWindow: TerminalSavedSessionContextWindow(
                usedTokens: 120,
                maxTokens: 1_024,
                modelID: "example/model",
                isApproximate: false
            ),
            systemPrompt: "Review the implementation.",
            history: [
                AgentRuntimeMessage(role: .user, content: "Inspect the change."),
                AgentRuntimeMessage(role: .assistant, content: "I found one issue.")
            ],
            transcriptHistory: [
                AgentRuntimeMessage(role: .user, content: "Inspect the change."),
                AgentRuntimeMessage(role: .assistant, content: "I found one issue.")
            ],
            activePlan: TerminalSessionPlan(
                originalGoal: "Review the implementation",
                consolidatedText: "1. Inspect\n2. Report",
                createdAt: date,
                isApproved: true,
                points: [
                    TerminalSessionPlanPoint(id: "1", text: "Inspect", status: .completed),
                    TerminalSessionPlanPoint(id: "2", text: "Report", status: .inProgress)
                ]
            ),
            checkpointTree: SessionCheckpointTree.fromLinearHistory(
                [
                    AgentRuntimeMessage(role: .user, content: "Inspect the change."),
                    AgentRuntimeMessage(role: .assistant, content: "I found one issue.")
                ],
                sessionID: "persisted-contract"
            )
        )

        let fileURL = try TerminalSessionStore.save(
            session,
            supportDirectoryURL: root.appendingPathComponent("storage", isDirectory: true)
        )
        let restored = try TerminalSessionStore.load(from: fileURL)

        #expect(restored == session)
        #expect(restored.displayHistory == session.transcriptHistory)
        #expect(restored.activePlan?.points.map(\.status) == [.completed, .inProgress])
        #expect(restored.contextWindow?.runtimeStatus?.maxTokens == 1_024)
    }

    @Test
    func featureManifestDescriptorEnvelopeSupportsEstablishedAliasesAndRoundTrips() throws {
        let manifest = try decode(
            SwiftFeatureManifest.self,
            from: #"""
            {
              "schema_version": 1,
              "id": "example-feature",
              "name": "Example Feature",
              "description": "A representative generated feature.",
              "binary": "example-feature",
              "enabled": true,
              "tools": [{
                "name": "example.echo",
                "title": "Echo",
                "description": "Returns the supplied text.",
                "input_schema": "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}",
                "output_schema": "{\"type\":\"string\"}"
              }],
              "tool_name_prefixes": ["example.", "example."],
              "tool_name_aliases": ["example.run", "example.run"],
              "discovers_tools_at_runtime": true,
              "invocation_timeout_seconds": 30,
              "build": {
                "system": "swiftpm",
                "package_path": ".",
                "product": "example-feature",
                "configuration": "release",
                "executable_path": ".build/release/example-feature",
                "arguments": ["--verbose"]
              },
              "generated": {
                "by": "feature-builder",
                "created_at": "2026-06-13T12:00:00Z",
                "adopted_from": "legacy-feature"
              }
            }
            """#
        )

        #expect(manifest.schemaVersion == 1)
        #expect(manifest.displayName == "Example Feature")
        #expect(manifest.executable == "example-feature")
        #expect(manifest.tools.first?.inputSchema.contains("\"text\"") == true)
        #expect(manifest.tools.first?.presentation == nil)
        #expect(manifest.toolNamePrefixes == ["example."])
        #expect(manifest.toolNameAliases == ["example.run"])
        #expect(manifest.discoversToolsAtRuntime)
        #expect(manifest.invocationTimeoutSeconds == 30)
        #expect(manifest.build?.executablePath == ".build/release/example-feature")
        #expect(manifest.generated?.createdAt == "2026-06-13T12:00:00Z")

        let reloaded = try JSONDecoder().decode(
            SwiftFeatureManifest.self,
            from: JSONEncoder().encode(manifest)
        )
        #expect(reloaded.id == manifest.id)
        #expect(reloaded.tools.first?.name == manifest.tools.first?.name)
        #expect(reloaded.toolNamePrefixes == manifest.toolNamePrefixes)
        #expect(reloaded.build?.arguments == ["--verbose"])
        #expect(reloaded.generated?.adoptedFrom == "legacy-feature")
    }

    @Test
    func featureManifestV2RejectsToolsWithoutPresentation() throws {
        let fixture = Data(
            #"{"schemaVersion":2,"id":"current","executable":"current","enabled":true,"tools":[{"name":"current.tool","description":"D","inputSchema":"{}"}]}"#.utf8
        )

        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(SwiftFeatureManifest.self, from: fixture)
        }
    }

    @Test
    func usageStatisticsAndDiagnosticLevelAreAbsentByDefaultAndNotWritten() throws {
        let legacy = try decode(AgentSettingsManifest.self, from: #"{"version": 15, "models": []}"#)
        let written = try Self.encodedObject(AgentSettingsManifest(models: []))

        #expect(legacy.usageStatisticsEnabled == false && legacy.diagnosticLogLevel == nil)
        #expect(written.keys.contains("usageStatisticsEnabled") == false)
        #expect(written.keys.contains("diagnosticLogLevel") == false)
    }

    @Test(arguments: [(ZenLogLevel.debug, "debug"), (.info, "info"), (.warning, "warning"), (.error, "error")])
    func bothSettingsAreAdditiveRoundTripAndTheLevelIsWrittenAsALowercaseName(level: ZenLogLevel, name: String) throws {
        let manifest = AgentSettingsManifest(models: [], usageStatisticsEnabled: true, diagnosticLogLevel: level)
        let object = try Self.encodedObject(manifest)

        #expect(object["usageStatisticsEnabled"] as? Bool == true)
        #expect(object["diagnosticLogLevel"] as? String == name)
        #expect(object["version"] as? Int == AgentSettingsManifest.currentVersion)
        #expect(try JSONDecoder().decode(AgentSettingsManifest.self, from: JSONEncoder().encode(manifest)) == manifest)
    }

    @Test(arguments: [
        (#""usageStatisticsEnabled": false"#, nil), (#""usageStatisticsEnabled": "true""#, nil),
        (#""usageStatisticsEnabled": null"#, nil), (#""usageStatisticsEnabled": {"enabled": true}"#, nil),
        (#""diagnosticLogLevel": "loud""#, nil), (#""diagnosticLogLevel": 3"#, nil),
        (#""diagnosticLogLevel": ["debug"]"#, nil),
        (#""diagnosticLogLevel": "warn""#, ZenLogLevel.warning), (#""diagnosticLogLevel": "DEBUG""#, .debug)
    ] as [(String, ZenLogLevel?)])
    func aStoredSettingOfTheWrongTypeOrUnknownDecodesAsOffAndAliasesAreAcceptedWithoutInvalidatingTheManifest(
        fragment: String,
        level: ZenLogLevel?
    ) throws {
        let manifest = try decode(
            AgentSettingsManifest.self,
            from: #"{"version": 15, "models": [], "responseLanguage": "it", "# + fragment + "}"
        )

        #expect(manifest.usageStatisticsEnabled == false)
        #expect(manifest.diagnosticLogLevel == level)
        #expect(manifest.responseLanguage == "it")
    }
}
