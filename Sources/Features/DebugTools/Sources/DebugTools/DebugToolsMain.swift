import FeatureKit
import Foundation
import ToolCore

enum DebugToolCatalog {
    static let tools: [AnyFeatureTool] = [
        AnyFeatureTool(DebugAdaptersTool()),
        AnyFeatureTool(DebugStartTool()),
        AnyFeatureTool(DebugSessionsTool()),
        AnyFeatureTool(DebugStopTool()),
        AnyFeatureTool(DebugBreakpointsTool()),
        AnyFeatureTool(DebugContinueTool()),
        AnyFeatureTool(DebugStepTool()),
        AnyFeatureTool(DebugPauseTool()),
        AnyFeatureTool(DebugWaitTool()),
        AnyFeatureTool(DebugThreadsTool()),
        AnyFeatureTool(DebugStackTool()),
        AnyFeatureTool(DebugVariablesTool()),
        AnyFeatureTool(DebugEvaluateTool()),
        AnyFeatureTool(DebugSetVariableTool()),
        AnyFeatureTool(DebugOutputTool())
    ]

    /// Specs in catalog order, for tests and documentation.
    static let specs: [DebugToolSpec] = [
        DebugAdaptersTool.spec, DebugStartTool.spec, DebugSessionsTool.spec, DebugStopTool.spec,
        DebugBreakpointsTool.spec, DebugContinueTool.spec, DebugStepTool.spec, DebugPauseTool.spec,
        DebugWaitTool.spec, DebugThreadsTool.spec, DebugStackTool.spec, DebugVariablesTool.spec,
        DebugEvaluateTool.spec, DebugSetVariableTool.spec, DebugOutputTool.spec
    ]
}

@main
struct DebugToolsFeatureMain {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == Watchdog.argument {
            WatchdogProtocol.runProcess()
        }
        guard FeatureProcessProtocol.isPersistentService(arguments: arguments) else {
            // One-shot `--list-tools` and `--invoke`: session tools refuse to run.
            await FeatureRunner.run(DebugToolCatalog.tools)
            return
        }
        await servePersistently()
    }

    /// The persistent service, with a shutdown hook the generic runner lacks:
    /// every session is closed on a shutdown frame and on stdin end of file.
    private static func servePersistently() async {
        DebugProcessMode.isPersistent = true
        ProcessIO.ignoreSIGPIPE()
        if let executable = Bundle.main.executablePath ?? CommandLine.arguments.first {
            Watchdog.shared.start(executablePath: executable)
        }
        let tools = DebugToolCatalog.tools
        let environment = ProcessInfo.processInfo.environment
        await FeaturePersistentService.run(
            handler: { request in
                switch request.operation {
                case .listTools:
                    return try FeatureProcessProtocol.renderJSON(
                        FeatureListToolsResponse(tools: FeatureToolDescriptor.canonicalized(tools.map(\.descriptor)))
                    )
                case .invoke:
                    guard let toolName = request.toolName,
                          let tool = tools.first(where: { $0.descriptor.name == toolName })
                    else {
                        throw DebugToolsError.invalidArgument("unknown feature tool: \(request.toolName ?? "")")
                    }
                    let context = FeatureContext(
                        workingDirectory: request.workingDirectoryPath.map(URL.init(fileURLWithPath:))
                            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                        environment: environment,
                        hostGatedToolName: request.hostGatedToolName
                    )
                    let result = try await tool.invokeResult(inputData: request.inputData ?? Data(), context: context)
                    return try FeatureProcessProtocol.renderSuccess(
                        outputData: result.outputData, attachments: result.attachments
                    )
                case .shutdown:
                    return Data()
                }
            },
            shutdown: {
                await DebugSessionManager.shared.shutdown()
            }
        )
        await DebugSessionManager.shared.shutdown()
    }
}
