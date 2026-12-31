//
//  KeychainSecretVault.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Darwin
import Foundation
import Security
import Synchronization

/// The secrets of a support directory as one generic password of one keychain.
/// A single item means a single request for the password when the item does not
/// know the program that asks: after an update of a `zen` with an ad hoc
/// signature, which is another program to macOS every time. With the certificate
/// of `Scripts/install.sh` every version is the same program, and an update asks
/// for nothing.
///
/// The keychain is always named explicitly. A process started by cron does not
/// have the login keychain in its search list, and a search there answers "not
/// found" for an item that exists. For the same reason these functions use the
/// deprecated `SecKeychain` calls: the current API can neither open a keychain
/// file, nor tell whether it is locked, nor forbid the windows of one.
struct KeychainSecretVault: SecretVault {
    static let service = "com.zencode.settings-secrets"
    /// The name macOS shows when it asks for the password.
    static let label = "ZenCODE"

    let supportDirectoryURL: URL
    let keychainURL: URL
    let interaction: SecretVaultInteraction
    let patience: Duration

    init(
        supportDirectoryURL: URL,
        keychainURL: URL,
        interaction: SecretVaultInteraction,
        patience: Duration = SecretVaultRetry.defaultPatience
    ) {
        self.supportDirectoryURL = supportDirectoryURL
        self.keychainURL = keychainURL
        self.interaction = interaction
        self.patience = patience
    }

    static func loginKeychainURL() -> URL {
        UserHomeDirectory.current()
            .appendingPathComponent("Library/Keychains/login.keychain-db", isDirectory: false)
    }

    func read() throws(SecretVaultError) -> SecretVaultContents {
        try withKeychain { keychain, account throws(SecretVaultError) -> SecretVaultRetry.Attempt<SecretVaultContents> in
            var query = Self.query(for: account, in: keychain)
            query[kSecReturnData] = true
            var result: CFTypeRef?
            let status = Self.confirmingAbsence { SecItemCopyMatching(query as CFDictionary, &result) }
            switch status {
            case errSecSuccess:
                guard let secrets = result as? Data else {
                    throw .failed("the item \"\(Self.label)\" of the keychain holds no data")
                }
                return .finished(.secrets(secrets))
            case errSecItemNotFound:
                return .finished(.missing)
            default:
                return try refusal(status, of: keychain)
            }
        }
    }

    /// Updates the item in place, so that a reader never finds it absent and
    /// its list of trusted programs is kept; adds it the first time only.
    func write(_ secrets: Data) throws(SecretVaultError) {
        try withKeychain { keychain, account throws(SecretVaultError) -> SecretVaultRetry.Attempt<Void> in
            let query = Self.query(for: account, in: keychain)
            let newData = [kSecValueData: secrets] as CFDictionary
            var status = Self.confirmingAbsence { SecItemUpdate(query as CFDictionary, newData) }
            if status == errSecItemNotFound {
                status = Self.add(secrets, account: account, to: keychain)
                if status == errSecDuplicateItem {
                    status = Self.confirmingAbsence { SecItemUpdate(query as CFDictionary, newData) }
                }
            }
            guard status == errSecSuccess else {
                return try refusal(status, of: keychain)
            }
            // When the named keychain is gone, macOS adds the item to the
            // default one and reports success. Only the attributes are read
            // back: the data could need the password again.
            let stored = Self.confirmingAbsence { SecItemCopyMatching(query as CFDictionary, nil) }
            guard stored == errSecSuccess else {
                throw .failed("macOS did not store the secrets in \(keychainURL.path)")
            }
            return .finished(())
        }
    }

    func remove() throws(SecretVaultError) {
        try withKeychain { keychain, account throws(SecretVaultError) -> SecretVaultRetry.Attempt<Void> in
            let query = Self.query(for: account, in: keychain)
            let status = Self.confirmingAbsence { SecItemDelete(query as CFDictionary) }
            guard status == errSecSuccess || status == errSecItemNotFound else {
                return try refusal(status, of: keychain)
            }
            return .finished(())
        }
    }

    /// Every write to a keychain changes its file.
    func revision() -> SecretVaultRevision {
        SecretVaultRevision(ofFileAt: keychainURL)
    }

    // MARK: - Items

    /// The status of `call`, repeated before "not found" is believed. While
    /// another process writes to the keychain, a search now and then misses an
    /// item that is there (3 in 1,000 under constant writing) and finds it when
    /// asked again. Believing the first answer would lose every login.
    private static func confirmingAbsence(_ call: () -> OSStatus) -> OSStatus {
        for pause in [0, 1_000, 5_000, 20_000] as [useconds_t] {
            usleep(pause)
            let status = call()
            guard status == errSecItemNotFound else { return status }
        }
        return errSecItemNotFound
    }

    private static func query(for account: String, in keychain: SecKeychain) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecMatchSearchList: [keychain]
        ]
    }

    @diagnose(DeprecatedDeclaration, as: ignored, reason: "The item must go to this keychain")
    private static func add(_ secrets: Data, account: String, to keychain: SecKeychain) -> OSStatus {
        SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrLabel: label,
            kSecUseKeychain: keychain,
            kSecValueData: secrets
        ] as CFDictionary, nil)
    }

    /// The item of a support directory carries its real path, so that two
    /// spellings of one directory share an item and two directories never do.
    private func account() throws(SecretVaultError) -> String {
        guard let path = realpath(supportDirectoryURL.path, nil) else {
            throw .failed("the support directory \(supportDirectoryURL.path) cannot be resolved")
        }
        defer { free(path) }
        return String(cString: path)
    }

    // MARK: - Keychain

    /// Whether keychain calls may open a window is one flag of the whole
    /// process, so the vaults of a process take turns. Who may open one keeps its
    /// turn while the user has not answered, for as long as that takes.
    static let turn = Mutex<Void>(())

    private func withKeychain<Value: Sendable>(
        _ operation: (SecKeychain, String) throws(SecretVaultError) -> SecretVaultRetry.Attempt<Value>
    ) throws(SecretVaultError) -> Value {
        let account = try account()
        let deadline = ContinuousClock.now.advanced(by: patience)
        return try SecretVaultRetry.run(until: deadline) { () throws(SecretVaultError) in
            try takingTurn { () throws(SecretVaultError) in
                try withInteractionApplied { () throws(SecretVaultError) in
                    try operation(openKeychain(), account)
                }
            }
        }
    }

    /// Runs `operation` when it is the turn of this vault. One that may not open
    /// a window does not wait for the answer to the window of another, since its
    /// caller usually holds the manifest lock: a turn that is taken is a keychain
    /// that is not ready.
    private func takingTurn<Value: Sendable>(
        _ operation: () throws(SecretVaultError) -> SecretVaultRetry.Attempt<Value>
    ) throws(SecretVaultError) -> SecretVaultRetry.Attempt<Value> {
        switch interaction {
        case .allowed:
            return try Self.turn.withLock { _ throws(SecretVaultError) in try operation() }
        case .forbidden:
            return try Self.turn.withLockIfAvailable { _ throws(SecretVaultError) in try operation() }
                ?? .notReady("ZenCODE is already waiting for an answer about the keychain")
        }
    }

    @diagnose(DeprecatedDeclaration, as: ignored, reason: "Nothing else keeps a file keychain from opening windows")
    private func withInteractionApplied<Value: Sendable>(
        _ operation: () throws(SecretVaultError) -> Value
    ) throws(SecretVaultError) -> Value {
        guard interaction == .forbidden else {
            return try operation()
        }
        var previous = DarwinBoolean(true)
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw .failed("macOS does not let ZenCODE forbid the windows of the keychain")
        }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try operation()
    }

    /// Opening succeeds for a file that does not exist, and adding an item to
    /// it writes to the default keychain instead: asking for the state is what
    /// tells whether the keychain is there.
    @diagnose(DeprecatedDeclaration, as: ignored, reason: "The keychain must be named explicitly")
    private func openKeychain() throws(SecretVaultError) -> SecKeychain {
        var keychain: SecKeychain?
        var status = SecKeychainOpen(keychainURL.path, &keychain)
        var state = SecKeychainStatus()
        if status == errSecSuccess {
            status = SecKeychainGetStatus(keychain, &state)
        }
        if status == errSecNoSuchKeychain {
            throw .temporarilyUnavailable("there is no keychain at \(keychainURL.path)")
        }
        guard status == errSecSuccess, let keychain else {
            throw .failed("the keychain \(keychainURL.path) cannot be opened (\(status))")
        }
        return keychain
    }

    @diagnose(DeprecatedDeclaration, as: ignored, reason: "Only the keychain itself knows whether it is locked")
    private static func isLocked(_ keychain: SecKeychain) -> Bool {
        var state = SecKeychainStatus()
        return SecKeychainGetStatus(keychain, &state) == errSecSuccess
            && state & SecKeychainStatus(kSecUnlockStateStatus) == 0
    }

    /// What a status other than success means. macOS answers alike for a
    /// locked keychain and for an item that does not trust this program.
    private func refusal<Value: Sendable>(
        _ status: OSStatus,
        of keychain: SecKeychain
    ) throws(SecretVaultError) -> SecretVaultRetry.Attempt<Value> {
        switch status {
        case errSecNotAvailable, errSecServiceNotAvailable:
            return .notReady("the keychain service does not answer (\(status))")
        case errSecInvalidRecord, errSecDuplicateItem:
            // Seen only while another process writes the item without the lock.
            return .notReady("the item \"\(Self.label)\" of the keychain is being changed (\(status))")
        case errSecUserCanceled:
            throw .accessDenied("the request of the keychain was cancelled")
        case errSecAuthFailed, errSecInteractionNotAllowed, errSecInteractionRequired,
             errSecNoAccessForItem, errSecInvalidOwnerEdit:
            if Self.isLocked(keychain) {
                throw .temporarilyUnavailable("the keychain \(keychainURL.path) is locked")
            }
            throw .accessDenied(
                "the item \"\(Self.label)\" of the keychain does not trust this copy of ZenCODE (\(status))"
            )
        default:
            throw .failed("the keychain answered with status \(status)")
        }
    }
}
#endif
