import FeatureKit
import Foundation
import ToolCore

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

    static func defaultRootURL() -> URL {
        FeatureSupportDirectory.url()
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
        try FeaturePrivateFile.createDirectory(rootURL.deletingLastPathComponent(), fileManager: fileManager)
        try FeaturePrivateFile.createDirectory(rootURL, fileManager: fileManager)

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
            try FeaturePrivateFile.createDirectory(stagingURL, fileManager: fileManager)
            for (name, data) in [(Self.configurationFileName, configurationData), (Self.tokenFileName, Data(token.utf8))] {
                try FeaturePrivateFile.writeExclusively(data, to: stagingURL.appendingPathComponent(name).path)
            }
            if fileManager.fileExists(atPath: finalURL.path) {
                try fileManager.removeItem(at: finalURL)
            }
            try FeaturePrivateFile.move(stagingURL, to: finalURL)
        } catch let failure as FeaturePrivateFile.Failure {
            try? fileManager.removeItem(at: stagingURL)
            throw GitLabToolsError.invalidConfiguration(
                "Unable to \(failure.step.rawValue) the GitLab binding at \(finalURL.path) (errno \(failure.code))."
            )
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
        do {
            return try FeaturePrivateFile.remove(url, fileManager: fileManager)
        } catch {
            throw GitLabToolsError.invalidConfiguration("Unable to remove the GitLab binding at \(url.path).")
        }
    }
}
