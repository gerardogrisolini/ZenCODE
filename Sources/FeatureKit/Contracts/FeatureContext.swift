import Foundation

public struct FeatureContext: Sendable {
    public let workingDirectory: URL
    public let environment: [String: String]
    /// A named gate the invoking host processed for this call, not a tool input or an environment flag.
    public let hostGatedToolName: String?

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
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.environment = environment
        self.hostGatedToolName = hostGatedToolName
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
