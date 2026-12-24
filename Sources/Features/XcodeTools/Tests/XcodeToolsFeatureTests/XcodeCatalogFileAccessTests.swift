//
//  XcodeCatalogFileAccessTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The file access the package publishes in its catalog declaration, which the
//  host uses to present calls that carry no contract, is the one the tools
//  declare.
//

import Foundation
import Testing
import ToolCore
@testable import XcodeToolsFeature

@Suite
struct XcodeCatalogFileAccessTests {
    private struct Declaration: Decodable {
        struct Host: Decodable {
            let toolFileAccess: [String: ToolFileAccess]
        }

        let host: Host
    }

    @Test
    func theCatalogDeclaresTheFileAccessOfTheTools() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("feature-distribution.json")
        let declared = try JSONDecoder().decode(Declaration.self, from: Data(contentsOf: url)).host.toolFileAccess

        let tools = ["XcodeWrite", "XcodeUpdate", "XcodeRM", "XcodeMV", "XcodeMakeDir", "XcodeRead", "BuildProject"]
        let contracts = tools.compactMap { name -> (String, ToolFileAccess)? in
            let toolName = "\(XcodeToolIntegration.toolPrefix)\(name)"
            return XcodeToolIntegration.hostContract(for: toolName)?.fileAccess.map { (toolName, $0) }
        }

        #expect(declared == Dictionary(uniqueKeysWithValues: contracts))
    }
}
