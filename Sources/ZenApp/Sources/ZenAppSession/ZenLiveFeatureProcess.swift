//
//  ZenLiveFeatureProcess.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The feature process of a Live session: the executable of the app, started
//  by the Core through the link of ``ZenLiveBridge``. It speaks the protocol of
//  FeatureKit and has the app run every call.
//

import Dispatch
import FeatureKit
import Foundation
import ToolCore

/// The app's executable in the role of the `sessions.*` feature.
public enum ZenLiveFeatureProcess {
    /// Serves the feature and exits, never returning, when this process was
    /// started from the link of a bridge; returns at once otherwise. The app
    /// calls it before anything else: the feature is no application.
    public static func runIfStartedFromLink(arguments: [String] = CommandLine.arguments) {
        guard let folder = ZenLiveBridgeFolder(linkPath: arguments.first ?? "") else {
            return
        }
        Task.detached(name: "Live feature") {
            await FeatureRunner.run(
                ZenLiveTool.allCases.map { $0.featureTool(socketPath: folder.socketPath) },
                arguments: arguments
            )
            exit(0)
        }
        dispatchMain()
    }
}

/// A tool whose calls the app runs. FeatureKit declares a tool with the static
/// members of a type, so each one has its own.
private protocol ZenLiveBridgedTool: FeatureTool where Input == [String: JSONValue], Output == String {
    static var tool: ZenLiveTool { get }
    var socketPath: String { get }
}

extension ZenLiveBridgedTool {
    static var name: String { tool.rawValue }
    static var description: String { tool.summary }
    static var inputSchema: String { tool.inputSchema }
    static var presentation: ToolPresentationDefinition { tool.presentation }

    func run(_ input: [String: JSONValue], context _: FeatureContext) async throws -> String {
        try await ZenLiveBridgeClient.call(Self.tool, arguments: input, socketPath: socketPath)
    }
}

private struct ListTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.list
    let socketPath: String
}

private struct OpenTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.open
    let socketPath: String
}

private struct SendTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.send
    let socketPath: String
}

private struct MessageTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.message
    let socketPath: String
}

private struct StatusTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.status
    let socketPath: String
}

private struct ReadTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.read
    let socketPath: String
}

private struct AnswerTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.answer
    let socketPath: String
}

private struct StopTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.stop
    let socketPath: String
}

private struct ShowTool: ZenLiveBridgedTool {
    static let tool = ZenLiveTool.show
    let socketPath: String
}

private extension ZenLiveTool {
    func featureTool(socketPath: String) -> AnyFeatureTool {
        switch self {
        case .list: AnyFeatureTool(ListTool(socketPath: socketPath))
        case .open: AnyFeatureTool(OpenTool(socketPath: socketPath))
        case .send: AnyFeatureTool(SendTool(socketPath: socketPath))
        case .message: AnyFeatureTool(MessageTool(socketPath: socketPath))
        case .status: AnyFeatureTool(StatusTool(socketPath: socketPath))
        case .read: AnyFeatureTool(ReadTool(socketPath: socketPath))
        case .answer: AnyFeatureTool(AnswerTool(socketPath: socketPath))
        case .stop: AnyFeatureTool(StopTool(socketPath: socketPath))
        case .show: AnyFeatureTool(ShowTool(socketPath: socketPath))
        }
    }
}
