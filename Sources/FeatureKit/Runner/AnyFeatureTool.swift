import Foundation

public struct AnyFeatureTool: Sendable {
    public let descriptor: FeatureToolDescriptor
    private let invokeBody: @Sendable (Data, FeatureContext) async throws -> AnyFeatureToolInvocationResult
    private let preflightBody: @Sendable (Data, FeatureContext) async throws -> FeatureToolPreflight

    public init<T: FeatureTool>(_ tool: T) {
        self.descriptor = FeatureToolDescriptor(
            name: T.name,
            description: T.description,
            inputSchema: T.inputSchema,
            outputSchema: T.outputSchema,
            presentation: T.presentation,
            hostContract: T.hostContract
        )
        self.invokeBody = { inputData, context in
            let input = try Self.input(T.Input.self, from: inputData)
            let output = try await tool.run(input, context: context)
            let attachments = (output as? any FeatureInvocationAttachmentProviding)?
                .featureInvocationAttachments ?? []
            return AnyFeatureToolInvocationResult(
                outputData: try JSONEncoder().encode(output),
                attachments: attachments,
                verification: (output as? any FeatureInvocationVerificationProviding)?
                    .featureInvocationVerification
            )
        }
        self.preflightBody = { inputData, context in
            try await tool.preflight(try Self.input(T.Input.self, from: inputData), context: context)
        }
    }

    public func invoke(inputData: Data, context: FeatureContext) async throws -> Data {
        try await invokeResult(inputData: inputData, context: context).outputData
    }

    public func invokeResult(inputData: Data, context: FeatureContext) async throws -> AnyFeatureToolInvocationResult {
        try await invokeBody(inputData, context)
    }

    /// The tool's preflight for the arguments an invocation would receive.
    public func preflight(inputData: Data, context: FeatureContext) async throws -> FeatureToolPreflight {
        try await preflightBody(inputData, context)
    }

    private static func input<Input: Decodable>(_ type: Input.Type, from inputData: Data) throws -> Input {
        try JSONDecoder().decode(type, from: inputData.isEmpty ? Data("{}".utf8) : inputData)
    }
}
