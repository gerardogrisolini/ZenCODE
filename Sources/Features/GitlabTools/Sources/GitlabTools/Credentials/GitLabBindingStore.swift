import Foundation
import ToolCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Non-secret half of a project binding, stored as `config.json`. The token
/// is never part of it.
struct GitLabBindingConfiguration: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = GitLabBindingConfiguration.currentSchemaVersion
    /// Normalized base URL of the instance this project is bound to.
    var baseURL: String
    /// Username verified through `GET /user` when the binding was saved.
    var username: String
    /// Informative: project name and working directory at save time.
    var projectName: String
    var workingDirectory: String
    /// ISO 8601 timestamp of the save.
    var savedAt: String
}

/// A complete, valid binding: the saved instance and its token.
struct GitLabBinding: Sendable {
    let configuration: GitLabBindingConfiguration
    let instance: GitLabInstance
    let token: String
}

enum GitLabBindingState: Sendable {
    /// The project has no binding.
    case none
    case valid(GitLabBinding)
    /// Something is stored but it is not a usable binding (for example a
    /// token without a saved instance URL). It is never used.
    case invalid(String)
}

/// Per-project GitLab login store:
/// `<support dir>/gitlab/projects/<project key>/config.json` (instance URL,
/// username, project name, working directory, date) and `…/token` (the
/// personal access token alone). Directories are `0700`, files `0600`.
///
/// A binding is the pair of both files: the instance URL is persisted with
/// the token and a token without a valid saved URL is not a binding.
struct GitLabBindingStore: Sendable {
    static let configurationFileName = "config.json"
    static let tokenFileName = "token"

    let rootURL: URL

    init(rootURL: URL? = nil) {
        self.rootURL = (rootURL ?? Self.defaultRootURL()).standardizedFileURL
    }

    static func defaultRootURL(fileManager: FileManager = .default) -> URL {
        GitLabFeatureStorageDirectory
            .supportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("gitlab", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    func directoryURL(projectKey: String) throws -> URL {
        guard !projectKey.isEmpty, projectKey != ".", projectKey != "..",
              !projectKey.contains("/"), !projectKey.contains("\\"), !projectKey.contains("\0") else {
            throw GitLabToolsError.invalidConfiguration("The project key is not a valid directory name.")
        }
        return rootURL.appendingPathComponent(projectKey, isDirectory: true)
    }

    func configurationURL(projectKey: String) throws -> URL {
        try directoryURL(projectKey: projectKey).appendingPathComponent(Self.configurationFileName, isDirectory: false)
    }

    func tokenURL(projectKey: String) throws -> URL {
        try directoryURL(projectKey: projectKey).appendingPathComponent(Self.tokenFileName, isDirectory: false)
    }

    /// Loads the binding of exactly this project key.
    func load(projectKey: String, fileManager: FileManager = .default) -> GitLabBindingState {
        guard let configurationURL = try? configurationURL(projectKey: projectKey),
              let tokenURL = try? tokenURL(projectKey: projectKey) else {
            return .invalid("the project key is not a valid directory name.")
        }
        let hasConfiguration = fileManager.fileExists(atPath: configurationURL.path)
        let hasToken = fileManager.fileExists(atPath: tokenURL.path)
        guard hasConfiguration || hasToken else { return .none }
        guard hasConfiguration else {
            return .invalid("a token is stored without the instance URL (config.json is missing).")
        }
        guard let data = fileManager.contents(atPath: configurationURL.path),
              let configuration = try? JSONDecoder().decode(GitLabBindingConfiguration.self, from: data) else {
            return .invalid("config.json is unreadable or not valid.")
        }
        guard let instance = try? GitLabInstance.parse(configuration.baseURL), instance.baseURL == configuration.baseURL else {
            return .invalid("config.json does not contain a valid, normalized instance URL.")
        }
        guard hasToken else { return .invalid("the instance URL is stored without a token.") }
        guard let tokenData = fileManager.contents(atPath: tokenURL.path),
              let token = String(validating: tokenData, as: UTF8.self)?.nilIfBlank else {
            return .invalid("the token file is empty or unreadable.")
        }
        return .valid(GitLabBinding(configuration: configuration, instance: instance, token: token))
    }

    /// Saves instance URL and token together for one project. Both files are
    /// written into a private staging directory which then replaces the
    /// project directory, so an old token can never end up next to a new
    /// instance URL.
    @discardableResult
    func save(
        instance: GitLabInstance,
        username: String,
        token: String,
        project: GitLabProjectIdentity,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> GitLabBindingConfiguration {
        guard let token = token.nilIfBlank else {
            throw GitLabToolsError.invalidConfiguration("Refusing to store an empty GitLab token.")
        }
        let finalURL = try directoryURL(projectKey: project.key)
        try createPrivateDirectory(rootURL.deletingLastPathComponent(), fileManager: fileManager)
        try createPrivateDirectory(rootURL, fileManager: fileManager)

        let configuration = GitLabBindingConfiguration(
            baseURL: instance.baseURL,
            username: username,
            projectName: project.name,
            workingDirectory: project.workingDirectory.path,
            savedAt: ISO8601DateFormatter().string(from: now)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let configurationData = try encoder.encode(configuration)

        let stagingURL = rootURL.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: true)
        do {
            try createPrivateDirectory(stagingURL, fileManager: fileManager)
            try Self.writeExclusively(
                configurationData, to: stagingURL.appendingPathComponent(Self.configurationFileName).path
            )
            try Self.writeExclusively(Data(token.utf8), to: stagingURL.appendingPathComponent(Self.tokenFileName).path)
            if fileManager.fileExists(atPath: finalURL.path) {
                try fileManager.removeItem(at: finalURL)
            }
            guard rename(stagingURL.path, finalURL.path) == 0 else {
                throw GitLabToolsError.invalidConfiguration(
                    "Unable to store the GitLab binding at \(finalURL.path) (errno \(errno))."
                )
            }
        } catch {
            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
        return configuration
    }

    /// Removes the binding of exactly this project. Returns false when there
    /// was nothing to remove.
    @discardableResult
    func clear(projectKey: String, fileManager: FileManager = .default) throws -> Bool {
        let url = try directoryURL(projectKey: projectKey)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        do {
            try fileManager.removeItem(at: url)
        } catch {
            if fileManager.fileExists(atPath: url.path) {
                throw GitLabToolsError.invalidConfiguration("Unable to remove the GitLab binding at \(url.path).")
            }
        }
        return true
    }

    private func createPrivateDirectory(_ url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private static func writeExclusively(_ data: Data, to path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw GitLabToolsError.invalidConfiguration("Unable to create \(path) (errno \(errno)).")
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
                    throw GitLabToolsError.invalidConfiguration("Unable to write \(path) (errno \(errno)).")
                }
                offset += written
            }
        }
        guard fchmod(descriptor, 0o600) == 0, fsync(descriptor) == 0 else {
            throw GitLabToolsError.invalidConfiguration("Unable to flush \(path) (errno \(errno)).")
        }
        succeeded = true
    }
}
