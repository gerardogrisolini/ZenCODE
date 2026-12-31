//
//  FakeSecretVault.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

import Foundation
import Synchronization
@testable import ZenCODERuntime

/// The secret store of one support directory in a file of a temporary directory,
/// outside that support directory as the keychain is. It fails on request.
final class FakeSecretVault: SecretVault {
    enum WriteFailure {
        /// Nothing is stored.
        case before(SecretVaultError)
        /// The data is stored, but the writer stops there: as good as a crash
        /// between the store and `settings.json`.
        case after(SecretVaultError)
    }

    private struct State {
        var readError: SecretVaultError?
        var writeFailures: [WriteFailure?] = []
        var writeRefusal: SecretVaultError?
        var reads = 0
        var writes = 0
    }

    private let fileURL: URL
    private let state = Mutex(State())

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    var reads: Int { state.withLock { $0.reads } }
    var writes: Int { state.withLock { $0.writes } }

    /// The stored bytes, whatever the vault answers.
    var stored: Data? { try? Data(contentsOf: fileURL) }

    /// Damages what is stored, as something outside ZenCODE could.
    func damage() throws {
        try Data("danneggiato".utf8).write(to: fileURL, options: .atomic)
    }

    func failReads(with error: SecretVaultError?) {
        state.withLock { $0.readError = error }
    }

    /// What happens to the next writes, in order; `nil` succeeds.
    func failWrites(_ failures: [WriteFailure?]) {
        state.withLock { $0.writeFailures = failures }
    }

    /// Every write fails with `error` from now on, and nothing is stored.
    func refuseWrites(with error: SecretVaultError?) {
        state.withLock { $0.writeRefusal = error }
    }

    func read() throws(SecretVaultError) -> SecretVaultContents {
        let error = state.withLock { state in
            state.reads += 1
            return state.readError
        }
        if let error { throw error }
        return stored.map(SecretVaultContents.secrets) ?? .missing
    }

    func write(_ secrets: Data) throws(SecretVaultError) {
        let (error, refusal, failure) = state.withLock { state in
            state.writes += 1
            return (
                state.readError, state.writeRefusal,
                state.writeFailures.isEmpty ? nil : state.writeFailures.removeFirst()
            )
        }
        // Like the keychain, this one could write where it cannot read: the
        // caller must not try.
        if case .unsupported? = error { throw error! }
        if let refusal { throw refusal }
        if case let .before(error) = failure { throw error }
        do {
            try secrets.write(to: fileURL, options: .atomic)
        } catch {
            throw .failed("test: \(error.localizedDescription)")
        }
        // What is written now is encrypted with the keys there are now.
        if Self.isGone(error) { failReads(with: nil) }
        if case let .after(error) = failure { throw error }
    }

    func remove() throws(SecretVaultError) {
        // Deleting takes no key: what cannot be read any more still goes.
        if let error = state.withLock({ $0.readError }), !Self.isGone(error) { throw error }
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static func isGone(_ error: SecretVaultError?) -> Bool {
        switch error {
        case .lost, .undecryptable: true
        default: false
        }
    }

    func revision() -> SecretVaultRevision {
        SecretVaultRevision(ofFileAt: fileURL)
    }
}

/// Runs `body` with a temporary directory where each support directory has a
/// ``FakeSecretVault`` of its own, which `vault` gives.
func withFakeSecretVaults(
    _ body: (_ root: URL, _ vault: @escaping @Sendable (URL) -> FakeSecretVault) async throws -> Void
) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("zencode-settings-secrets-\(UUID().uuidString)", isDirectory: true)
        .standardizedFileURL
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let vaults = Mutex<[String: FakeSecretVault]>([:])
    let vault: @Sendable (URL) -> FakeSecretVault = { directory in
        vaults.withLock { vaults in
            let path = directory.standardizedFileURL.path
            if let vault = vaults[path] { return vault }
            let vault = FakeSecretVault(fileURL: root.appendingPathComponent("vault-\(vaults.count)"))
            vaults[path] = vault
            return vault
        }
    }
    try await AgentSettingsSecretsStore.$vault.withValue({ directory, _ in vault(directory) }) {
        try await body(root, vault)
    }
}
