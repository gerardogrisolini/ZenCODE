import Foundation

public enum FeatureRunner {
    public static func run(
        _ tools: [AnyFeatureTool],
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async {
        let featureArguments = Array(arguments.dropFirst())
        if FeatureProcessProtocol.isPersistentService(arguments: featureArguments) {
            await runPersistentService(tools: tools, environment: environment)
            return
        }
        if let preflight = FeatureProcessProtocol.preflightCommand(arguments: featureArguments) {
            await runPreflight(preflight, tools: tools, environment: environment)
            return
        }
        let command = FeatureProcessProtocol.parse(arguments: featureArguments)
        do {
            switch command {
            case .listTools:
                try FeatureProcessProtocol.emitJSON(
                    FeatureListToolsResponse(tools: FeatureToolDescriptor.canonicalized(tools.map(\.descriptor)))
                )
            case let .invoke(toolName, workingDirectory):
                let response = try await invokeResponse(
                    tools: tools,
                    toolName: toolName,
                    workingDirectory: workingDirectory,
                    inputData: FileHandle.standardInput.readDataToEndOfFile(),
                    environment: environment
                )
                FileHandle.standardOutput.write(response)
            case .usage:
                try FeatureProcessProtocol.emitJSON(FeatureErrorResponse(error: FeatureProcessProtocol.usageText))
                FeatureProcessProtocol.terminate(code: 64)
            }
        } catch {
            try? FeatureProcessProtocol.emitJSON(FeatureErrorResponse(error: error.localizedDescription))
            FeatureProcessProtocol.terminate(code: 1)
        }
    }

    private static func runPreflight(
        _ command: FeatureProcessProtocol.PreflightCommand,
        tools: [AnyFeatureTool],
        environment: [String: String]
    ) async {
        do {
            try FeatureProcessProtocol.emitJSON(
                try await preflightResponse(
                    tools: tools,
                    toolName: command.toolName,
                    workingDirectory: command.workingDirectory,
                    inputData: FileHandle.standardInput.readDataToEndOfFile(),
                    environment: environment
                )
            )
        } catch {
            try? FeatureProcessProtocol.emitJSON(FeatureErrorResponse(error: error.localizedDescription))
            FeatureProcessProtocol.terminate(code: 1)
        }
    }

    private static func preflightResponse(
        tools: [AnyFeatureTool],
        toolName: String,
        workingDirectory: URL?,
        inputData: Data,
        environment: [String: String]
    ) async throws -> FeaturePreflightResponse {
        guard let tool = tools.first(where: { $0.descriptor.name == toolName }) else {
            throw FeatureRunnerError.unknownTool(toolName)
        }
        let context = FeatureContext(
            workingDirectory: workingDirectory
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            environment: environment
        )
        return FeaturePreflightResponse(preflight: try await tool.preflight(inputData: inputData, context: context))
    }

    private static func invokeResponse(
        tools: [AnyFeatureTool],
        toolName: String,
        workingDirectory: URL?,
        inputData: Data,
        environment: [String: String],
        hostGatedToolName: String? = nil,
        hostAcceptsEvents: Bool = false,
        eventStreamID: UUID? = nil
    ) async throws -> Data {
        guard let tool = tools.first(where: { $0.descriptor.name == toolName }) else {
            throw FeatureRunnerError.unknownTool(toolName)
        }
        let context = FeatureContext(
            workingDirectory: workingDirectory
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
            environment: environment,
            hostGatedToolName: hostGatedToolName,
            hostAcceptsEvents: hostAcceptsEvents,
            eventStreamID: eventStreamID
        )
        let invocationResult = try await tool.invokeResult(inputData: inputData, context: context)
        return try FeatureProcessProtocol.renderSuccess(
            outputData: invocationResult.outputData,
            attachments: invocationResult.attachments,
            verification: invocationResult.verification
        )
    }

    private static func runPersistentService(tools: [AnyFeatureTool], environment: [String: String]) async {
        await FeaturePersistentService.run { request in
            try await persistentResponse(to: request, tools: tools, environment: environment)
        }
    }

    /// The response payload for one `--serve` request. Unlike a one-shot call,
    /// an invocation here learns from the request whether its host consumes
    /// events (`FeatureContext.hostAcceptsEvents`).
    package static func persistentResponse(
        to request: FeaturePersistentRequest,
        tools: [AnyFeatureTool],
        environment: [String: String]
    ) async throws -> Data {
        switch request.operation {
        case .listTools:
            return try FeatureProcessProtocol.renderJSON(
                FeatureListToolsResponse(tools: FeatureToolDescriptor.canonicalized(tools.map(\.descriptor)))
            )
        case .invoke:
            guard let toolName = request.toolName else {
                throw FeatureRunnerError.unknownTool("")
            }
            return try await invokeResponse(
                tools: tools,
                toolName: toolName,
                workingDirectory: request.workingDirectoryPath.map(URL.init(fileURLWithPath:)),
                inputData: request.inputData ?? Data(),
                environment: environment,
                hostGatedToolName: request.hostGatedToolName,
                hostAcceptsEvents: request.hostAcceptsEvents == true,
                eventStreamID: request.eventStreamID
            )
        case .preflight:
            // The envelope carries a failure too, so the host reads the feature's
            // own error whichever transport it used.
            do {
                return try FeatureProcessProtocol.renderJSON(
                    try await preflightResponse(
                        tools: tools,
                        toolName: request.toolName ?? "",
                        workingDirectory: request.workingDirectoryPath.map(URL.init(fileURLWithPath:)),
                        inputData: request.inputData ?? Data(),
                        environment: environment
                    )
                )
            } catch {
                return try FeatureProcessProtocol.renderJSON(
                    FeatureErrorResponse(error: error.localizedDescription)
                )
            }
        case .shutdown, .cancel:
            // Handled by `FeaturePersistentService`, never passed on.
            return Data()
        }
    }
}

private enum FeatureRunnerError: LocalizedError {
    case unknownTool(String)

    var errorDescription: String? {
        switch self {
        case let .unknownTool(toolName):
            return "Unknown feature tool: \(toolName)"
        }
    }
}
