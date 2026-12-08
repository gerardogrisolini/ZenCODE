import FeatureKit
import Foundation
import ToolCore

struct SwiftSymbolPosition: Decodable, Sendable {
    let path: String
    let line: UInt32
    let column: UInt32
    let indexStorePath: String?
}

protocol SwiftNavigationTool: FeatureTool where Input == SwiftSymbolPosition, Output == String {
    static var query: SwiftIndexQuery { get }
}

extension SwiftNavigationTool {
    static var inputSchema: String {
        buildInputSchema([
            .string("path", description: "Swift source file."),
            .number("line", description: "1-based source line."),
            .number("column", description: "1-based UTF-8 byte column on the symbol."),
            .string("indexStorePath", description: "Optional compiler index store. Defaults to .build/debug/index/store in the enclosing Swift package."),
        ], required: ["path", "line", "column"])
    }

    static var presentation: ToolPresentationDefinition {
        .standard(title: name, action: "Inspect", kind: .inspect, targetKeyPaths: ["path"], targetFormat: .path)
    }

    func run(_ input: Input, context: FeatureContext) async throws -> String {
        let file = try SwiftToolsSupport.requiredPath(input.path, context: context).resolvingSymlinksInPath()
        guard input.line > 0, input.column > 0, file.pathExtension == "swift" else {
            throw SwiftToolsFeatureError.invalidArgument("Expected a .swift file and positive 1-based line and column.")
        }
        let contents = try Data(contentsOf: file)
        let lines = contents.split(separator: 10, omittingEmptySubsequences: false)
        guard Int(input.line) <= lines.count, Int(input.column) <= lines[Int(input.line) - 1].count else {
            throw SwiftToolsFeatureError.invalidArgument("Position is outside the source file (columns are UTF-8 bytes).")
        }
        let store = try SwiftCompilerIndex.store(for: file, override: input.indexStorePath.map(context.resolvePath))
        let library = try await SwiftCompilerIndex.library(context: context)
        return try SwiftCompilerIndex.lookup(Self.query, file: file, line: input.line, column: input.column,
                                             sourceLine: Array(lines[Int(input.line) - 1]), store: store, library: library)
    }
}

struct SwiftDefinitionTool: SwiftNavigationTool {
    static let name = "swift.definition"
    static let description = "Locate the indexed declaration of the Swift symbol at path, line and column. Requires a current Swift compiler index; does not build the project."
    static let query = SwiftIndexQuery.definition
}

struct SwiftReferencesTool: SwiftNavigationTool {
    static let name = "swift.references"
    static let description = "Locate indexed Swift uses of this exact symbol, excluding its declaration and unrelated symbols of the same name. Requires a current Swift compiler index."
    static let query = SwiftIndexQuery.references
}
