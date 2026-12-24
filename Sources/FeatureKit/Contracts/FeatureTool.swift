import ToolCore

public protocol FeatureTool: Sendable {
    associatedtype Input: Decodable & Sendable
    associatedtype Output: Encodable & Sendable

    static var name: String { get }
    static var description: String { get }
    static var inputSchema: String { get }
    static var outputSchema: String? { get }
    static var presentation: ToolPresentationDefinition { get }
    /// What the tool declares to its host. Defaults to `nil`: nothing.
    static var hostContract: ToolHostContract? { get }

    /// Tells the host what the call with `input` needs before it runs. The host
    /// asks only when ``hostContract`` has `requiresPreflight`; a thrown error
    /// reaches the model and the call does not run. It must have no effects.
    /// Defaults to an empty preflight.
    func preflight(_ input: Input, context: FeatureContext) async throws -> FeatureToolPreflight

    func run(_ input: Input, context: FeatureContext) async throws -> Output
}

public extension FeatureTool {
    static var outputSchema: String? {
        nil
    }

    static var hostContract: ToolHostContract? {
        nil
    }

    func preflight(_: Input, context _: FeatureContext) async throws -> FeatureToolPreflight {
        FeatureToolPreflight()
    }
}
