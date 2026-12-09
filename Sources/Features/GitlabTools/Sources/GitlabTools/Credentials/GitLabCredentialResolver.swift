import Foundation
import ToolCore

/// Where the credential in use came from. Only this label is ever shown.
enum GitLabCredentialSource: Sendable, Equatable {
    case projectBinding
    case environment(String)
    case none

    var label: String {
        switch self {
        case .projectBinding: return "project binding (gitlab.setup)"
        case let .environment(name): return "environment variable \(name)"
        case .none: return "none (unauthenticated)"
        }
    }
}

/// A resolved token. Its description is redacted so it cannot leak through
/// string interpolation or debug output.
struct GitLabToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    let source: GitLabCredentialSource

    var description: String { "<redacted GitLab token from \(source.label)>" }
    var debugDescription: String { description }
}

/// The instance to talk to and, when available, the token for it. Instance
/// and token always come from the same source.
struct GitLabCredential: Sendable, Equatable {
    let instance: GitLabInstance
    let token: GitLabToken?
    let source: GitLabCredentialSource
    /// Username saved with a project binding.
    let username: String?
}

/// Resolution order:
/// 1. the binding of the current project (saved instance URL + token); when
///    it exists, neither the environment nor the git remote can change the
///    instance;
/// 2. the environment: `ZENCODE_GITLAB_URL` (default `https://gitlab.com`)
///    with `ZENCODE_GITLAB_TOKEN` or `GITLAB_TOKEN`;
/// 3. no credential: public, read-only calls on `ZENCODE_GITLAB_URL` or
///    gitlab.com.
/// There is no `git credential fill` fallback.
enum GitLabCredentialResolver {
    static let urlEnvironmentKey = "ZENCODE_GITLAB_URL"
    static let tokenEnvironmentKeys = ["ZENCODE_GITLAB_TOKEN", "GITLAB_TOKEN"]

    static func environmentInstance(_ environment: [String: String]) throws -> GitLabInstance {
        guard let raw = environment[urlEnvironmentKey]?.nilIfBlank else { return .gitlabCom }
        do {
            return try GitLabInstance.parse(raw)
        } catch {
            throw GitLabToolsError.invalidConfiguration(
                "\(urlEnvironmentKey) is not usable. \(error.localizedDescription)"
            )
        }
    }

    static func environmentToken(_ environment: [String: String]) -> GitLabToken? {
        for key in tokenEnvironmentKeys {
            if let value = environment[key]?.nilIfBlank {
                return GitLabToken(value: value, source: .environment(key))
            }
        }
        return nil
    }

    static func resolve(
        binding: GitLabBindingState,
        project: GitLabProjectIdentity,
        environment: [String: String]
    ) throws -> GitLabCredential {
        switch binding {
        case let .valid(binding):
            return GitLabCredential(
                instance: binding.instance,
                token: GitLabToken(value: binding.token, source: .projectBinding),
                source: .projectBinding,
                username: binding.configuration.username.nilIfBlank
            )
        case let .invalid(reason):
            // Never fall through to another instance or token silently.
            throw GitLabToolsError.invalidConfiguration(
                "The GitLab binding of project \"\(project.name)\" is not valid: \(reason) "
                    + "Run gitlab.setup to bind the project again, or gitlab.setup with action=clear to remove it."
            )
        case .none:
            let instance = try environmentInstance(environment)
            if let token = environmentToken(environment) {
                return GitLabCredential(instance: instance, token: token, source: token.source, username: nil)
            }
            return GitLabCredential(instance: instance, token: nil, source: .none, username: nil)
        }
    }
}
