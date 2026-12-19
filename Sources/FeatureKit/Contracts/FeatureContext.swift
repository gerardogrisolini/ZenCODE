import Foundation

public struct FeatureContext: Sendable {
    public let workingDirectory: URL
    public let environment: [String: String]
    /// A named gate the invoking host processed for this call, not a tool input or an environment flag.
    public let hostGatedToolName: String?
    /// True only for a call served over the persistent `--serve` channel by a host
    /// that consumes `FeaturePersistentEvent` lines. A feature may call
    /// `FeaturePersistentService.emit(_:)` only when this is true; one-shot calls
    /// and older hosts leave it false.
    public let hostAcceptsEvents: Bool
    /// Optional host metadata identifying the stream this invocation controls.
    public let eventStreamID: UUID?

    public init(
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: [String: String] = ProcessInfo.processInfo.environment,
    ) {
        self.init(workingDirectory: workingDirectory, environment: environment, hostGatedToolName: nil)
    }

    public init(
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostGatedToolName: String?,
    ) {
        self.init(
            workingDirectory: workingDirectory,
            environment: environment,
            hostGatedToolName: hostGatedToolName,
            hostAcceptsEvents: false
        )
    }

    public init(
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        hostGatedToolName: String?,
        hostAcceptsEvents: Bool,
        eventStreamID: UUID? = nil,
    ) {
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.environment = environment
        self.hostGatedToolName = hostGatedToolName
        self.hostAcceptsEvents = hostAcceptsEvents
        self.eventStreamID = eventStreamID
    }

    public func resolvePath(_ path: String) -> URL {
        let expandedPath = NSString(string: path).expandingTildeInPath
        if expandedPath.hasPrefix("/") {
            return URL(fileURLWithPath: expandedPath).standardizedFileURL
        }
        return workingDirectory
            .appendingPathComponent(expandedPath)
            .standardizedFileURL
    }
}
