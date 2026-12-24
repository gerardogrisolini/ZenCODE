//
//  XcodeHostContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import Testing
import ToolCore
@testable import XcodeToolsFeature

@Suite
struct XcodeHostContractTests {
    private static let everyCallEdits = ToolHostContract(
        fileAccess: ToolFileAccess(editsFilesWhen: [])
    )
    private static let moveContract = ToolHostContract(
        fileAccess: ToolFileAccess(
            editsFilesWhen: [],
            locations: [
                ToolPathArgument(keys: ["sourcePath", "source_path", "from"]),
                ToolPathArgument(keys: ["destinationPath", "destination_path", "to"])
            ]
        )
    )

    /// The four tools that change files declare it; creating a directory and
    /// every other tool declare nothing.
    private static let contracts: [(name: String, contract: ToolHostContract?)] = [
        ("XcodeWrite", everyCallEdits),
        ("XcodeUpdate", everyCallEdits),
        ("XcodeRM", everyCallEdits),
        ("XcodeMV", moveContract),
        ("XcodeMakeDir", nil),
        ("XcodeRead", nil),
        ("BuildProject", nil)
    ]

    @Test
    func theListedDescriptorsPublishTheContract() {
        for (name, contract) in Self.contracts {
            let tool = ToolDescriptor(
                name: "\(XcodeToolIntegration.toolPrefix)\(name)",
                description: "Tool",
                inputSchema: "{}"
            )
            // The persistent session lists through this decoration, the one-shot
            // `--list-tools` through the configuration.
            #expect(XcodeToolsFeatureRunner.featureToolDescriptor(for: tool).hostContract == contract)
            #expect(XcodeFeatureConfiguration().hostContract(for: tool) == contract)
        }
    }

    @Test
    func theMoveRolesAcceptTheSpellingsOfTheRequestNormalization() throws {
        let roles = try #require(Self.moveContract.fileAccess?.locations)
        #expect(roles.map(\.style) == [.path, .path])
        for (role, destination) in zip(roles, ["sourcePath", "destinationPath"]) {
            for key in role.keys {
                let request = try #require(
                    XcodeToolRequestCompatibility.normalize(
                        ToolRequest(name: "XcodeMV", arguments: [key: .string("File.swift")])
                    )
                )
                #expect(request.arguments[destination] == .string("File.swift"))
            }
        }
    }
}
