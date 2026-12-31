//
//  SecretVault.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  Where ZenCODE keeps the secrets of one support directory outside its
//  plain-text files: the login keychain on macOS, a file only systemd can
//  decrypt for this user on Linux. The caller decides what the bytes mean.
//

import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The secrets of one support directory, stored as a single block of data.
///
/// Every call is synchronous and may wait, so callers never run it on the main
/// actor of an app. Nothing here ever falls back to plain text: whatever
/// prevents an answer is thrown, and ``SecretVaultError/unsupported(_:)`` is the
/// only error that allows a caller to keep the secrets where they are today.
///
/// Who writes or removes must hold the lock of `SensitiveManifestCoordination`
/// for the support directory. Two processes that write at once without it never
/// mix their blocks, but one of them can fail. Reading needs no lock.
package protocol SecretVault: Sendable {
    /// The stored secrets, or ``SecretVaultContents/missing`` when the store
    /// answered that it holds none. Not being able to read them always throws.
    func read() throws(SecretVaultError) -> SecretVaultContents

    /// Replaces the stored secrets. A concurrent reader sees the previous block
    /// or the new one, never a part of either.
    func write(_ secrets: Data) throws(SecretVaultError)

    /// Deletes the stored secrets; succeeds when there are none.
    func remove() throws(SecretVaultError)

    /// Tells a caller that keeps the secrets in memory when to read them again,
    /// after a change of any process, without reading them and without asking
    /// the user. Take it before ``read()``: a change in between then costs one
    /// more read instead of leaving old secrets in use.
    func revision() -> SecretVaultRevision
}

/// The state of a store at one moment, to be compared with an earlier one.
/// Equal values mean the same secrets. Different ones may still hold the same:
/// on macOS other programs change the keychain too.
package struct SecretVaultRevision: Equatable, Sendable {
    private enum State: Equatable {
        case absent
        case file(number: Int, size: Int, modified: Date)
        /// Unlike any other, so that a doubt means reading again.
        case unknown(UUID)
    }

    private let state: State

    /// A store that is one file, replaced or modified by every write.
    init(ofFileAt url: URL) {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let number = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else {
                state = .unknown(UUID())
                return
            }
            state = .file(number: number.intValue, size: size.intValue, modified: modified)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            state = .absent
        } catch {
            state = .unknown(UUID())
        }
    }

    /// A store that holds nothing.
    static let empty = SecretVaultRevision(state: .absent)

    private init(state: State) {
        self.state = state
    }
}

/// What a vault that answered holds. It is not an optional, so that `try?`
/// cannot turn a failed read into "no secrets".
package enum SecretVaultContents: Equatable, Sendable {
    case missing
    case secrets(Data)
}

/// Why a vault did not do what it was asked. The reasons name paths, versions,
/// and status codes only, never the secrets or the output of a tool.
package enum SecretVaultError: LocalizedError, Equatable {
    /// This system has no store ZenCODE can use, and none was used before in
    /// this support directory.
    case unsupported(String)
    /// The store exists but cannot answer now: it is still starting, or it is
    /// locked. The secrets may well be there.
    case temporarilyUnavailable(String)
    /// The store refused this program, or the user did.
    case accessDenied(String)
    /// The secrets are there and nobody can read them any more: they are damaged,
    /// or the key they need is another one. Only an answer known to mean this
    /// ends here, since a user may be asked to give the secrets up for it.
    case lost(String)
    /// The secrets are there, and the keys this computer has now do not decrypt
    /// them: the key of the system is missing, or the security chip refuses, as
    /// after a change of Secure Boot. Putting that back makes them readable
    /// again, so a user who is asked to give them up is told that first.
    case undecryptable(String)
    /// The store answered and the operation failed, for a reason that says
    /// nothing about the secrets.
    case failed(String)

    package var errorDescription: String? {
        switch self {
        case let .unsupported(reason):
            return "This system has no secret store ZenCODE can use: \(reason)."
        case let .temporarilyUnavailable(reason):
            return "The secret store is not available now: \(reason)."
        case let .accessDenied(reason):
            return "Access to the secret store was denied: \(reason)."
        case let .undecryptable(reason):
            return "The secret store cannot decrypt them: \(reason)."
        case let .lost(reason), let .failed(reason):
            return "The secret store could not complete the operation: \(reason)."
        }
    }
}

/// Whether a vault may ask the user for something, such as the password of the
/// keychain, and wait for the answer.
package enum SecretVaultInteraction: Sendable {
    case allowed
    /// For runs nobody watches: what would need an answer throws at once.
    case forbidden
}

/// The secret store of the operating system.
package enum SystemSecretVault {
    /// The vault of `supportDirectoryURL`. Each support directory has its own
    /// secrets. `interaction` has no default, because a run without an operator
    /// that forgets to forbid it can wait for a window forever.
    ///
    /// In a test process the vault is always unsupported: tests that need one
    /// inject their own, and none can reach the user's.
    package static func vault(
        supportDirectoryURL: URL,
        interaction: SecretVaultInteraction
    ) -> any SecretVault {
        guard !isTestProcess else {
            return UnsupportedSecretVault(reason: "test processes never use the store of the user")
        }
        #if os(macOS)
        return KeychainSecretVault(
            supportDirectoryURL: supportDirectoryURL,
            keychainURL: KeychainSecretVault.loginKeychainURL(),
            interaction: interaction
        )
        #elseif canImport(Glibc)
        return SystemdSecretVault(supportDirectoryURL: supportDirectoryURL)
        #else
        return UnsupportedSecretVault(reason: "there is none for this platform")
        #endif
    }

    /// Whether tests run in this process: a library that runs them is loaded, or
    /// the program is one of those that do.
    ///
    /// The arguments and the environment, which `AppStorageDirectory` looks at
    /// too, do not count. Whoever starts `zen` chooses them, and here a prompt
    /// that names a test bundle, or a variable a test left behind, would make the
    /// caller write plain text.
    private static var isTestProcess: Bool {
        // The entry point every version of Swift Testing exports.
        if dlsym(dlopen(nil, RTLD_NOW), "swt_abiv0_getEntryPoint") != nil { return true }
        #if canImport(ObjectiveC)
        if NSClassFromString("XCTestCase") != nil { return true }
        #endif
        let program = programURL?.path ?? ""
        return program.contains(".xctest") || program.hasSuffix("-test-runner")
            || ["xctest", "swiftpm-testing-helper", "swiftpm-xctest-helper"].contains((program as NSString).lastPathComponent)
    }

    /// The program of this process as the kernel knows it: its name in the
    /// arguments can be anything.
    private static var programURL: URL? {
        #if canImport(Darwin)
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(getpid(), &path, UInt32(path.count)) > 0 else { return nil }
        return path.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil) }
        }
        #else
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe"))
            .map { URL(fileURLWithPath: $0) }
        #endif
    }
}

/// The vault of a system without a store: it holds nothing and accepts nothing.
struct UnsupportedSecretVault: SecretVault {
    let reason: String

    func read() throws(SecretVaultError) -> SecretVaultContents {
        throw .unsupported(reason)
    }

    func write(_ secrets: Data) throws(SecretVaultError) {
        throw .unsupported(reason)
    }

    func remove() throws(SecretVaultError) {}

    func revision() -> SecretVaultRevision {
        .empty
    }
}

/// Repeats what a store was not ready for, for a limited time.
enum SecretVaultRetry {
    /// How long a vault keeps trying before it gives up. The caller usually
    /// holds the manifest lock meanwhile, so it stays short.
    static let defaultPatience: Duration = .seconds(10)

    enum Attempt<Value: Sendable>: Sendable {
        case finished(Value)
        case notReady(String)
    }

    /// Runs `attempt` until it finishes, throws, or `deadline` is reached; the
    /// last reason it was not ready then becomes the error.
    static func run<Value: Sendable>(
        until deadline: ContinuousClock.Instant,
        _ attempt: () throws(SecretVaultError) -> Attempt<Value>
    ) throws(SecretVaultError) -> Value {
        var pause = 0.05
        while true {
            switch try attempt() {
            case let .finished(value):
                return value
            case let .notReady(reason):
                guard ContinuousClock.now.advanced(by: .seconds(pause)) < deadline else {
                    throw .temporarilyUnavailable(reason)
                }
                Thread.sleep(forTimeInterval: pause)
                pause = min(pause * 2, 0.5)
            }
        }
    }
}
