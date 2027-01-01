import FeatureKit
import Foundation
import ToolCore

extension FeatureArguments {
    /// Merge request or issue IID; `number` is accepted as an alias.
    func requireIID() throws -> Int {
        if value("iid") == nil, value("number") != nil { return try requirePositiveInt("number") }
        return try requirePositiveInt("iid")
    }
}

extension FeatureToolParameter {
    static let project = FeatureToolParameter(
        "project", .string,
        "GitLab project as \"group/subgroup/name\" or numeric id. Defaults to the origin remote of the working directory when it points to the GitLab instance in use."
    )
}

extension FeatureToolSpec {
    /// A GitLab tool: adds the `project` and `confirm` parameters where they apply.
    init(
        _ name: String,
        _ summary: String,
        params: [FeatureToolParameter] = [],
        required: [String] = [],
        mutating: Bool = false,
        usesProject: Bool = true,
        confirmParam: Bool? = nil,
        outputCeiling: Int = 30_000,
        title: String,
        action: String,
        kind: ToolPresentationKind? = nil,
        target: [String] = []
    ) {
        let confirmNotice = " This tool changes state on GitLab: ZenCODE asks the user for approval before it "
            + "runs the call; pass confirm=true to perform the change. Without confirm=true it refuses and sends nothing."
        self.init(
            name: name,
            description: mutating ? summary + confirmNotice : summary,
            params: params + (usesProject ? [.project] : []) + (confirmParam ?? mutating ? [.confirm] : []),
            required: required,
            mutating: mutating,
            outputCeiling: outputCeiling,
            title: title,
            action: action,
            kind: kind ?? (mutating ? .other : .read),
            target: target
        )
    }
}

/// Everything a tool needs at run time; tests build it with a fake transport.
///
/// `project` is always the project of the working directory of the call, and
/// `binding` is the binding of exactly that project: no tool can address the
/// binding of another project.
struct GLRuntime: Sendable {
    let project: GitLabProjectIdentity
    let store: GitLabBindingStore
    let binding: GitLabBindingState
    let transport: any FeatureHTTPTransport
    let originURL: @Sendable () -> String?
    let environment: [String: String]

    static func live(_ context: FeatureContext) -> GLRuntime {
        let environment = context.environment
        let workingDirectory = context.workingDirectory
        let project = GitLabProjectIdentity(workingDirectory: workingDirectory)
        let store = GitLabBindingStore()
        return GLRuntime(
            project: project,
            store: store,
            binding: store.load(projectKey: project.key),
            transport: FeatureURLSessionTransport(),
            originURL: { FeatureProcessCapture.gitOriginURL(workingDirectory: workingDirectory, environment: environment) },
            environment: environment
        )
    }

    /// Instance and token for this project: binding, then environment, then
    /// unauthenticated. Throws when a stored binding is not valid.
    func credential() throws -> GitLabCredential {
        try GitLabCredentialResolver.resolve(binding: binding, project: project, environment: environment)
    }

    func client() throws -> GitLabClient {
        let credential = try credential()
        return GitLabClient(instance: credential.instance, token: credential.token, transport: transport)
    }

    func gitlabProject(_ args: FeatureArguments) throws -> GitLabProjectRef {
        try GitLabProjectResolver.resolve(
            explicit: args.string("project"), instance: try credential().instance, originURL: originURL
        )
    }

    /// Feature-level gate for state-changing calls: an explicit confirm=true
    /// first, then a token. Both are checked before any network access. The
    /// user's approval is the host's, asked through the tool's preflight.
    func authorizeMutation(tool: String, confirm: Bool?) throws {
        guard confirm == true else { throw GitLabToolsError.confirmationRequired(tool: tool) }
        guard try credential().token != nil else { throw GitLabToolsError.authenticationRequired(tool: tool) }
    }

    /// Removes every token this runtime could have used from `text`.
    func redact(_ text: String) -> String {
        var output = text
        var secrets: [String] = []
        if case let .valid(binding) = binding { secrets.append(binding.token) }
        for key in GitLabCredentialResolver.tokenEnvironmentKeys {
            if let value = environment[key]?.nilIfBlank { secrets.append(value) }
        }
        for secret in secrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "[redacted]")
        }
        return output
    }
}

protocol GitLabTool: FeatureSpecTool {
    func perform(_ args: FeatureArguments, _ runtime: GLRuntime) async throws -> String
}

extension GitLabTool {
    func run(_ input: FeatureArguments, context: FeatureContext) async throws -> String {
        try await execute(input, runtime: GLRuntime.live(context))
    }

    func execute(_ args: FeatureArguments, runtime: GLRuntime) async throws -> String {
        if Self.spec.mutating {
            try runtime.authorizeMutation(tool: Self.spec.name, confirm: args.bool("confirm"))
        }
        for key in Self.spec.required where args.value(key) == nil && !(key == "iid" && args.value("number") != nil) {
            throw FeatureArgumentError.missing(key)
        }
        let output: String
        do {
            output = try await perform(args, runtime)
        } catch let GitLabToolsError.api(status, message) {
            throw GitLabToolsError.api(status: status, message: runtime.redact(message))
        } catch let GitLabToolsError.transport(message) {
            throw GitLabToolsError.transport(runtime.redact(message))
        }
        return runtime.redact(FeatureText.clip(output, maxBytes: Self.spec.outputCeiling))
    }
}
