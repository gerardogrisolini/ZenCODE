//
//  LocalExecPermissionAuthorizerTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 05/06/26.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct LocalExecPermissionAuthorizerTests {

    @Test
    func commandPermissionIdentitiesRetainEveryExecutableInOneRequest() {
        #expect(
            LocalExecPermissionAuthorizer.persistedCommandPermissionIdentities(
                for: "swift build 2>&1 | tail -n 20 || true"
            ) == ["swift", "tail"]
        )
        #expect(
            LocalExecPermissionAuthorizer.persistedCommandPermissionIdentities(
                for: "cat \"$(rm -rf /tmp/x)\""
            ) == ["cat", "rm"]
        )
    }

    @Test
    func tooManyCommandsFallbackIsExactAndNeverPersisted() {
        let prefix = (0..<64).map { "tool\($0)" }
        let firstCommand = (prefix + ["tailA"]).joined(separator: "; ")
        let secondCommand = (prefix + ["taila"]).joined(separator: "; ")

        let identities = LocalExecPermissionAuthorizer
            .persistedCommandPermissionIdentities(for: firstCommand)
        #expect(identities.last == LocalExecCommandParser.tooManyCommandsIdentity)

        let permissions = AgentPermissionsManifest()
            .appendingLocalExecAllowedCommandIdentities(identities)
        #expect(
            !permissions.containsLocalExecAllowedCommand(
                LocalExecCommandParser.tooManyCommandsIdentity
            )
        )
        #expect(
            !LocalExecPermissionAuthorizer.isCommandPersistentlyAllowed(
                firstCommand,
                permissions: permissions
            )
        )

        let firstCacheIdentities = LocalExecPermissionAuthorizer
            .localExecPermissionCacheIdentities(for: firstCommand)
        let secondCacheIdentities = LocalExecPermissionAuthorizer
            .localExecPermissionCacheIdentities(for: secondCommand)
        #expect(firstCacheIdentities.last != secondCacheIdentities.last)
        let firstFallbackKey = LocalExecPermissionAuthorizer.permissionCacheKey(
            toolName: "local.exec",
            identity: firstCacheIdentities.last ?? ""
        )
        let secondFallbackKey = LocalExecPermissionAuthorizer.permissionCacheKey(
            toolName: "local.exec",
            identity: secondCacheIdentities.last ?? ""
        )
        #expect(firstFallbackKey != secondFallbackKey)
    }


    @Test
    func settingsManifestDecodesButDoesNotEncodeLegacyLocalExecPermissions() throws {
        let manifest = AgentSettingsManifest(
            models: [],
            localExecAllowedCommands: [
                "swift"
            ]
        )

        let data = try JSONEncoder().encode(manifest)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("localExecAllowedCommands"))

        let legacyData = Data(
            #"""
            {
              "version": 8,
              "models": [],
              "localExecAllowedCommands": ["swift"]
            }
            """#.utf8
        )
        let decoded = try JSONDecoder().decode(AgentSettingsManifest.self, from: legacyData)
        #expect(decoded.localExecAllowedCommands == ["swift"])
    }

    @Test
    func permissionsManifestSeparatesCommandsFromParsedIdentities() {
        let parsedCommands = AgentPermissionsManifest(
            localExecAllowedCommands: ["swift build | tail -n 20"]
        )
        #expect(parsedCommands.localExecAllowedCommands == ["swift", "tail"])

        let parsedIdentities = AgentPermissionsManifest()
            .appendingLocalExecAllowedCommandIdentities(["true", "./My Tool", "TRUE"])
        #expect(parsedIdentities.localExecAllowedCommands == ["true", "./My Tool"])
    }
}
