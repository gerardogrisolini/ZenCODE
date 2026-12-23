//
//  InvalidSettingsManifestTests.swift
//  ZenCODE
//
//  A settings.json that cannot be loaded: what the setup says before rewriting
//  it, and what it keeps of the file.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

struct InvalidSettingsManifestTests {
    enum UnloadableContent: CaseIterable {
        case truncatedJSON
        case unsupportedVersion

        /// How the reason of the load error starts.
        var reasonStart: String {
            switch self {
            case .truncatedJSON:
                return "Invalid ZenCODE settings file "
            case .unsupportedVersion:
                return "Unsupported ZenCODE settings file "
            }
        }

        func data() -> Data {
            switch self {
            case .truncatedJSON:
                return Data(#"{"version": 15, "providers": ["#.utf8)
            case .unsupportedVersion:
                // Written by hand: the encoder always writes the current version.
                let version = AgentSettingsManifest.currentVersion + 1
                return Data(#"{"version": \#(version), "models": []}"#.utf8)
            }
        }
    }

    // MARK: - Setup

    @Test(arguments: UnloadableContent.allCases)
    func decliningTheRewriteKeepsTheFileAndMakesNoCopy(content: UnloadableContent) throws {
        try Self.withUnloadableSettings(content) { settingsURL, original in
            var output = ""
            var questions: [String] = []
            var defaults: [Bool] = []
            var outputBeforeTheQuestion = ""

            #expect(throws: AgentSettingsManifestStoreError.self) {
                _ = try ZenCODESetupRunner.loadExistingSettingsIfPresent(
                    at: settingsURL,
                    write: { output += $0 },
                    confirm: { question, defaultValue in
                        questions.append(question)
                        defaults.append(defaultValue)
                        outputBeforeTheQuestion = output
                        return false
                    }
                )
            }

            #expect(questions == ["settings.json is invalid. Rewrite it?"])
            #expect(defaults == [false])
            #expect(outputBeforeTheQuestion.hasPrefix(content.reasonStart))
            #expect(outputBeforeTheQuestion.contains(settingsURL.path))
            #expect(outputBeforeTheQuestion.hasSuffix(
                "\nRewriting settings.json replaces everything in it: providers, models, keys, and sign-ins. "
                    + "The current file is kept as \(AgentSettingsManifestStore.invalidManifestCopyFilename).\n\n"
            ))
            let settingsData = try Data(contentsOf: settingsURL)
            #expect(settingsData == original)
            #expect(!FileManager.default.fileExists(
                atPath: AgentSettingsManifestStore.invalidManifestCopyURL().path
            ))
        }
    }

    @Test func acceptingTheRewriteCopiesTheFileAside() throws {
        try Self.withUnloadableSettings(.truncatedJSON) { settingsURL, original in
            let copyURL = AgentSettingsManifestStore.invalidManifestCopyURL()
            // An earlier copy is replaced.
            try Data("an earlier copy".utf8).write(to: copyURL)
            var output = ""

            let manifest = try ZenCODESetupRunner.loadExistingSettingsIfPresent(
                at: settingsURL,
                write: { output += $0 },
                confirm: { _, _ in true }
            )

            #expect(manifest == nil)
            #expect(output.hasSuffix(
                "\nKept the previous file, which may hold keys and tokens: \(copyURL.path)\n"
            ))
            let copiedData = try Data(contentsOf: copyURL)
            #expect(copiedData == original)
            // Only saving the setup replaces settings.json.
            let settingsData = try Data(contentsOf: settingsURL)
            #expect(settingsData == original)
            #if canImport(Darwin) || canImport(Glibc)
            let attributes = try FileManager.default.attributesOfItem(atPath: copyURL.path)
            let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
            #expect(permissions.intValue & 0o777 == 0o600)
            #endif
        }
    }

    @Test func resettingTheConfigurationAlsoRemovesTheCopy() throws {
        try Self.withSupportDirectory {
            #expect(ZenCODESetupRunner.remoteConfigurationURLs()
                .contains(AgentSettingsManifestStore.invalidManifestCopyURL()))
        }
    }

    // MARK: - Fixtures

    /// Runs `body` with a UUID-named support directory, removed afterwards.
    private static func withSupportDirectory(_ body: () throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("InvalidSettingsManifestTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try AppStorageDirectory.withSupportDirectoryURL(directory) {
            try body()
        }
    }

    /// ``withSupportDirectory(_:)`` with `content` as settings.json. `body`
    /// receives the URL of the file and the bytes written there.
    private static func withUnloadableSettings(
        _ content: UnloadableContent,
        _ body: (URL, Data) throws -> Void
    ) throws {
        try withSupportDirectory {
            let url = AgentSettingsManifestStore.settingsURL()
            let data = content.data()
            try data.write(to: url)
            try body(url, data)
        }
    }
}
