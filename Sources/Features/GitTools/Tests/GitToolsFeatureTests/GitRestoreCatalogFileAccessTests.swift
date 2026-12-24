//
//  GitRestoreCatalogFileAccessTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The file access the package publishes in its catalog declaration, which the
//  host uses to present calls that carry no contract, is the one the tool
//  declares.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import GitToolsFeature

@Suite
struct GitRestoreCatalogFileAccessTests {
    private struct Declaration: Decodable {
        struct Host: Decodable {
            let toolFileAccess: [String: ToolFileAccess]
        }

        let host: Host
    }

    @Test
    func theCatalogDeclaresTheFileAccessOfRestore() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("feature-distribution.json")
        let declared = try JSONDecoder().decode(Declaration.self, from: Data(contentsOf: url)).host.toolFileAccess
        let fileAccess = try #require(GitRestoreTool.hostContract?.fileAccess)

        #expect(declared == [GitRestoreTool.name: fileAccess])
    }
}
