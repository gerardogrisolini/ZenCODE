//
//  DirectToolExecutor+CoreLocalTools.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import FeatureKit
import LocalToolsSupport
import ToolCore

extension DirectToolExecutor {
    /// Whether `toolName` is one of the in-process core local tools: Files
    /// (`local.*` except `local.exec`), Search (`search.*`), and Text
    /// (`text.*`).
    public static func isCoreLocalFileOrTextToolName(_ toolName: String) -> Bool {
        coreLocalFileAndTextToolsByName[toolName] != nil
    }

    /// Runs a core local Files, Search, or Text tool in-process. Returns `nil`
    /// when `toolCall` does not name one of them.
    public func executeCoreLocalFileOrTextTool(
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws -> String? {
        guard let tool = Self.coreLocalFileAndTextToolsByName[toolCall.name] else {
            return nil
        }

        // The manifests with credentials and approvals are out of reach whoever
        // approved the call, and also when there is nobody to ask.
        let outputData = try await LocalProtectedFiles.$current.withValue(SensitiveManifestFiles.protection()) {
            try await tool.invoke(
                inputData: Data(toolCall.argumentsJSON.utf8),
                context: FeatureContext(
                    workingDirectory: workingDirectory,
                    environment: DeveloperToolEnvironment.processEnvironment()
                )
            )
        }
        return try Self.renderCoreLocalOutput(outputData)
    }

    static func clientTextFileDescriptor(_ descriptor: DirectToolDescriptor) -> DirectToolDescriptor {
        guard let client = ClientTextFileSystem.current else { return descriptor }
        let supported: Bool
        switch descriptor.name {
        case "local.read", "local.multiRead": supported = client.read != nil
        case "local.write": supported = client.write != nil
        case "local.edit", "local.multiEdit", "local.replace": supported = client.edit != nil
        default: supported = false
        }
        guard supported else { return descriptor }
        return DirectToolDescriptor(
            name: descriptor.name,
            description: "CLIENT EDITOR FILESYSTEM: this tool accesses the editor's current text, including unsaved buffers, not a separate disk copy. Prefer these client-backed read/readFiles/write/edit/multiEdit/replace tools for text editing over MCP file tools, shell, or applyPatch; keep IDE tools for project structure, builds, tests and diagnostics. " + descriptor.description,
            inputSchema: descriptor.inputSchema,
            title: descriptor.title,
            outputSchema: descriptor.outputSchema,
            presentation: descriptor.presentation,
            hostContract: descriptor.hostContract
        )
    }

    /// `DirectToolCatalog.coreLocalFileAndTextTools` by name, built once. On
    /// a duplicate name the first tool wins, as a linear search would.
    private static let coreLocalFileAndTextToolsByName: [String: AnyFeatureTool] = Dictionary(
        DirectToolCatalog.coreLocalFileAndTextTools.map { ($0.descriptor.name, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static func renderCoreLocalOutput(_ data: Data) throws -> String {
        if let string = try? JSONDecoder().decode(String.self, from: data) {
            return string
        }

        return try JSONDecoder().decode(JSONValue.self, from: data).renderedText
    }
}

extension JSONValue {
    /// A scalar as its text, an array or an object pretty-printed.
    var renderedText: String {
        switch self {
        case let .string(value): value
        case let .number(value): "\(value)"
        case let .bool(value): "\(value)"
        case .null: "null"
        case .array, .object: prettyPrinted()
        }
    }
}
