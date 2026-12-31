//
//  SystemdSecretVault.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if canImport(Glibc)
// MemberImportVisibility credits the C struct `timespec` to CoreFoundation or
// to CDispatch depending on the build configuration: import both.
import CoreFoundation
import CDispatch
import Foundation
import Glibc
import Synchronization

/// The secrets of a support directory as a file in it, encrypted by
/// `systemd-creds --user`: only systemd holds the key, and it decrypts the file
/// for the same user on the same computer only. It needs no desktop and asks
/// nothing. User credentials exist since systemd 256.
///
/// While there is no encrypted file, what this system answers when it encrypts
/// and decrypts something tells whether it is a store at all. Only a missing
/// service, a refused user, and a systemd too old say that it is not; any other
/// failure is temporary. Once there is a file it is never `unsupported`, which
/// would let the caller go on as if the file held nothing.
struct SystemdSecretVault: SecretVault {
    /// The prefix keeps the file, and its temporary copy, among those the local
    /// tools may not touch (``SensitiveManifestFiles``).
    static let filename = AgentSettingsManifestStore.settingsFilename + ".secrets"
    /// Encrypted into the file: systemd refuses another credential in its place.
    static let credentialName = "zencode-settings-secrets"
    static let minimumVersion = 256

    let fileURL: URL
    let executableURL: URL
    /// `varlinkctl`, which tells what `systemd-creds` leaves out of an error.
    let varlinkURL: URL
    /// Exists exactly while systemd is the init system that is running.
    let systemdDirectoryURL: URL
    let patience: Duration
    /// Whether the computer has just started, so that what systemd does not offer
    /// may still come.
    let isStarting: @Sendable () -> Bool

    /// The defaults are the paths of the system, never looked up in `PATH`.
    init(
        supportDirectoryURL: URL,
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/systemd-creds"),
        varlinkURL: URL = URL(fileURLWithPath: "/usr/bin/varlinkctl"),
        systemdDirectoryURL: URL = URL(fileURLWithPath: "/run/systemd/system"),
        patience: Duration = SecretVaultRetry.defaultPatience,
        isStarting: @escaping @Sendable () -> Bool = Self.computerIsStarting
    ) {
        fileURL = supportDirectoryURL.appendingPathComponent(Self.filename, isDirectory: false)
        self.executableURL = executableURL
        self.varlinkURL = varlinkURL
        self.systemdDirectoryURL = systemdDirectoryURL
        self.patience = patience
        self.isStarting = isStarting
    }

    func read() throws(SecretVaultError) -> SecretVaultContents {
        guard let encrypted = try encryptedFile() else {
            return try contentsWithoutFile()
        }
        try requireToolForFile()
        do throws(SecretVaultError) {
            return .secrets(try decrypt(encrypted, isFirst: false, retryingFor: patience))
        } catch {
            // Shortly after the computer starts, what is missing may still come.
            guard case .failed = error, !isStarting(), let code = missingKeyError(of: encrypted) else {
                throw error
            }
            throw .undecryptable(
                "the key of the system is missing, or the security chip refuses, as after a change of Secure "
                    + "Boot (systemd error \(code) for \(fileURL.path))"
            )
        }
    }

    func write(_ secrets: Data) throws(SecretVaultError) {
        let encrypted: Data
        if try encryptedFile() == nil {
            encrypted = try firstEncryption(of: secrets, retryingFor: patience)
        } else {
            try requireToolForFile()
            encrypted = try encrypt(secrets, isFirst: false, retryingFor: patience)
        }
        try accessingFile {
            try SensitiveFilePermissions.writeDurably(encrypted, to: fileURL)
        }
    }

    func remove() throws(SecretVaultError) {
        guard try encryptedFile() != nil else { return }
        try accessingFile {
            try FileManager.default.removeItem(at: fileURL)
            try SensitiveFilePermissions.synchronizeDirectory(at: fileURL.deletingLastPathComponent())
        }
    }

    func revision() -> SecretVaultRevision {
        SecretVaultRevision(ofFileAt: fileURL)
    }

    // MARK: - File

    /// The encrypted file, or `nil` when there is none. The permissions come
    /// first: they fail for a link and for a file that cannot be inspected,
    /// which would otherwise look like no file.
    private func encryptedFile() throws(SecretVaultError) -> Data? {
        try accessingFile {
            try SensitiveFilePermissions.hardenExistingFile(at: fileURL)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            return try Data(contentsOf: fileURL)
        }
    }

    private func accessingFile<Value>(_ operation: () throws -> Value) throws(SecretVaultError) -> Value {
        do {
            return try operation()
        } catch {
            let reason = "\(fileURL.path) cannot be used (\(error.localizedDescription))"
            throw Self.isPermissionError(error) ? .accessDenied(reason) : .failed(reason)
        }
    }

    private static func isPermissionError(_ error: any Error) -> Bool {
        switch error {
        case let SensitiveFilePermissionsError.pathInspectionFailed(_, code),
             let SensitiveFilePermissionsError.temporaryFileCreationFailed(_, code),
             let SensitiveFilePermissionsError.atomicReplacementFailed(_, code):
            return code == EACCES || code == EPERM
        case let error as CocoaError:
            return error.code == .fileReadNoPermission || error.code == .fileWriteNoPermission
        default:
            return false
        }
    }

    // MARK: - Support

    /// What this process knows of a `systemd-creds`, so that it does not ask
    /// again before every operation.
    private struct Known {
        var version: Int?
        var support: Support?
    }

    private enum Support {
        /// It gave back what it had encrypted.
        case proven
        /// It never will here, for this reason.
        case absent(String)
    }

    /// By path of the tool.
    private static let knownTools = Mutex<[String: Known]>([:])

    private var known: Known {
        Self.knownTools.withLock { $0[executableURL.path] } ?? Known()
    }

    private func remember(_ support: Support) {
        Self.knownTools.withLock { $0[executableURL.path, default: Known()].support = support }
    }

    /// What is stored where there is no encrypted file: nothing, which needs no
    /// answer from systemd. A system that is only not ready is asked again by the
    /// next operation, and waited for by ``write(_:)``.
    private func contentsWithoutFile() throws(SecretVaultError) -> SecretVaultContents {
        if case .proven = known.support { return .missing }
        do throws(SecretVaultError) {
            _ = try firstEncryption(of: Data("ZenCODE".utf8), retryingFor: .zero)
        } catch {
            if case .unsupported = error { throw error }
        }
        return .missing
    }

    /// `secrets` encrypted for a file that does not exist yet, once systemd has
    /// given them back. It throws `unsupported` for a system that will never do
    /// that: without the service or the permission to use it, which is
    /// remembered, or with a systemd that cannot. Whatever else goes wrong is
    /// `temporarilyUnavailable`, and the next operation tries again.
    private func firstEncryption(
        of secrets: Data,
        retryingFor patience: Duration
    ) throws(SecretVaultError) -> Data {
        if case let .absent(reason) = known.support { throw .unsupported(reason) }
        if let problem = try toolProblem() { throw .unsupported(problem) }
        let reason: String
        do throws(SecretVaultError) {
            let encrypted = try encrypt(secrets, isFirst: true, retryingFor: patience)
            guard try decrypt(encrypted, isFirst: true, retryingFor: patience) == secrets else {
                throw .lost("")
            }
            remember(.proven)
            return encrypted
        } catch {
            switch error {
            // Known not to change: there is no service, or none for this user.
            case let .unsupported(why), let .accessDenied(why):
                reason = why
            case .temporarilyUnavailable:
                throw error
            // Anything else may pass, so it says nothing about this system.
            case .lost, .undecryptable:
                throw .temporarilyUnavailable("systemd does not give back what it has just encrypted")
            case let .failed(why):
                throw .temporarilyUnavailable(why)
            }
        }
        guard !isStarting() else { throw .temporarilyUnavailable(reason) }
        remember(.absent(reason))
        throw .unsupported(reason)
    }

    /// Throws unless the tool that decrypts the existing file can run.
    private func requireToolForFile() throws(SecretVaultError) {
        if let problem = try toolProblem() {
            throw .temporarilyUnavailable("\(fileURL.path) holds the secrets, but \(problem)")
        }
    }

    /// Why this system has no `systemd-creds` that encrypts for its user.
    private func toolProblem() throws(SecretVaultError) -> String? {
        guard FileManager.default.fileExists(atPath: systemdDirectoryURL.path) else {
            return "systemd is not running"
        }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            return "\(executableURL.path) is not installed"
        }
        guard let version = try version() else {
            return "\(executableURL.path) did not tell its version"
        }
        return version < Self.minimumVersion
            ? "systemd \(version) is older than \(Self.minimumVersion)"
            : nil
    }

    private func version() throws(SecretVaultError) -> Int? {
        if let version = known.version { return version }
        let output: Data
        do throws(SecretVaultError) {
            output = try run(
                ["--version"], input: Data(), isFirst: false, retryingFor: patience,
                failure: "systemd-creds could not tell its version"
            )
        } catch {
            switch error {
            case .accessDenied:
                return nil
            case .temporarilyUnavailable:
                throw error
            // It may run the next time.
            case let .failed(why), let .unsupported(why), let .lost(why), let .undecryptable(why):
                throw .temporarilyUnavailable(why)
            }
        }
        // "systemd 257 (257.13-1~deb13u1)"
        let words = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard words.first == "systemd", words.count > 1,
              let version = Int(words[1].prefix(while: \.isNumber)) else {
            return nil
        }
        Self.knownTools.withLock { $0[executableURL.path, default: Known()].version = version }
        return version
    }

    /// The socket of the service exists before any user can log in, but not at
    /// once. How long the computer has been running is the only answer that needs
    /// no other service: asking systemd whether it has finished takes D-Bus.
    static func computerIsStarting() -> Bool {
        var uptime = timespec()
        return clock_gettime(CLOCK_BOOTTIME, &uptime) == 0 && uptime.tv_sec < 180
    }

    // MARK: - systemd

    /// `isFirst` while there is no encrypted file.
    private func encrypt(
        _ secrets: Data,
        isFirst: Bool,
        retryingFor patience: Duration
    ) throws(SecretVaultError) -> Data {
        try run(
            ["--user", "--name=\(Self.credentialName)", "encrypt", "-", "-"],
            input: secrets,
            isFirst: isFirst,
            retryingFor: patience,
            failure: "systemd could not encrypt the secrets"
        )
    }

    private func decrypt(
        _ encrypted: Data,
        isFirst: Bool,
        retryingFor patience: Duration
    ) throws(SecretVaultError) -> Data {
        try run(
            ["--user", "--name=\(Self.credentialName)", "--newline=no", "decrypt", "-", "-"],
            input: encrypted,
            isFirst: isFirst,
            retryingFor: patience,
            // Not known to be lost: a change of Secure Boot can be undone.
            failure: "systemd could not decrypt \(fileURL.path), as after a change of the security chip or of Secure Boot"
        )
    }

    /// Runs `systemd-creds` and returns its output, trying again for `patience`
    /// while systemd is not ready. `failure` is the error of an answer that
    /// waiting does not change; the tool's own words are only classified, never
    /// repeated.
    private func run(
        _ arguments: [String],
        input: Data,
        isFirst: Bool,
        retryingFor patience: Duration,
        failure: String
    ) throws(SecretVaultError) -> Data {
        let start = ContinuousClock.now
        return try SecretVaultRetry.run(until: start.advanced(by: patience)) { () throws(SecretVaultError) in
            let outcome = SecretToolProcess.run(
                executableURL,
                arguments: arguments,
                environment: ["LC_ALL": "C"],
                input: input,
                until: start.advanced(by: max(patience, Self.shortestRun))
            )
            switch outcome {
            case let .exited(status, output, _) where status == 0:
                return .finished(output)
            case let .exited(status, _, diagnostics):
                func says(_ messages: [String]) -> Bool { messages.contains(where: diagnostics.contains) }
                if says(Self.lossMessages) {
                    throw .lost(
                        "\(fileURL.path) is damaged, or was encrypted by another user or on another computer"
                    )
                }
                if says(Self.permissionMessages) {
                    throw .accessDenied("systemd does not let this user use its credential service")
                }
                // A service that encrypted the existing file is waited for.
                if isFirst, says([Self.absenceMessage]), !isStarting() {
                    throw .unsupported("systemd does not offer its credential service")
                }
                if says(Self.startingMessages) {
                    return .notReady("the credential service of systemd does not answer")
                }
                throw .failed("\(failure) (exit status \(status))")
            case .interrupted:
                return .notReady("systemd-creds was interrupted")
            case .inputNotSent:
                // It may have answered for a part of the input only.
                return .notReady("systemd-creds did not get all of its input")
            case .timedOut:
                return .notReady("the credential service of systemd did not answer in time")
            case let .notStarted(errorCode):
                let reason = "systemd-creds could not be started (error \(errorCode))"
                switch errorCode {
                case EAGAIN, ENOMEM, EMFILE, ENFILE:
                    return .notReady(reason)
                case EACCES, EPERM:
                    throw .accessDenied(reason)
                default:
                    throw .failed(reason)
                }
            }
        }
    }

    /// How long a run that is not repeated may take.
    private static let shortestRun: Duration = .seconds(2)

    // MARK: - Missing keys

    /// The errors of the service for a file whose key it does not have: there
    /// is no key of the system (ENOENT), or the policy of the security chip no
    /// longer matches, as after a change of Secure Boot (EPERM). A service that
    /// is busy or out of memory, or a chip that is locked out, has others. So
    /// does any other failure of the chip (ENOTRECOVERABLE), which is left out
    /// because it may pass.
    private static let missingKeyErrors: Set<Int32> = [ENOENT, EPERM]

    private struct ServiceError: Decodable {
        let errno: Int32
    }

    /// The error with which the service refuses to decrypt `encrypted`, when it
    /// is one of a missing key. `systemd-creds` prints the same line for every
    /// error of the system, so the same request is made again with `varlinkctl`,
    /// which tells the number. Any doubt answers `nil`.
    private func missingKeyError(of encrypted: Data) -> Int32? {
        let request = [
            "name": Self.credentialName, "scope": "user",
            "blob": String(decoding: encrypted, as: UTF8.self).filter { !$0.isWhitespace }
        ]
        guard let input = try? JSONEncoder().encode(request) else { return nil }
        // On success the output is the secrets: it is dropped, and never logged.
        let outcome = SecretToolProcess.run(
            varlinkURL,
            arguments: [
                "call", "--json=short", "/run/systemd/io.systemd.Credentials",
                "io.systemd.Credentials.Decrypt", "-"
            ],
            environment: ["LC_ALL": "C"],
            input: input,
            until: ContinuousClock.now.advanced(by: max(patience, Self.shortestRun))
        )
        guard case let .exited(status, output, diagnostics) = outcome, status != 0,
              diagnostics.contains("io.systemd.System"),
              let reply = try? JSONDecoder().decode(ServiceError.self, from: output),
              Self.missingKeyErrors.contains(reply.errno) else { return nil }
        return reply.errno
    }

    // `systemd-creds` exits with 1 whatever happened, so its messages are the
    // only way to tell the causes apart. An unknown one counts as a failure, which
    // says nothing about the secrets: the service has a single message for every
    // error of the system, a missing key among them, and ``missingKeyError(of:)``
    // asks for more. The messages of root come from the tool itself.

    /// Only what systemd 257 says of a file it can no longer decrypt: damaged,
    /// encrypted with another key, or of another credential.
    private static let lossMessages = [
        "Bad credential format", "Encrypted file too short", "Decryption failed (incorrect key?)",
        "Name in credential doesn't match", "does not match filename",
        // The file is not Base64.
        "Failed to read encrypted credential data: Broken pipe",
        "Failed to read encrypted credential data: Invalid argument"
    ]
    private static let permissionMessages = [
        "Permission denied", "Operation not permitted",
        "PermissionDenied", "InteractiveAuthenticationRequired"
    ]
    /// The socket of the service is missing: shortly after the computer starts, or
    /// always. A socket somebody stopped is still there, and refuses.
    private static let absenceMessage = "Failed to connect to io.systemd.Credentials: No such file or directory"
    private static let startingMessages = [
        "Failed to connect to io.systemd.Credentials", "varlink call"
    ]
}
#endif
