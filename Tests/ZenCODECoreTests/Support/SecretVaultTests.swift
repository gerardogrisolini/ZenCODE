//
//  SecretVaultTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  Never the login keychain nor the real support directory: on macOS each test
//  has a keychain file of its own, on Linux the encrypted file is in a
//  temporary directory.
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODERuntime

private let firstSecrets = Data("finto-segreto-uno".utf8)
/// Larger than the buffer of a pipe.
private let secondSecrets = Data(String(repeating: "finto-segreto-due ", count: 20_000).utf8)

/// The error `operation` throws. Its text must not carry the secrets.
private func vaultError(of operation: () throws -> Void) throws -> SecretVaultError {
    let error = try #require(throws: SecretVaultError.self, performing: operation)
    #expect(!error.localizedDescription.contains("finto-segreto"))
    #expect(!String(reflecting: error).contains("finto-segreto"))
    return error
}

private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("zencode-secret-vault-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

@discardableResult
private func runTool(_ path: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

/// What every real store must do, for two support directories that share it.
private func checkRoundTrip(first: any SecretVault, second: any SecretVault) throws {
    #expect(try first.read() == .missing)
    let empty = first.revision()
    try first.write(firstSecrets)
    let written = first.revision()
    #expect(written != empty)
    #expect(try first.read() == .secrets(firstSecrets))
    #expect(first.revision() == written)
    #expect(try second.read() == .missing)

    try second.write(firstSecrets)
    try first.write(secondSecrets)
    #expect(first.revision() != written)
    #expect(try first.read() == .secrets(secondSecrets))
    #expect(try second.read() == .secrets(firstSecrets))

    try first.remove()
    try first.remove()
    #expect(try first.read() == .missing)
    #expect(try second.read() == .secrets(firstSecrets))
}

@Suite
struct SystemSecretVaultTests {
    @Test
    func testProcessNeverReachesTheStoreOfTheUser() throws {
        try withTemporaryDirectory { directory in
            let vault = SystemSecretVault.vault(supportDirectoryURL: directory, interaction: .forbidden)
            #expect(vault is UnsupportedSecretVault)
        }
    }
}

#if os(macOS)
@Suite
struct KeychainSecretVaultTests {
    /// Creates a keychain file, unlocked and outside the search list.
    private func withKeychain(_ body: (_ keychainURL: URL, _ directory: URL) throws -> Void) throws {
        try withTemporaryDirectory { directory in
            let keychainURL = directory.appendingPathComponent("test.keychain-db")
            try #require(try security("create-keychain", "-p", "finta", keychainURL.path) == 0)
            try #require(FileManager.default.fileExists(atPath: keychainURL.path))
            defer { _ = try? security("delete-keychain", keychainURL.path) }
            try body(keychainURL, directory)
        }
    }

    @discardableResult
    private func security(_ arguments: String...) throws -> Int32 {
        try runTool("/usr/bin/security", arguments)
    }

    private func vault(
        _ directory: URL,
        _ keychainURL: URL,
        patience: Duration = SecretVaultRetry.defaultPatience
    ) -> KeychainSecretVault {
        KeychainSecretVault(
            supportDirectoryURL: directory, keychainURL: keychainURL, interaction: .forbidden, patience: patience
        )
    }

    @Test
    func roundTripKeepsSupportDirectoriesApart() throws {
        try withKeychain { keychainURL, directory in
            let other = directory.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try checkRoundTrip(first: vault(directory, keychainURL), second: vault(other, keychainURL))
        }
    }

    /// A window of the keychain that nobody answers must not stop, for as long
    /// as it is open, who may not open one and holds the manifest lock.
    @Test
    func aWindowOfAnotherVaultIsNotWaitedForWithoutEnd() throws {
        try withKeychain { keychainURL, directory in
            try vault(directory, keychainURL).write(firstSecrets)
            let (opened, answered, closed) = (
                DispatchSemaphore(value: 0), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)
            )
            Thread.detachNewThread {
                KeychainSecretVault.turn.withLock { _ in
                    opened.signal()
                    // The limit is only for a vault that does wait.
                    _ = answered.wait(timeout: .now() + 60)
                }
                closed.signal()
            }
            opened.wait()

            let impatient = vault(directory, keychainURL, patience: .milliseconds(200))
            let start = ContinuousClock.now
            for operation in [{ _ = try impatient.read() }, { try impatient.write(secondSecrets) }] {
                guard case .temporarilyUnavailable = try vaultError(of: operation) else {
                    Issue.record("a keychain in use must be temporarily unavailable")
                    return
                }
            }
            #expect(ContinuousClock.now - start < .seconds(30))

            answered.signal()
            closed.wait()
            #expect(try vault(directory, keychainURL).read() == .secrets(firstSecrets))
        }
    }

    @Test
    func secretsThatCannotBeReadAreNeverMissing() throws {
        try withKeychain { keychainURL, directory in
            let vault = vault(directory, keychainURL)

            // An item that trusts no program, as after an update of `zen`.
            let account = try #require(realpath(directory.path, nil))
            defer { free(account) }
            try #require(try security(
                "add-generic-password", "-s", KeychainSecretVault.service, "-a", String(cString: account),
                "-w", "finto-segreto-altrui", "-T", "", keychainURL.path
            ) == 0)
            guard case .accessDenied = try vaultError(of: { _ = try vault.read() }) else {
                Issue.record("an item of another program must be access denied")
                return
            }

            try security("lock-keychain", keychainURL.path)
            for operation in [{ _ = try vault.read() }, { try vault.write(firstSecrets) }] {
                guard case .temporarilyUnavailable = try vaultError(of: operation) else {
                    Issue.record("a locked keychain must be temporarily unavailable")
                    return
                }
            }

            // Reading only: a write that ignored the missing keychain would end
            // in the default one, the login keychain.
            let absent = self.vault(directory, directory.appendingPathComponent("absent.keychain-db"))
            guard case .temporarilyUnavailable = try vaultError(of: { _ = try absent.read() }) else {
                Issue.record("an absent keychain must be temporarily unavailable")
                return
            }
        }
    }
}
#endif

#if canImport(Glibc)
@Suite
struct SystemdSecretVaultTests {
    /// Containers and older distributions have no systemd that can do this.
    private static let isSupported: Bool = {
        do throws(SecretVaultError) {
            _ = try SystemdSecretVault(supportDirectoryURL: FileManager.default.temporaryDirectory).read()
            return true
        } catch .unsupported {
            return false
        } catch {
            return true
        }
    }()

    @Test(.enabled(if: isSupported))
    func roundTripKeepsSupportDirectoriesApart() throws {
        try withTemporaryDirectory { directory in
            let other = directory.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let second = SystemdSecretVault(supportDirectoryURL: other)
            try checkRoundTrip(first: SystemdSecretVault(supportDirectoryURL: directory), second: second)

            let encrypted = try Data(contentsOf: second.fileURL)
            #expect(encrypted.range(of: Data("finto".utf8)) == nil)
            let attributes = try FileManager.default.attributesOfItem(atPath: second.fileURL.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

            try encrypted.dropLast(20).write(to: second.fileURL)
            guard case .lost = try vaultError(of: { _ = try second.read() }) else {
                Issue.record("the secrets of a damaged file must be lost")
                return
            }
        }
    }

    /// A stand-in for `systemd-creds` that repeats its input on standard error
    /// and fails with `message` the first `failures` times, then copies its
    /// input to its output. As `varlinkctl`, its `call`, it answers that the
    /// service failed with `serviceError`.
    private func vault(
        in directory: URL,
        version: Int = 257,
        failures: Int = 0,
        message: String = "",
        serviceError: Int32 = 0,
        patience: Duration = .milliseconds(300),
        isStarting: Bool = false
    ) throws -> SystemdSecretVault {
        let source = directory.appendingPathComponent("source-\(UUID().uuidString)")
        try """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 'systemd \(version) (test)'; exit 0; fi
        if [ "$1" = call ]; then
            cat >/dev/null; echo '{"errno":\(serviceError)}'; echo 'failed: io.systemd.System' >&2; exit 1
        fi
        echo call >> "$0.calls"
        if [ "$(wc -l < "$0.calls")" -le \(failures) ]; then cat >&2; echo '\(message)' >&2; exit 1; fi
        exec cat
        """.write(to: source, atomically: true, encoding: .utf8)
        // Copied by another process: a program this one just wrote may still be
        // open for writing in a child of a parallel test, and would not start.
        let tool = source.appendingPathExtension("tool")
        try #require(try runTool("/usr/bin/install", ["-m", "700", source.path, tool.path]) == 0)
        return SystemdSecretVault(
            supportDirectoryURL: directory,
            executableURL: tool,
            varlinkURL: tool,
            systemdDirectoryURL: directory,
            patience: patience,
            isStarting: { isStarting }
        )
    }

    @Test
    func waitsForAServiceThatIsStarting() throws {
        try withTemporaryDirectory { directory in
            let vault = try vault(
                in: directory,
                failures: 2,
                message: "Failed to connect to io.systemd.Credentials: No such file or directory",
                patience: .seconds(20),
                isStarting: true
            )
            try vault.write(secondSecrets)
            #expect(try vault.read() == .secrets(secondSecrets))
        }
    }

    @Test
    func everyRefusalHasItsOwnState() throws {
        try withTemporaryDirectory { directory in
            // Nothing stored yet, and a system that cannot store anything.
            let old = try vault(in: directory, version: 255)
            for operation in [{ _ = try old.read() }, { try old.write(firstSecrets) }] {
                guard case .unsupported = try vaultError(of: operation) else {
                    Issue.record("systemd 255 must be unsupported")
                    return
                }
            }

            let starting = try vault(
                in: directory,
                failures: .max,
                message: "Failed to connect to io.systemd.Credentials: Connection refused"
            )
            guard case .temporarilyUnavailable = try vaultError(of: { try starting.write(firstSecrets) }) else {
                Issue.record("a service that never answers must be temporarily unavailable")
                return
            }
            #expect(!FileManager.default.fileExists(atPath: starting.fileURL.path))

            try vault(in: directory).write(firstSecrets)
            // The secrets are stored: this system must not look unsupported now.
            guard case .temporarilyUnavailable = try vaultError(of: { _ = try old.read() }) else {
                Issue.record("stored secrets must not become unsupported")
                return
            }
            let denied = try vault(
                in: directory,
                failures: .max,
                message: "Failed to decrypt: org.varlink.service.PermissionDenied"
            )
            guard case .accessDenied = try vaultError(of: { _ = try denied.read() }) else {
                Issue.record("a refused user must be access denied")
                return
            }
            // The one line for every error of the system: only a missing key
            // may lead a user to give the secrets up, never a passing error.
            for (serviceError, isKey) in [
                (ENOENT, true), (EPERM, true), (ENOMEM, false), (EBUSY, false), (ENOTRECOVERABLE, false)
            ] {
                let refused = try vault(
                    in: directory, failures: .max, message: "Failed to decrypt: io.systemd.System",
                    serviceError: serviceError
                )
                switch try vaultError(of: { _ = try refused.read() }) {
                case .undecryptable: #expect(isKey, "\(serviceError)")
                case .failed: #expect(!isKey, "\(serviceError)")
                case let error: Issue.record("\(serviceError): \(error)")
                }
            }
            let foreign = try vault(in: directory, failures: .max, message: "Bad credential format.")
            guard case .lost = try vaultError(of: { _ = try foreign.read() }) else {
                Issue.record("the secrets of a file of another computer must be lost")
                return
            }
        }
    }
}
#endif
