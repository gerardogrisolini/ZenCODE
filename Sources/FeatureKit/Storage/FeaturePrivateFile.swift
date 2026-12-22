import Foundation
import ToolCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The ZenCODE support directory: `ZENCODE_SUPPORT_DIRECTORY` when set,
/// otherwise `~/.zencode`.
public enum FeatureSupportDirectory {
    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let configured = environment["ZENCODE_SUPPORT_DIRECTORY"]?.nilIfBlank {
            let path = NSString(string: configured).expandingTildeInPath
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let home = environment["HOME"]?.nilIfBlank.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".zencode", isDirectory: true).standardizedFileURL
    }
}

/// Files that hold a secret: `0600`, created exclusively, flushed before use.
public enum FeaturePrivateFile {
    /// A failed step, with the `errno` it left.
    public struct Failure: Error, Sendable, Equatable {
        public enum Step: String, Sendable { case create, write, flush, store }

        public let step: Step
        public let code: Int32
    }

    /// Creates `url` (and its parents) as a `0700` directory.
    public static func createDirectory(_ url: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Writes `data` to a new file at `path`. A partial file is removed.
    public static func writeExclusively(_ data: Data, to path: String) throws(Failure) {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Failure(step: .create, code: errno) }
        let failure = writeAll(data, to: descriptor)
        _ = close(descriptor)
        if let failure {
            _ = unlink(path)
            throw failure
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Failure? {
        data.withUnsafeBytes { buffer -> Failure? in
            var offset = 0
            while let base = buffer.baseAddress, offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written >= 0 {
                    offset += written
                } else if errno != EINTR {
                    return Failure(step: .write, code: errno)
                }
            }
            guard fchmod(descriptor, 0o600) == 0, fsync(descriptor) == 0 else {
                return Failure(step: .flush, code: errno)
            }
            return nil
        }
    }

    /// Moves `source` over `destination` atomically.
    public static func move(_ source: URL, to destination: URL) throws(Failure) {
        guard rename(source.path, destination.path) == 0 else {
            throw Failure(step: .store, code: errno)
        }
    }

    /// Replaces `url` atomically through a private temporary file in the same
    /// `0700` directory.
    public static func replace(_ url: URL, with data: Data, fileManager: FileManager = .default) throws {
        let directory = url.deletingLastPathComponent()
        try createDirectory(directory, fileManager: fileManager)
        let temporaryURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try writeExclusively(data, to: temporaryURL.path)
            try move(temporaryURL, to: url)
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Removes `url`. Returns false when there was nothing to remove; throws
    /// only when the item is still there.
    @discardableResult
    public static func remove(_ url: URL, fileManager: FileManager = .default) throws -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            if fileManager.fileExists(atPath: url.path) { throw error }
        }
        return true
    }
}

/// File-backed API token store, the credential backend on every platform (macOS
/// included, so headless runs such as `/cron` jobs can read the token):
/// `<support dir>/<feature>/credentials/<percent-encoded account>.token`, with
/// `0600` permissions inside a `0700` directory.
public struct FeatureTokenFileStore: Sendable {
    /// Its message names the service and the path, never the token.
    public struct Failure: LocalizedError, Sendable, Equatable {
        public let errorDescription: String?
    }

    private let directoryURL: URL
    private let service: String

    /// - Parameters:
    ///   - feature: Directory of the feature below the support directory.
    ///   - service: Service name used in the error messages.
    public init(feature: String, service: String) {
        self.directoryURL = FeatureSupportDirectory.url()
            .appendingPathComponent(feature, isDirectory: true)
            .appendingPathComponent("credentials", isDirectory: true)
        self.service = service
    }

    /// Every character outside `[A-Za-z0-9]` is percent-encoded, so no
    /// separator, dot or traversal sequence can survive in the file name.
    private func fileURL(account: String) -> URL {
        let encoded = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return directoryURL.appendingPathComponent((encoded.isEmpty ? "%00" : encoded) + ".token", isDirectory: false)
    }

    /// The stored token, or nil when there is none.
    public func load(account: String) throws -> String? {
        let url = fileURL(account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw Failure(errorDescription: "Unable to read the \(service) API token file at \(url.path).")
        }
        guard let token = String(validating: data, as: UTF8.self)?.nilIfBlank else {
            throw Failure(errorDescription: "\(service) API token file at \(url.path) is empty or not valid UTF-8 text.")
        }
        return token
    }

    public func save(_ token: String, account: String) throws {
        let url = fileURL(account: account)
        do {
            try FeaturePrivateFile.replace(url, with: Data(token.utf8))
        } catch let failure as FeaturePrivateFile.Failure {
            throw Failure(
                errorDescription: "Unable to \(failure.step.rawValue) the \(service) API token file at \(url.path) (errno \(failure.code))."
            )
        }
    }

    public func remove(account: String) throws {
        let url = fileURL(account: account)
        do {
            try FeaturePrivateFile.remove(url)
        } catch {
            throw Failure(errorDescription: "Unable to remove the \(service) API token file at \(url.path).")
        }
    }
}
