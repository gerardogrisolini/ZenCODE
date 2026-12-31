//
//  AgentSettingsSecretsTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  The API keys and sign-ins of settings.json in the secret store: whatever
//  stops, refuses, or rewrites the file on the way, none is lost or mixed.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct AgentSettingsSecretsTests: SubscriptionCredentialFixtures {
    private static let workID = UUID()
    private static let model = AgentSettingsModelManifest(
        id: "custom:finto",
        kind: .remoteAPI,
        modelID: "finto",
        provider: AgentRemoteProvider(
            id: "custom", name: "Custom", baseURL: "https://utente:segreto-url@example.test/v1", modelID: "finto"
        )
    )

    /// Every kind of secret, each with a value that is easy to search for.
    private static let manifest = AgentSettingsManifest(
        models: [model],
        selectedModelID: "custom:finto",
        telegram: AgentTelegramSettingsManifest(
            enabled: true, botToken: "segreto-telegram", linkedChatID: -1_001_234_567_890,
            linkedChatTitle: "Casa", ownerUserID: 42,
            routes: [AgentTelegramRouteManifest(topicID: 7, roomID: "stanza")]
        ),
        remoteAPIKeysByProviderID: ["custom": "segreto-custom", "openrouter": "segreto-openrouter"],
        chatGPTSubscriptionCredentials: chatGPT("segreto-personale"),
        anthropicSubscriptionCredentials: AnthropicSubscriptionCredentials(
            accessToken: "access-segreto-claude", refreshToken: "refresh-segreto-claude",
            expiresAt: Date(timeIntervalSince1970: 2_000_000_000.25), scope: "user", catalogScopeID: UUID()
        ),
        subscriptionAccounts: AgentSubscriptionAccountsManifest(
            chatGPT: AgentSubscriptionAccounts(
                primaryName: "Personale",
                additional: [AgentSubscriptionAccount(id: workID, name: "Lavoro", credentials: chatGPT("segreto-lavoro"))]
            )
        ),
        responseLanguage: "it"
    )

    /// A support directory whose settings.json has every secret in plain text,
    /// as the versions before the store wrote it.
    private func withPlainSettings(
        _ manifest: AgentSettingsManifest = manifest,
        _ body: (_ settingsURL: URL, _ vault: FakeSecretVault, _ root: URL) async throws -> Void
    ) async throws {
        try await withFakeSecretVaults { root, vault in
            let directory = root.appendingPathComponent("support", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await AppStorageDirectory.withSupportDirectoryURL(directory) {
                let settingsURL = AgentSettingsManifestStore.settingsURL()
                try AgentSettingsManifestStore.encodedData(for: manifest).write(to: settingsURL)
                try await body(settingsURL, vault(directory), root)
            }
        }
    }

    private func prepare(warnings: (String) -> Void = { _ in }) throws {
        try AgentSettingsManifestStore.prepareSecrets(operatorIsPresent: false, warningSink: warnings)
    }

    private func text(of url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    /// What a `zen` that predates the store makes of the file: it decodes what
    /// it knows, and writes that back.
    private func rewriteAsOlderZen(
        _ url: URL,
        _ change: (inout AgentSettingsManifest) -> Void = { _ in }
    ) throws {
        let manifest = try JSONDecoder().decode(AgentSettingsManifest.self, from: Data(contentsOf: url))
        try AgentSettingsManifestStore.encodedData(for: manifest.updating(change)).write(to: url)
    }

    /// The bytes of every file in the journal of an interrupted transaction.
    private func journaledData(in directory: URL) throws -> [Data] {
        let journal = try JSONDecoder().decode(
            JSONValue.self, from: Data(contentsOf: SensitiveManifestCoordination.journalFileURL(in: directory))
        )
        let entries = journal.objectValue?["entries"]?.arrayValue ?? []
        let values = entries.flatMap { entry -> [JSONValue?] in
            [entry.objectValue?["originalData"], entry.objectValue?["intendedData"]]
        }
        let data = values.compactMap { $0?.stringValue }.compactMap { Data(base64Encoded: $0) }
        try #require(data.count == 2)
        return data
    }

    // MARK: - Migration

    @Test
    func migrationMovesEverySecretAndNothingElse() async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
            #expect(vault.stored == nil, "reading must not write")

            try prepare()

            let text = try text(of: settingsURL)
            #expect(!text.contains("segreto"))
            for kept in ["Lavoro", "Personale", "Casa", "stanza", "custom:finto", "https://utente@example.test/v1"] {
                #expect(text.contains(kept), "\(kept)")
            }
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)

            // Done once; repeated loads do not ask the store again.
            let (writes, reads) = (vault.writes, vault.reads)
            try prepare()
            for _ in 0..<5 { _ = try AgentSettingsManifestStore.loadRequired() }
            #expect(vault.writes == writes)
            #expect(vault.reads == reads + 1)

            // Another process changes a key.
            let stored = String(decoding: try #require(vault.stored), as: UTF8.self)
            try vault.write(Data(stored.replacingOccurrences(of: "segreto-custom", with: "segreto-altrove").utf8))
            #expect(try AgentSettingsManifestStore.loadRequired().apiKey(providerID: "custom") == "segreto-altrove")
        }
    }

    /// The writes of a migration: the new secrets, then the removal of the
    /// previous ones.
    @Test(arguments: [
        [FakeSecretVault.WriteFailure.before(.temporarilyUnavailable("test"))],
        [.after(.temporarilyUnavailable("test"))],
        [nil, .before(.failed("test"))]
    ])
    func interruptedMigrationLosesNothingAndGoesOn(failures: [FakeSecretVault.WriteFailure?]) async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            vault.failWrites(failures)
            var warnings: [String] = []
            try prepare { warnings.append($0) }
            let isMoved = try !text(of: settingsURL).contains("segreto")
            #expect(isMoved == (failures.count == 2))
            #expect(warnings.isEmpty == isMoved)
            #expect(warnings.allSatisfy { !$0.contains("segreto") })
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)

            try prepare()
            #expect(try !text(of: settingsURL).contains("segreto"))
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
        }
    }

    // MARK: - Refusals

    @Test(arguments: [
        SecretVaultError.temporarilyUnavailable("test"), .accessDenied("test"), .failed("test"),
        .undecryptable("test")
    ])
    func storeThatRefusesStopsEverythingAndIsNotOverwritten(error: SecretVaultError) async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            try prepare()
            let file = try Data(contentsOf: settingsURL)
            let stored = try #require(vault.stored)
            let writes = vault.writes
            vault.failReads(with: error)

            for operation in [
                { try AgentSettingsManifestStore.save(AgentSettingsManifest(models: [])) },
                { try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(Self.chatGPT("nuovo")) },
                { try AgentSettingsManifestStore.saveSelectedThinkingSelection(nil) },
                { try prepare() }
            ] {
                #expect(throws: AgentSettingsSecretsError.self, performing: operation)
            }
            #expect(try Data(contentsOf: settingsURL) == file)
            #expect(vault.stored == stored)
            #expect(vault.writes == writes, "a store that cannot be read must not be written")

            vault.failReads(with: nil)
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
        }
    }

    @Test
    func storeThatLostTheSecretsIsNotAnEmptyConfiguration() async throws {
        try await withPlainSettings { _, vault, _ in
            try prepare()
            try vault.remove()
            let error = try #require(throws: AgentSettingsSecretsError.self) {
                try AgentSettingsManifestStore.loadRequired()
            }
            guard case .unreadable = error else {
                Issue.record("lost secrets must be unreadable: \(error)")
                return
            }
            #expect(throws: AgentSettingsSecretsError.self) {
                try AgentSettingsManifestStore.saveSelectedThinkingSelection(nil)
            }
        }
    }

    @Test
    func secretsOfTwoConfigurationsNeverMix() async throws {
        try await withPlainSettings { settingsURL, vault, root in
            try prepare()
            let earlier = try Data(contentsOf: settingsURL)
            try AgentSettingsManifestStore.save(Self.manifest.updating { $0.remoteAPIKeysByProviderID["xai"] = "segreto-xai" })
            // An earlier copy of the same file finds the secrets of now.
            try earlier.write(to: settingsURL)
            #expect(try AgentSettingsManifestStore.loadRequired().apiKey(providerID: "xai") == "segreto-xai")

            // The file of another computer finds none, and says so.
            let other = root.appendingPathComponent("other", isDirectory: true)
            let foreign = try AppStorageDirectory.withSupportDirectoryURL(other) {
                try AgentSettingsManifestStore.save(Self.manifest)
                return try Data(contentsOf: AgentSettingsManifestStore.settingsURL())
            }
            try foreign.write(to: settingsURL)
            #expect(throws: AgentSettingsSecretsError.self) { try AgentSettingsManifestStore.loadRequired() }

            // Without the file the user starts from nothing, also when what the
            // store has cannot be read; one sign-in that is saved meanwhile does
            // not drop the others.
            try FileManager.default.removeItem(at: settingsURL)
            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(Self.chatGPT("segreto-nuovo"))
            #expect(try AgentSettingsManifestStore.loadRequired().apiKey(providerID: "xai") == "segreto-xai")
            try FileManager.default.removeItem(at: settingsURL)
            let fresh = AgentSettingsManifest(models: [])
            try AgentSettingsManifestStore.save(fresh)
            #expect(try AgentSettingsManifestStore.loadRequired() == fresh)
            try FileManager.default.removeItem(at: settingsURL)
            try vault.damage()
            try AgentSettingsManifestStore.save(fresh)
            #expect(try AgentSettingsManifestStore.loadRequired() == fresh)
        }
    }

    @Test
    func withoutAStoreTheSecretsStayInTheFileUntilThereIsOne() async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            vault.failReads(with: .unsupported("test"))
            let file = try Data(contentsOf: settingsURL)
            try prepare()
            #expect(try Data(contentsOf: settingsURL) == file)
            let changed = Self.manifest.updating { $0.responseLanguage = "en" }
            try AgentSettingsManifestStore.save(changed)
            #expect(try JSONDecoder().decode(AgentSettingsManifest.self, from: Data(contentsOf: settingsURL)) == changed)

            vault.failReads(with: nil)
            try prepare()
            #expect(try !text(of: settingsURL).contains("segreto"))
            #expect(try AgentSettingsManifestStore.loadRequired() == changed)
        }
    }

    // MARK: - A store that refuses writes

    /// The secrets never left the file, so using it as before exposes nothing
    /// more: the setup and the renewal of a sign-in go on.
    @Test(.enabled(if: environmentSuppliesNoSignIn))
    func aFileThatWasNeverMovedStaysInUseUntilTheStoreTakesIt() async throws {
        let old = "segreto-vecchio-\(UUID())"
        let signedIn = Self.manifest.updating { $0.chatGPTSubscriptionCredentials = Self.chatGPT(old) }
        try await withPlainSettings(signedIn) { settingsURL, vault, _ in
            vault.refuseWrites(with: .temporarilyUnavailable("test"))
            let file = try Data(contentsOf: settingsURL)
            var warnings: [String] = []
            try prepare { warnings.append($0) }
            #expect(warnings.count == 1)
            #expect(try Data(contentsOf: settingsURL) == file)

            try AgentSettingsManifestStore.checkSecretsCanBeSaved()
            var expected = signedIn.updating { $0.remoteAPIKeysByProviderID["xai"] = "segreto-xai" }
            try ZenFileService.ensureRequiredFiles(
                settingsManifest: expected, overwriteSettings: true, stagedAgentProfiles: nil,
                expectedBaseline: .capture()
            )
            #expect(try AgentSettingsManifestStore.loadRequired() == expected)

            let requests = RequestCounter()
            _ = try await Provider.chatGPT.renew(old, to: "segreto-rinnovato", requests: requests)
            expected = expected.updating { $0.chatGPTSubscriptionCredentials = Self.chatGPT("segreto-rinnovato") }
            #expect(await requests.tokens == ["refresh-\(old)"])
            #expect(try AgentSettingsManifestStore.loadRequired() == expected)
            #expect(vault.stored == nil)

            // Any save moves them as soon as the store takes them.
            vault.refuseWrites(with: nil)
            expected = expected.updating { $0.responseLanguage = "en" }
            try AgentSettingsManifestStore.save(expected)
            #expect(try !text(of: settingsURL).contains("segreto"))
            #expect(try AgentSettingsManifestStore.loadRequired() == expected)
        }
    }

    /// Files with secrets in plain text, and none of the generation the store
    /// already holds for them.
    enum FileInFrontOfAGeneration: CaseIterable, Sendable {
        case rewrittenByAnOlderZen, imported, interruptedMove
    }

    @Test(.enabled(if: environmentSuppliesNoSignIn), arguments: FileInFrontOfAGeneration.allCases)
    func onceTheStoreHoldsAGenerationNothingIsSavedInPlainText(file: FileInFrontOfAGeneration) async throws {
        let old = "segreto-vecchio-\(UUID())"
        let signedIn = Self.manifest.updating { $0.chatGPTSubscriptionCredentials = Self.chatGPT(old) }
        try await withPlainSettings(signedIn) { settingsURL, vault, _ in
            let plain = try Data(contentsOf: settingsURL)
            switch file {
            case .rewrittenByAnOlderZen:
                try prepare()
                try rewriteAsOlderZen(settingsURL) {
                    $0.chatGPTSubscriptionCredentials = Self.chatGPT(old)
                    $0.remoteAPIKeysByProviderID["openai"] = "segreto-openai"
                }
            case .imported:
                try prepare()
                let store = AgentSettingsSecretsStore(settingsURL: settingsURL)
                try #require(store.markedAsComplete(plain)).write(to: settingsURL)
            case .interruptedMove:
                // This save itself leaves the generation, and must see it.
                vault.failWrites([.after(.temporarilyUnavailable("test"))])
                #expect(throws: AgentSettingsSecretsError.self) {
                    try AgentSettingsManifestStore.save(signedIn.updating { $0.responseLanguage = "en" })
                }
                #expect(try Data(contentsOf: settingsURL) == plain)
            }
            let written = try Data(contentsOf: settingsURL)
            let stored = try #require(vault.stored)
            let settings = try AgentSettingsManifestStore.loadRequired()
            vault.refuseWrites(with: .temporarilyUnavailable("test"))

            let requests = RequestCounter()
            await #expect(throws: AgentSettingsSecretsError.self) {
                try await Provider.chatGPT.renew(old, to: "segreto-nuovo", requests: requests)
            }
            #expect(await requests.tokens.isEmpty)
            for operation in [
                { try AgentSettingsManifestStore.checkSecretsCanBeSaved() },
                { try AgentSettingsManifestStore.save(settings.updating { $0.responseLanguage = "en" }) },
                {
                    try ZenFileService.ensureRequiredFiles(
                        settingsManifest: settings.updating { $0.responseLanguage = "en" }, overwriteSettings: true,
                        stagedAgentProfiles: nil, expectedBaseline: .capture()
                    )
                }
            ] {
                #expect(throws: AgentSettingsSecretsError.self, performing: operation)
            }
            #expect(try Data(contentsOf: settingsURL) == written)
            #expect(vault.stored == stored)
            #expect(try AgentSettingsManifestStore.loadRequired() == settings)
        }
    }

    // MARK: - A zen that predates the store

    @Test
    func olderZenThatRewritesTheFileLosesNothingAndItsNewSignInsWin() async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            try prepare()

            // It opens the file, drops what it does not know, and signs in again.
            try rewriteAsOlderZen(settingsURL) {
                #expect($0.telegram == nil)
                $0.chatGPTSubscriptionCredentials = Self.chatGPT("segreto-nuovo")
                $0.remoteAPIKeysByProviderID["openai"] = "segreto-openai"
            }
            let expected = Self.manifest.updating {
                $0.chatGPTSubscriptionCredentials = Self.chatGPT("segreto-nuovo")
                $0.remoteAPIKeysByProviderID["openai"] = "segreto-openai"
            }
            #expect(try AgentSettingsManifestStore.loadRequired() == expected)

            // Its sign-in is renewed before the secrets moved, and the process
            // stops as soon as the renewal is in the store: the token it
            // replaces must not be in front of it, in the file.
            let renewed = Self.chatGPT("segreto-rinnovato")
            vault.failWrites([nil, nil, .after(.failed("test"))])
            #expect(throws: AgentSettingsSecretsError.self) {
                try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(renewed)
            }
            #expect(try !text(of: settingsURL).contains("segreto"))
            #expect(
                try AgentSettingsManifestStore.loadRequired()
                    == expected.updating { $0.chatGPTSubscriptionCredentials = renewed }
            )
        }
    }

    // MARK: - Setup

    /// A setup that stopped after it replaced settings.json: the next process
    /// restores the file from the journal.
    @Test
    func interruptedSetupGoesBackToThePreviousSecrets() async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            try prepare()
            let directory = settingsURL.deletingLastPathComponent()
            let previous = try Data(contentsOf: settingsURL)
            let changed = Self.manifest.updating {
                $0.responseLanguage = "en"
                $0.remoteAPIKeysByProviderID = ["custom": "segreto-del-setup"]
                $0.chatGPTSubscriptionCredentials = nil
            }
            try SensitiveManifestCoordination.withExclusiveLock(supportDirectoryURL: directory) { () throws -> Void in
                let staged = try AgentSettingsSecretsStore(settingsURL: settingsURL).stageForTransaction(
                    AgentSettingsManifestStore.encodedData(for: changed), replacingUnreadableSecrets: false
                )
                try SensitiveManifestCoordination.beginTransaction(
                    [SensitiveManifestCoordination.Change(
                        url: settingsURL, originalData: staged.fileData, intendedData: previous
                    )],
                    supportDirectoryURL: directory
                )
                try SensitiveFilePermissions.writeDurably(staged.fileData, to: settingsURL)
            }
            for data in try journaledData(in: directory) {
                #expect(!String(decoding: data, as: UTF8.self).contains("segreto"))
            }

            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
            #expect(try Data(contentsOf: settingsURL) == previous)

            // A renewal leaves no copy of the token it replaces in the store.
            let renewed = Self.chatGPT("segreto-rinnovato")
            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(renewed)
            let stored = String(decoding: try #require(vault.stored), as: UTF8.self)
            #expect(!stored.contains("segreto-personale") && !stored.contains("segreto-del-setup"))
            try rewriteAsOlderZen(settingsURL)
            #expect(try AgentSettingsManifestStore.loadRequired().chatGPTSubscriptionCredentials == renewed)
        }
    }

    @Test
    func setupDoesNotOverwriteASignInRenewedWhileItWasOpen() async throws {
        try await withPlainSettings { settingsURL, _, _ in
            // Another zen moves the secrets while the setup is open: the bytes
            // of the file change, the settings do not, and the setup saves.
            let beforeMove = try SetupManifestBaseline.capture()
            try prepare()
            let other = Self.manifest.updating { $0.responseLanguage = "de" }
            try ZenFileService.ensureRequiredFiles(
                settingsManifest: other, overwriteSettings: true, stagedAgentProfiles: nil,
                expectedBaseline: beforeMove
            )
            #expect(try AgentSettingsManifestStore.loadRequired() == other)

            let baseline = try SetupManifestBaseline.capture()
            let file = try Data(contentsOf: settingsURL)
            let renewed = Self.chatGPT("segreto-rinnovato")
            try AgentSettingsManifestStore.saveChatGPTSubscriptionCredentials(renewed)
            #expect(try Data(contentsOf: settingsURL) == file, "a renewal does not touch the file")

            let changed = Self.manifest.updating { $0.responseLanguage = "en" }
            #expect(throws: ZenCODESupportFileServiceError.self) {
                try ZenFileService.ensureRequiredFiles(
                    settingsManifest: changed, overwriteSettings: true, stagedAgentProfiles: nil,
                    expectedBaseline: baseline
                )
            }
            #expect(try AgentSettingsManifestStore.loadRequired().chatGPTSubscriptionCredentials == renewed)

            // Opened again, it saves.
            let saved = try AgentSettingsManifestStore.loadRequired().updating { $0.responseLanguage = "en" }
            try ZenFileService.ensureRequiredFiles(
                settingsManifest: saved, overwriteSettings: true, stagedAgentProfiles: nil,
                expectedBaseline: .capture()
            )
            #expect(try AgentSettingsManifestStore.loadRequired() == saved)
            #expect(try !text(of: settingsURL).contains("segreto"))
        }
    }

    /// Damaged for good, or with the key of the system gone.
    @Test(arguments: [nil, SecretVaultError.undecryptable("test")])
    func setupStartsOverOnlyWhenTheSecretsAreLostAndTheUserSaysSo(refusal: SecretVaultError?) async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            try prepare()
            #expect(throws: AgentSettingsSecretsError.self) {
                try ZenCODESetupRunner.settingsToStartOver(
                    after: .unavailable("test"), write: { _ in },
                    confirm: { _, _ in
                        Issue.record("a store that is only locked must not be replaced")
                        return true
                    }
                )
            }

            if let refusal { vault.failReads(with: refusal) } else { try vault.damage() }
            let damaged = vault.stored
            let error = try #require(throws: AgentSettingsSecretsError.self) {
                try ZenCODESetupRunner.loadExistingSettingsIfPresent(
                    at: settingsURL, write: { _ in }, confirm: { _, _ in true }
                )
            }
            var defaults: [Bool] = []
            #expect(throws: error) {
                try ZenCODESetupRunner.settingsToStartOver(after: error, write: { _ in }) {
                    defaults.append($1)
                    return false
                }
            }
            #expect(defaults == [false])
            let left = try #require(try ZenCODESetupRunner.settingsToStartOver(
                after: error, write: { _ in }, confirm: { _, _ in true }
            ))
            #expect(left.models.map(\.id) == Self.manifest.models.map(\.id))
            #expect(left.responseLanguage == "it")
            #expect(left.toolOutputSecrets.isEmpty)
            #expect(vault.stored == damaged, "nothing is replaced before the setup is saved")

            let saved = left.updating { $0.remoteAPIKeysByProviderID = ["custom": "segreto-nuovo"] }
            try ZenFileService.ensureRequiredFiles(
                settingsManifest: saved, overwriteSettings: true, stagedAgentProfiles: nil,
                expectedBaseline: .capture(), replacingUnreadableSecrets: true
            )
            #expect(try AgentSettingsManifestStore.loadRequired() == saved)
            #expect(try !text(of: settingsURL).contains("segreto"))

            // Without settings.json the setup asks the same question before it
            // replaces what was lost.
            #expect(try ZenCODESetupRunner.lostSecrets() == nil)
            try FileManager.default.removeItem(at: settingsURL)
            if let refusal { vault.failReads(with: refusal) } else { try vault.damage() }
            let kept = vault.stored
            let lost = try #require(try ZenCODESetupRunner.lostSecrets())
            #expect(throws: lost) {
                try ZenCODESetupRunner.settingsToStartOver(after: lost, write: { _ in }) {
                    defaults.append($1)
                    return false
                }
            }
            #expect(defaults == [false, false])
            #expect(vault.stored == kept)
        }
    }

    /// Readable secrets, or ones the store has lost or cannot decrypt.
    @Test(arguments: [nil, SecretVaultError.lost("test"), .undecryptable("test")])
    func resetRemovesTheSecretsOrChangesNothing(gone: SecretVaultError?) async throws {
        try await withPlainSettings { settingsURL, vault, _ in
            try prepare()
            for refusal in [
                SecretVaultError.accessDenied("test"), .temporarilyUnavailable("test"), .failed("test")
            ] {
                vault.failReads(with: refusal)
                #expect(throws: AgentSettingsSecretsError.self) {
                    try ZenCODESetupRunner.resetRemoteConfiguration()
                }
            }
            vault.failReads(with: nil)
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)

            vault.failReads(with: gone)
            try ZenCODESetupRunner.resetRemoteConfiguration()
            #expect(vault.stored == nil)
            #expect(!FileManager.default.fileExists(atPath: settingsURL.path))
        }
    }

    // MARK: - Renewal

    enum Provider: CaseIterable, Sendable {
        case chatGPT, claude

        /// Renews the sign-in `name`, which the server would turn into `newName`,
        /// and returns the access token to use.
        func renew(_ name: String, to newName: String, requests: RequestCounter) async throws -> String {
            switch self {
            case .chatGPT:
                try await ChatGPTSubscriptionAuthService.refresh(
                    credentials: AgentSettingsSecretsTests.chatGPT(name), persist: true
                ) { token in
                    await requests.record(token)
                    return AgentSettingsSecretsTests.chatGPT(newName)
                }.accessToken
            case .claude:
                try await AnthropicSubscriptionAuthService.refresh(
                    credentials: AgentSettingsSecretsTests.claude(name), persist: true
                ) { token in
                    await requests.record(token)
                    return AgentSettingsSecretsTests.claude(newName)
                }.accessToken
            }
        }

        func savedAccessToken() throws -> String? {
            let manifest = try AgentSettingsManifestStore.loadRequired()
            return switch self {
            case .chatGPT: manifest.chatGPTSubscriptionCredentials?.accessToken
            case .claude: manifest.anthropicSubscriptionCredentials?.accessToken
            }
        }
    }

    actor RequestCounter {
        private(set) var tokens: [String] = []
        func record(_ token: String) { tokens.append(token) }
    }

    /// A sign-in of the environment replaces the saved ones.
    private static let environmentSuppliesNoSignIn = ChatGPTSubscriptionAuthService.environmentAccessToken() == nil
        && AnthropicSubscriptionAuthService.environmentAccessToken() == nil

    @Test(.enabled(if: environmentSuppliesNoSignIn), arguments: Provider.allCases)
    func renewalNeverSpendsATokenTwiceNorLosesTheNewOne(provider: Provider) async throws {
        // A refresh token identifies a renewal in the whole process.
        let old = "vecchio-\(UUID())"
        let signedIn = Self.manifest.updating {
            $0.chatGPTSubscriptionCredentials = Self.chatGPT(old)
            $0.anthropicSubscriptionCredentials = Self.claude(old)
        }
        try await withPlainSettings(signedIn) { _, vault, _ in
            try prepare()
            let requests = RequestCounter()
            let unavailable = SecretVaultError.temporarilyUnavailable("test")

            // The store cannot be read, or not written: the server is not asked.
            vault.failReads(with: unavailable)
            await #expect(throws: AgentSettingsSecretsError.self) {
                try await provider.renew(old, to: "nuovo", requests: requests)
            }
            vault.failReads(with: nil)
            vault.failWrites([.before(unavailable)])
            await #expect(throws: AgentSettingsSecretsError.self) {
                try await provider.renew(old, to: "nuovo", requests: requests)
            }
            #expect(await requests.tokens.isEmpty)

            // It takes the test write and then refuses the new token, which is
            // used all the same, twice, for one request.
            vault.failWrites([nil, .before(unavailable), .before(unavailable)])
            for _ in 0..<2 {
                #expect(try await provider.renew(old, to: "nuovo", requests: requests) == "access-nuovo")
                #expect(try provider.savedAccessToken() == "access-\(old)")
            }
            // It is saved as soon as the store takes it.
            #expect(try await provider.renew(old, to: "altro", requests: requests) == "access-nuovo")
            #expect(try provider.savedAccessToken() == "access-nuovo")
            #expect(await requests.tokens == ["refresh-\(old)"])
        }
    }

    // MARK: - Backup

    @Test(arguments: [false, true])
    func backupCarriesTheSecretsToADirectoryThatHadOthers(undecryptable: Bool) async throws {
        try await withPlainSettings { settingsURL, _, root in
            try prepare()
            let directory = settingsURL.deletingLastPathComponent()
            try Data("cifrato".utf8).write(to: directory.appendingPathComponent("settings.json.secrets"))
            try Data("{}".utf8).write(to: directory.appendingPathComponent("altro.json"))
            let namesBefore = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            let archiveURL = root.appendingPathComponent("backup/zencode.tar.gz")

            let result = try SupportDirectoryArchive.exportReplacingExisting(from: directory, to: archiveURL)

            // No plain copy is left, and the encrypted file stays at home.
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == namesBefore)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backup").path)
                == ["zencode.tar.gz"])
            let entries = try SupportDirectoryArchive.validate(archiveURL: archiveURL).entries
            #expect(entries.map(\.path) == ["altro.json", "settings.json"])
            #expect(result.fileCount == 2)
            // What a `zen` that predates the store imports: a complete file.
            let archived = try SupportDirectoryArchive.extractMemberData(
                archiveURL: archiveURL, memberPath: "payload/settings.json"
            )
            #expect(try JSONDecoder().decode(AgentSettingsManifest.self, from: archived) == Self.manifest)
            #expect(!String(decoding: archived, as: UTF8.self).contains(AgentSettingsSecretsStore.generationKey))

            let other = root.appendingPathComponent("other", isDirectory: true)
            try AppStorageDirectory.withSupportDirectoryURL(other) {
                try AgentSettingsManifestStore.save(AgentSettingsManifest(
                    models: [], remoteAPIKeysByProviderID: ["xai": "segreto-altrui"],
                    chatGPTSubscriptionCredentials: Self.chatGPT("segreto-altrui")
                ))
                // Importing a backup is a way out for secrets nothing decrypts.
                if undecryptable {
                    let store = AgentSettingsSecretsStore.vault(other, .forbidden)
                    try #require(store as? FakeSecretVault).failReads(with: .undecryptable("test"))
                }
                _ = try SupportDirectoryArchive.import(from: archiveURL, into: other)
                #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
                try prepare()
                #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
                #expect(try !text(of: AgentSettingsManifestStore.settingsURL()).contains("segreto"))
            }
            // The two directories never shared a store.
            #expect(try AgentSettingsManifestStore.loadRequired() == Self.manifest)
        }
    }
}
