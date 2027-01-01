import FeatureKit
import Foundation
import ToolCore

extension FeatureToolParameter {
    static let repo = FeatureToolParameter("repo", .string, "Repository as \"owner/name\". Defaults to the origin remote of the working directory.")
}

extension FeatureToolSpec {
    /// A GitHub tool: adds the `repo` and `confirm` parameters where they apply.
    init(
        _ name: String,
        _ summary: String,
        params: [FeatureToolParameter] = [],
        required: [String] = [],
        mutating: Bool = false,
        usesRepo: Bool = true,
        confirmParam: Bool? = nil,
        outputCeiling: Int = 30_000,
        title: String,
        action: String,
        kind: ToolPresentationKind? = nil,
        target: [String] = []
    ) {
        let confirmNotice = " This tool changes state on GitHub: ZenCODE asks the user for approval before it "
            + "runs the call; pass confirm=true to perform the change. Without confirm=true it refuses and sends nothing."
        self.init(
            name: name,
            description: mutating ? summary + confirmNotice : summary,
            params: params + (usesRepo ? [.repo] : []) + (confirmParam ?? mutating ? [.confirm] : []),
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
struct GHRuntime: Sendable {
    let client: GitHubClient
    let originURL: @Sendable () -> String?
    let environment: [String: String]

    static func live(_ context: FeatureContext) -> GHRuntime {
        let environment = context.environment
        let workingDirectory = context.workingDirectory
        return GHRuntime(
            client: GitHubClient(
                token: GitHubTokenResolver.live(environment: environment).resolve(),
                transport: FeatureURLSessionTransport()
            ),
            originURL: { FeatureProcessCapture.gitOriginURL(workingDirectory: workingDirectory, environment: environment) },
            environment: environment
        )
    }

    func repo(_ args: FeatureArguments) throws -> GitHubRepository {
        try GitHubRepositoryResolver.resolve(explicit: args.string("repo"), originURL: originURL)
    }

    /// Feature-level gate for state-changing calls: an explicit confirm=true
    /// first, then a token. Both are checked before any network access. The
    /// user's approval is the host's, asked through the tool's preflight.
    func authorizeMutation(tool: String, confirm: Bool?) throws {
        guard confirm == true else { throw GitHubToolsError.confirmationRequired(tool: tool) }
        guard client.isAuthenticated else { throw GitHubToolsError.authenticationRequired(tool: tool) }
    }
}

protocol GitHubTool: FeatureSpecTool {
    func perform(_ args: FeatureArguments, _ runtime: GHRuntime) async throws -> String
}

extension GitHubTool {
    func run(_ input: FeatureArguments, context: FeatureContext) async throws -> String {
        try await execute(input, runtime: GHRuntime.live(context))
    }

    func execute(_ args: FeatureArguments, runtime: GHRuntime) async throws -> String {
        if Self.spec.mutating {
            try runtime.authorizeMutation(tool: Self.spec.name, confirm: args.bool("confirm"))
        }
        for key in Self.spec.required where args.value(key) == nil {
            throw FeatureArgumentError.missing(key)
        }
        let output = try await perform(args, runtime)
        return runtime.client.redact(FeatureText.clip(output, maxBytes: Self.spec.outputCeiling))
    }
}
