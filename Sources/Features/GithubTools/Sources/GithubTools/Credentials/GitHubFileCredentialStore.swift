import Foundation
import ToolCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// File-backed GitHub token store, the credential backend on every platform
/// (macOS included, so headless runs such as `/cron` jobs can read the token).
/// Tokens live in
/// `<support dir>/github/credentials/<percent-encoded account>.token`
/// with `0600` permissions inside a `0700` directory.
struct GitHubFileCredentialStore: Sendable {
    private let directoryURL: URL

    init(directoryURL: URL? = nil) {
        self.directoryURL = (directoryURL ?? Self.defaultDirectoryURL()).standardizedFileURL
    }

    static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL {
        GitHubFeatureStorageDirectory
            .supportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("github", isDirectory: true)
            .appendingPathComponent("credentials", isDirectory: true)
    }

    /// Derives a filesystem-safe file name: every character outside
    /// `[A-Za-z0-9]` is percent-encoded, so no separator, dot or traversal
    /// sequence can survive.
    static func fileName(forAccount account: String) -> String {
        let encoded = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return (encoded.isEmpty ? "%00" : encoded) + ".token"
    }

    func fileURL(account: String) -> URL {
        directoryURL.appendingPathComponent(Self.fileName(forAccount: account), isDirectory: false)
    }

    func load(account: String, fileManager: FileManager = .default) throws -> String {
        let url = fileURL(account: account)
        guard fileManager.fileExists(atPath: url.path) else { throw GitHubToolsError.missingCredentials }
        guard let data = fileManager.contents(atPath: url.path) else {
            throw GitHubToolsError.invalidConfiguration("Unable to read the GitHub API token file at \(url.path).")
        }
        guard let token = String(validating: data, as: UTF8.self)?.nilIfBlank else {
            throw GitHubToolsError.invalidConfiguration(
                "GitHub API token file at \(url.path) is empty or not valid UTF-8 text."
            )
        }
        return token
    }

    func save(_ apiToken: String, account: String, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)

        let finalURL = fileURL(account: account)
        let temporaryURL = directoryURL.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try Self.writeExclusively(Data(apiToken.utf8), to: temporaryURL.path)
            guard rename(temporaryURL.path, finalURL.path) == 0 else {
                throw GitHubToolsError.invalidConfiguration(
                    "Unable to store the GitHub API token at \(finalURL.path) (errno \(errno))."
                )
            }
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: finalURL.path)
    }

    func remove(account: String, fileManager: FileManager = .default) throws {
        let url = fileURL(account: account)
        guard fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            if fileManager.fileExists(atPath: url.path) {
                throw GitHubToolsError.invalidConfiguration("Unable to remove the GitHub API token file at \(url.path).")
            }
        }
    }

    private static func writeExclusively(_ data: Data, to path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw GitHubToolsError.invalidConfiguration(
                "Unable to create the GitHub API token file at \(path) (errno \(errno))."
            )
        }
        var succeeded = false
        defer {
            _ = close(descriptor)
            if !succeeded {
                _ = unlink(path)
            }
        }
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw GitHubToolsError.invalidConfiguration(
                        "Unable to write the GitHub API token file at \(path) (errno \(errno))."
                    )
                }
                offset += written
            }
        }
        guard fsync(descriptor) == 0 else {
            throw GitHubToolsError.invalidConfiguration(
                "Unable to flush the GitHub API token file at \(path) (errno \(errno))."
            )
        }
        succeeded = true
    }
}

/// Facade over the file-backed store for the single github.com account.
enum GitHubCredentialStore {
    static let account = "github.com"

    static func load() throws -> String {
        try GitHubFileCredentialStore().load(account: account)
    }

    static func save(_ token: String) throws {
        try GitHubFileCredentialStore().save(token, account: account)
    }

    static func remove() throws {
        try GitHubFileCredentialStore().remove(account: account)
    }
}
