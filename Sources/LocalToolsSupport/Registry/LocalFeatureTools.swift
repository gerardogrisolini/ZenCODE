import Foundation
import FeatureKit

public enum LocalFeatureTools {
    public static func fileTools() -> [AnyFeatureTool] {
        readOnlyFileTools() + mutatingFileTools()
    }

    public static func readOnlyFileTools() -> [AnyFeatureTool] {
        [
            AnyFeatureTool(LocalPwdTool()),
            AnyFeatureTool(LocalListDirectoryTool()),
            AnyFeatureTool(LocalReadFileTool()),
            AnyFeatureTool(LocalReadFilesTool()),
            AnyFeatureTool(LocalInspectFileTool())
        ]
    }

    public static func mutatingFileTools() -> [AnyFeatureTool] {
        mutatingTools.map { AnyFeatureTool($0) }
    }

    public static func searchTools() -> [AnyFeatureTool] {
        [AnyFeatureTool(SearchGlobTool()), AnyFeatureTool(SearchGrepTool()), AnyFeatureTool(SearchLocateTool())]
    }

    public static func textTools() -> [AnyFeatureTool] {
        [
            AnyFeatureTool(TextHeadTool()),
            AnyFeatureTool(TextTailTool()),
            AnyFeatureTool(TextSortTool()),
            AnyFeatureTool(TextWordCountTool())
        ]
    }
}

enum LocalToolsFeatureError: LocalizedError {
    case missingArgument(String)
    case invalidArgument(String)
    case permissionDenied(String)

    var errorDescription: String? {
        switch self {
        case let .missingArgument(argument):
            return "Missing required argument: \(argument)"
        case let .invalidArgument(message), let .permissionDenied(message):
            return message
        }
    }
}
