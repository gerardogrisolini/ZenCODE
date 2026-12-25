//  Shared CLI runner for MCP tool features. Each
//  feature supplies a lightweight configuration; this runner handles
//  argument parsing, JSON envelope, and error rendering so that
//  individual feature mains stay thin.

import Foundation
import FeatureKit
import ToolCore

/// Describes an MCP-backed tool feature so the shared runner can
/// perform availability checks, wire up the executor, and map errors
/// without duplicating CLI boilerplate.
public protocol MCPFeatureConfiguration {
    /// Human-readable name used in diagnostics / usage text.
    var featureName: String { get }

    /// CLI usage text for `--usage`.
    var usageText: String { get }

    /// Prefix prepended to tool names exposed by this feature.
    var toolNamePrefix: String { get }

    /// Prefix prepended to tool descriptions exposed by this feature.
    var descriptionPrefix: String { get }

    /// Returns `true` when the target application / server is reachable.
    func isAvailable(environment: [String: String]) async -> Bool

    /// Builds the executor used to load and invoke tools through this
    /// feature's MCP server. Every conforming feature must supply its own
    /// executor; the default `listTools`/`invoke` implementations route
    /// through it.
    ///
    /// This is a protocol *requirement* (not an extension default) so it is
    /// dynamically dispatched. A `fatalError` default in an extension would be
    /// statically dispatched and trap even when a conformance provides its own
    /// implementation.
    func makeExecutor(environment: [String: String]) async throws -> RemoteMCPToolExecutor

    /// Returns presentation metadata owned by this feature for a discovered MCP tool.
    func presentation(for tool: ToolDescriptor) -> ToolPresentationDefinition

    /// Returns what a discovered MCP tool declares to its host. An MCP server
    /// says nothing about it, so the feature that owns the server declares it.
    /// The default keeps the contract of the discovered descriptor.
    func hostContract(for tool: ToolDescriptor) -> ToolHostContract?

    /// Lists tools available through this feature's MCP server.
    /// Default implementation uses `RemoteMCPToolExecutor`.
    func listTools(environment: [String: String]) async throws -> [FeatureToolDescriptor]

    /// Invokes a tool by name. Default implementation uses `RemoteMCPToolExecutor`.
    func invoke(toolName: String, inputData: Data, environment: [String: String]) async throws -> String

    /// Invokes a tool and returns any on-disk file-change evidence it captured.
    /// The default forwards to `invoke(toolName:inputData:environment:)` and
    /// reports no evidence, so existing features keep their exact envelope.
    func invokeResult(
        toolName: String,
        inputData: Data,
        workingDirectoryPath: String?,
        environment: [String: String]
    ) async throws -> MCPFeatureInvocationResult

    /// Maps feature-specific errors (e.g. consent denied) into
    /// user-visible errors.
    func mapError(_ error: Error) -> Error
}

/// Session object owned by an opt-in persistent MCP feature process. The
/// process runner serializes calls; implementations can therefore retain one
/// authenticated executor/connection until `shutdown()`.
public protocol MCPFeaturePersistentSession: Sendable {
    func listTools() async throws -> [FeatureToolDescriptor]
    func invoke(toolName: String, inputData: Data) async throws -> String
    /// Evidence-aware invocation. The default forwards to `invoke` and reports
    /// no file changes.
    func invokeResult(
        toolName: String,
        inputData: Data,
        workingDirectoryPath: String?
    ) async throws -> MCPFeatureInvocationResult
    func shutdown() async
}

extension MCPFeaturePersistentSession {
    public func invokeResult(
        toolName: String,
        inputData: Data,
        workingDirectoryPath: String?
    ) async throws -> MCPFeatureInvocationResult {
        MCPFeatureInvocationResult(
            output: try await invoke(toolName: toolName, inputData: inputData)
        )
    }
}

/// Output of one MCP feature invocation plus optional transient evidence of
/// files it changed on disk.
public struct MCPFeatureInvocationResult: Sendable {
    public let output: String
    public let fileChanges: [FeatureInvocationFileChange]

    public init(output: String, fileChanges: [FeatureInvocationFileChange] = []) {
        self.output = output
        self.fileChanges = fileChanges
    }
}

/// Optional refinement for MCP features that explicitly support the private
/// `--serve` protocol. Ordinary MCP features keep using the established
/// one-shot runner and are never made persistent merely by sharing this kit.
public protocol PersistentMCPFeatureConfiguration: MCPFeatureConfiguration {
    func makePersistentSession(environment: [String: String]) async throws -> any MCPFeaturePersistentSession
}

/// Defaults that work for standard MCP features backed by `RemoteMCPToolExecutor`.
extension MCPFeatureConfiguration {
    /// Default empty prefixes for features that do not need a name/description
    /// namespace. These are protocol requirements, so a conformance that sets
    /// its own `toolNamePrefix`/`descriptionPrefix` is dynamically dispatched.
    var toolNamePrefix: String { "" }
    var descriptionPrefix: String { "" }

    public func listTools(environment: [String: String]) async throws -> [FeatureToolDescriptor] {
        guard await isAvailable(environment: environment) else {
            return []
        }

        let executor = try await makeExecutor(environment: environment)
        let tools: [ToolDescriptor]
        do {
            tools = try await executor.loadTools()
        } catch {
            await executor.disconnect()
            throw error
        }
        await executor.disconnect()

        let prefix = descriptionPrefix
        return ToolDescriptor.canonicalized(tools).map { tool in
            FeatureToolDescriptor(
                name: tool.name,
                description: tool.description.hasPrefix(prefix)
                    ? tool.description
                    : "\(prefix)\(tool.description)",
                inputSchema: tool.inputSchema,
                outputSchema: tool.outputSchema,
                presentation: presentation(for: tool),
                hostContract: hostContract(for: tool)
            )
        }
    }

    public func hostContract(for tool: ToolDescriptor) -> ToolHostContract? {
        tool.hostContract
    }

    public func invoke(toolName: String, inputData: Data, environment: [String: String]) async throws -> String {
        guard await isAvailable(environment: environment) else {
            throw MCPFeatureError.unavailable(featureName)
        }

        let arguments = try RemoteMCPFeatureRunner.decodeArguments(from: inputData)
        let request = ToolRequest(name: toolName, arguments: arguments)

        let executor = try await makeExecutor(environment: environment)
        do {
            let output = try await executor.execute(request)
            await executor.disconnect()
            return output.text
        } catch {
            await executor.disconnect()
            throw error
        }
    }

    public func invokeResult(
        toolName: String,
        inputData: Data,
        workingDirectoryPath: String?,
        environment: [String: String]
    ) async throws -> MCPFeatureInvocationResult {
        MCPFeatureInvocationResult(
            output: try await invoke(
                toolName: toolName,
                inputData: inputData,
                environment: environment
            )
        )
    }

    public func mapError(_ error: Error) -> Error {
        error
    }
}

/// Stateless runner that parses `--list-tools` / `--invoke` CLI arguments,
/// manages the MCP executor lifecycle, and writes JSON responses to stdout.
public enum RemoteMCPFeatureRunner {

    /// Entry point. Call this from `@main static func main() async`.
    public static func run(
        configuration: some MCPFeatureConfiguration,
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async {
        do {
            if FeatureProcessProtocol.isPersistentService(arguments: arguments) {
                try await runPersistentService(configuration: configuration, environment: environment)
                return
            }

            let command = FeatureProcessProtocol.parse(arguments: arguments)
            switch command {
            case .listTools:
                let tools = try await configuration.listTools(environment: environment)
                try FeatureProcessProtocol.emitJSON(
                    FeatureListToolsResponse(tools: FeatureToolDescriptor.canonicalized(tools))
                )

            case let .invoke(toolName, workingDirectory):
                let inputData = FileHandle.standardInput.readDataToEndOfFile()
                let result = try await configuration.invokeResult(
                    toolName: toolName,
                    inputData: inputData,
                    workingDirectoryPath: workingDirectory?.path,
                    environment: environment
                )
                try FeatureProcessProtocol.emitJSON(InvocationResponse(
                    ok: true,
                    output: .string(result.output),
                    error: nil,
                    fileChanges: result.fileChanges
                ))

            case .usage:
                try FeatureProcessProtocol.emitJSON(
                    InvocationResponse(ok: false, output: nil, error: configuration.usageText)
                )
                terminate(code: 64)
            }
        } catch {
            let mapped = configuration.mapError(error)
            try? FeatureProcessProtocol.emitJSON(
                InvocationResponse(ok: false, output: nil, error: mapped.localizedDescription)
            )
            terminate(code: 1)
        }
    }

    private static func runPersistentService(
        configuration: some MCPFeatureConfiguration,
        environment: [String: String]
    ) async throws {
        guard let persistentConfiguration = configuration as? any PersistentMCPFeatureConfiguration else {
            throw MCPFeatureError.unavailable(configuration.featureName)
        }
        let session = try await persistentConfiguration.makePersistentSession(environment: environment)
        await FeaturePersistentService.run(
            handler: { request in
                switch request.operation {
                case .listTools:
                    return try FeatureProcessProtocol.renderJSON(
                        FeatureListToolsResponse(
                            tools: FeatureToolDescriptor.canonicalized(try await session.listTools())
                        )
                    )
                case .invoke:
                    guard let toolName = request.toolName else {
                        throw MCPFeatureError.invalidArguments
                    }
                    do {
                        let result = try await session.invokeResult(
                            toolName: toolName,
                            inputData: request.inputData ?? Data(),
                            workingDirectoryPath: request.workingDirectoryPath
                        )
                        return try FeatureProcessProtocol.renderJSON(
                            InvocationResponse(
                                ok: true,
                                output: .string(result.output),
                                error: nil,
                                fileChanges: result.fileChanges
                            )
                        )
                    } catch {
                        let mapped = configuration.mapError(error)
                        return try FeatureProcessProtocol.renderJSON(
                            InvocationResponse(ok: false, output: nil, error: mapped.localizedDescription)
                        )
                    }
                case .preflight:
                    // This runner has no preflight: a host would not run a
                    // call of a tool that declared `requiresPreflight`.
                    return try FeatureProcessProtocol.renderJSON(
                        InvocationResponse(
                            ok: false,
                            output: nil,
                            error: "\(configuration.featureName) tools do not support a preflight."
                        )
                    )
                case .shutdown, .cancel:
                    // Handled by `FeaturePersistentService`, never passed on.
                    return Data()
                }
            },
            shutdown: {
                await session.shutdown()
            }
        )
    }

    public static func decodeArguments(from data: Data) throws -> [String: JSONValue] {
        guard !data.isEmpty else {
            return [:]
        }
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        guard case let .object(arguments) = value else {
            throw MCPFeatureError.invalidArguments
        }
        return arguments
    }

    public static func terminate(code: Int32) -> Never {
        FeatureProcessProtocol.terminate(code: code)
    }
}

public struct InvocationResponse: Encodable {
    public let ok: Bool
    public let output: JSONValue?
    public let error: String?
    /// Optional on-disk change evidence. Encoded only when non-empty so the
    /// legacy envelope stays byte-for-byte unchanged for ordinary tools.
    public let fileChanges: [FeatureInvocationFileChange]

    public init(
        ok: Bool,
        output: JSONValue?,
        error: String?,
        fileChanges: [FeatureInvocationFileChange] = []
    ) {
        self.ok = ok
        self.output = output
        self.error = error
        self.fileChanges = fileChanges
    }

    private enum CodingKeys: String, CodingKey {
        case ok, output, error, fileChanges
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encodeIfPresent(output, forKey: .output)
        try container.encodeIfPresent(error, forKey: .error)
        if !fileChanges.isEmpty {
            try container.encode(fileChanges, forKey: .fileChanges)
        }
    }
}

public enum MCPFeatureError: LocalizedError {
    case unavailable(String)
    case invalidArguments

    public var errorDescription: String? {
        switch self {
        case let .unavailable(name):
            return "\(name) MCP is not available. Open \(name) and enable its MCP server, then retry."
        case .invalidArguments:
            return "Expected a JSON object as tool arguments."
        }
    }
}
