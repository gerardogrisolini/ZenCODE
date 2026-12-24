//
//  FeatureToolSelectionTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime
import ZenPackageMetadata

/// How `/tools` and the agent profiles name feature packages: the names come
/// from the `host` block of each feature.
@Suite
struct FeatureToolSelectionTests {
    private typealias Catalog = TerminalToolSelectionCatalog

    @Test
    func everyDeclaredReferenceSelectsItsFeature() {
        let items = Catalog.items(featureStatuses: [])
        for entry in SwiftBundledFeatureCatalog.entries {
            for reference in entry.host?.selectionReferences ?? [] {
                #expect(
                    Catalog.selectionKeys(for: reference, items: items)
                        == [Catalog.featurePackageKey(id: entry.metadata.id)],
                    "\(reference)"
                )
            }
        }
    }

    /// A grant of the removed desktop package must not turn into a grant of the
    /// unified feature.
    @Test(arguments: ["desktop-tools", "feature:desktop-tools"])
    func aGrantOfARemovedPackageSelectsNothing(reference: String) {
        let items = Catalog.items(featureStatuses: [])
        #expect(Catalog.selectionKeys(for: reference, items: items).isEmpty)
    }

    /// An exact key, title or alias wins over the prefix of another key.
    @Test
    func anExactNameWinsOverAKeyPrefix() {
        let items = Catalog.items(featureStatuses: [status(id: "macos-extras", prefix: "extras.")])
        let macOS: Set = ["feature:macos-tools"]
        let extras: Set = ["feature:macos-extras"]

        #expect(Catalog.selectionKeys(for: "feature:macOS", items: items) == macOS)
        #expect(Catalog.selectionKeys(for: "macOS", items: items) == macOS)
        #expect(Catalog.selectionKeys(for: "feature:macos-extras", items: items) == extras)
        #expect(Catalog.selectionKeys(for: "feature:macos-e", items: items) == extras)
        #expect(Catalog.selectionKeys(for: "feature:mac", items: items) == macOS.union(extras))
    }

    @Test
    func aPrefixOfSeveralKeysStaysAmbiguous() {
        let items = Catalog.items(featureStatuses: [])
        let matches = ["feature:git-tools", "feature:github-tools", "feature:gitlab-tools"]

        #expect(Catalog.selectionKeys(for: "feature:git", items: items) == Set(matches))
        #expect(throws: Catalog.AmbiguousSelectionError(token: "feature:git", matches: matches)) {
            try Catalog.parseSelection("feature:git", items: items)
        }
        #expect(Catalog.selectionKeys(for: "git", items: items) == ["feature:git-tools"])
    }

    /// The status of a local package carries the `host` block of its installed
    /// manifest, so the selection never reads the file again.
    @Test
    func anInstalledManifestAddsItsNames() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("feature-selection-\(UUID().uuidString)", isDirectory: true)
        let directoryURL = rootURL.appendingPathComponent("sample-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try Data(
            #"""
            {"schemaVersion":2,"id":"sample-tools","executable":"sample","tools":[],
             "toolNamePrefixes":["probe."],"discoversToolsAtRuntime":true,
             "host":{"selectionAliases":["specimen"],"legacyIDs":["old-sample"]}}
            """#.utf8
        ).write(to: directoryURL.appendingPathComponent(SwiftFeatureRegistry.manifestFilename))
        // Never run: it only makes the package available.
        try FileManager.default.createSymbolicLink(
            at: directoryURL.appendingPathComponent("sample"),
            withDestinationURL: URL(fileURLWithPath: "/bin/sh")
        )
        let record = try #require(
            SwiftFeatureRegistry.featureRecord(id: "sample-tools", searchRoots: [rootURL])
        )
        let installed = SwiftFeatureRuntime.status(from: record, tools: [])
        try FileManager.default.removeItem(at: rootURL)

        let items = Catalog.items(featureStatuses: [installed])

        for reference in ["specimen", "old-sample", "feature:old-sample"] {
            #expect(
                Catalog.selectionKeys(for: reference, items: items) == ["feature:sample-tools"],
                "\(reference)"
            )
        }
    }

    /// `feature.list` reports the same JSON as before: the declaration a
    /// status carries is not encoded, and it survives the tool discovery.
    @Test
    func theCarriedDeclarationIsNotPartOfTheStatus() async throws {
        let declaration = SwiftFeatureHostDeclaration(selectionAliases: ["specimen"])
        let runtime = SwiftFeatureRuntime(features: [
            SwiftFeatureBundle(
                id: "sample-tools",
                executableURL: URL(fileURLWithPath: "/nonexistent/sample-tools"),
                tools: [],
                toolNamePrefixes: ["probe."],
                manifestHost: declaration
            )
        ])

        for discoverRuntimeTools in [false, true] {
            let statuses = await runtime.featureStatuses(discoverRuntimeTools: discoverRuntimeTools)
            let status = try #require(statuses.first)
            #expect(status.hostDeclaration == declaration)

            let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(status))
            let keys = Set((encoded as? [String: Any] ?? [:]).keys)
            #expect(keys == [
                "id", "source", "isCore", "editable", "adoptable", "enabled", "available", "executablePath",
                "tools", "toolNamePrefixes", "toolNameAliases", "discoversToolsAtRuntime", "toolCount"
            ])
            let decoded = try JSONDecoder().decode(SwiftFeatureStatus.self, from: JSONEncoder().encode(status))
            #expect(decoded.hostDeclaration == nil)
            #expect(decoded.id == status.id)
        }
        await runtime.shutdown()
    }

    /// A feature runs its own code, whether it is installed or only listed by
    /// the catalog of a host without a feature runtime.
    @Test
    func everyFeaturePackageRequiresWorkspaceAccess() {
        let items = Catalog.items(featureStatuses: [status(id: "sample-tools", prefix: "probe.")])
        let features = items.filter { $0.key.hasPrefix(Catalog.featurePackageKeyPrefix) }

        #expect(features.count == SwiftBundledFeatureCatalog.entries.count + 1)
        #expect(features.allSatisfy { $0.requiresWorkspaceAccess })
    }

    private func status(
        id: String,
        prefix: String
    ) -> SwiftFeatureStatus {
        SwiftFeatureStatus(
            id: id,
            displayName: nil,
            description: nil,
            source: .generated,
            enabled: true,
            available: true,
            executablePath: "/nonexistent/\(id)",
            manifestPath: nil,
            tools: [],
            toolNamePrefixes: [prefix],
            toolNameAliases: [],
            discoversToolsAtRuntime: true,
            build: nil,
            generated: nil,
            issue: nil
        )
    }
}
