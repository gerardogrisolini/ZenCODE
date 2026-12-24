//
//  SwiftFeaturePromotionCatalogTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
@testable import ZenCODERuntime
import ToolCore
import ZenPackageMetadata
import Testing

/// `feature.promote` and the generated catalog: it writes the bytes the
/// generator would, touches no other source file, and keeps the `host` block.
@Suite
struct SwiftFeaturePromotionCatalogTests {
    /// Taking any feature out of the catalog and promoting it again gives back
    /// the files of this repository, which the generator wrote.
    @Test
    func promotionWritesTheBytesOfTheGenerator() async throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        let expected = [
            try Data(contentsOf: packageRoot.appendingPathComponent(PromotionCheckout.declarativePath)),
            try Data(contentsOf: packageRoot.appendingPathComponent(PromotionCheckout.swiftPath))
        ]
        let runtime = SwiftFeatureRuntime(features: [])

        for metadata in ZenBundledFeatureCatalog.all {
            let others = try ZenBundledFeatureCatalog.all
                .filter { $0.id != metadata.id }
                .map { try ZenFeatureCatalogRecord(json: Data($0.declarationJSON.utf8)) }
            try checkout.writeCatalogs(others)
            let distributionURL = packageRoot
                .appendingPathComponent(metadata.sourceRelativePath, isDirectory: true)
                .appendingPathComponent(SwiftFeatureRegistry.distributionManifestFilename)

            let updates = try await runtime.preparePromotionCatalogUpdates(
                record: ZenFeatureCatalogRecord(json: Data(contentsOf: distributionURL)),
                rootURL: checkout.rootURL,
                overwrite: false
            )
            #expect(updates.map(\.data) == expected, "\(metadata.id)")
        }
    }

    @Test
    func aCatalogEntryIsReplacedOnlyWithOverwrite() async throws {
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        try checkout.writeCatalogs([record(id: "one", product: "one"), record(id: "two", product: "two")])
        let runtime = SwiftFeatureRuntime(features: [])

        await #expect(throws: DirectToolError.self) {
            _ = try await runtime.preparePromotionCatalogUpdates(
                record: record(id: "one", product: "one"), rootURL: checkout.rootURL, overwrite: false
            )
        }
        await #expect(throws: DirectToolError.self) {
            _ = try await runtime.preparePromotionCatalogUpdates(
                record: record(id: "one", product: "two"), rootURL: checkout.rootURL, overwrite: true
            )
        }

        let updates = try await runtime.preparePromotionCatalogUpdates(
            record: record(id: "one", product: "renamed"), rootURL: checkout.rootURL, overwrite: true
        )
        let expected = try ZenFeatureCatalogRenderer.render([
            record(id: "one", product: "renamed"),
            record(id: "two", product: "two")
        ])
        #expect(updates.map(\.data) == [expected.declarativeCatalog, expected.swiftCatalog])
    }

    /// The whole promotion of a Builder package, without building it.
    @Test
    func promotionPublishesTheHostBlockAndOnlyTheGeneratedCatalogs() async throws {
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        try checkout.writeSourceTree()
        try checkout.writeFeature(host: #"{"consentRequiredTools":["example.write"],"future":{"kept":true}}"#)
        try await checkout.commit()

        let report = try await checkout.promote()

        #expect(report.id == PromotionCheckout.featureID)
        #expect(
            try await checkout.changedPaths() == [
                PromotionCheckout.declarativePath,
                PromotionCheckout.swiftPath,
                PromotionCheckout.featurePath + "/Package.swift",
                PromotionCheckout.featurePath + "/Sources/Example/main.swift",
                PromotionCheckout.featurePath + "/" + SwiftFeatureRegistry.distributionManifestFilename
            ].sorted()
        )
        let expectedHost = #"{"consentRequiredTools":["example.write"],"future":{"kept":true}}"#
        #expect(try checkout.publishedHost() == expectedHost)
        #expect(try checkout.catalogsAreThoseOfTheGenerator())
    }

    /// Replacing a promoted feature keeps the published `host` keys its
    /// package does not declare; a key of its own replaces the published one,
    /// and the tools that need consent are those of both.
    @Test
    func replacingAPromotedFeatureMergesItsHostBlock() async throws {
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        try checkout.writeSourceTree()
        try checkout.writeFeature(host: #"{"consentRequiredTools":["example.write"]}"#)
        try await checkout.commit()
        _ = try await checkout.promote()
        try await checkout.commit()

        try checkout.writeFeature(host: nil, description: "Second version.")
        _ = try await checkout.promote(overwrite: true)
        #expect(try checkout.publishedHost() == #"{"consentRequiredTools":["example.write"]}"#)
        #expect(try checkout.catalogsAreThoseOfTheGenerator())
        try await checkout.commit()

        let steps: [(declared: String, published: String)] = [
            (
                #"{"selectionAliases":["ex"]}"#,
                #"{"consentRequiredTools":["example.write"],"selectionAliases":["ex"]}"#
            ),
            (
                #"{"consentRequiredTools":["example.other"],"selectionAliases":["new"]}"#,
                #"{"consentRequiredTools":["example.write","example.other"],"selectionAliases":["new"]}"#
            ),
            (
                #"{"consentRequiredTools":[],"selectionAliases":null}"#,
                #"{"consentRequiredTools":["example.write","example.other"],"selectionAliases":["new"]}"#
            )
        ]
        for (index, step) in steps.enumerated() {
            try checkout.writeFeature(host: step.declared, description: "Version \(index + 3).")
            _ = try await checkout.promote(overwrite: true)
            #expect(try checkout.publishedHost() == step.published, "\(step.declared)")
            #expect(try checkout.catalogsAreThoseOfTheGenerator())
            try await checkout.commit()
        }
    }

    /// The keys that count only in the catalog declare nothing in a
    /// `feature.json`: they are not published, those already published stay, and
    /// the report names the ones left out.
    @Test
    func catalogOnlyKeysOfTheSourceAreNotPublished() async throws {
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        try checkout.writeSourceTree()
        let catalogOnly = #""services":[{"kind":"mail.send","tool":"example.send"}],"#
            + #""supportDirectories":[{"path":"browser"}]"#
        try checkout.writeFeature(host: #"{"selectionAliases":["ex"],\#(catalogOnly)}"#)
        try await checkout.commit()

        let report = try await checkout.promote()

        #expect(try checkout.publishedHost() == #"{"selectionAliases":["ex"]}"#)
        #expect(try checkout.catalogsAreThoseOfTheGenerator())
        #expect(report.warnings.contains { $0.contains("not published: services, supportDirectories.") })

        // The value published by hand is the one that stays.
        let services = #""services":[{"kind":"mail.send","tool":"example.published"}]"#
        try checkout.publishHost(#"{\#(services)}"#)
        try await checkout.commit()
        _ = try await checkout.promote(overwrite: true)
        #expect(try checkout.publishedHost() == #"{"selectionAliases":["ex"],\#(services)}"#)

        // With no such key there is nothing to report.
        try await checkout.commit()
        try checkout.writeFeature(host: #"{"selectionAliases":["new"],"services":null}"#)
        let last = try await checkout.promote(overwrite: true)
        #expect(try checkout.publishedHost() == #"{"selectionAliases":["new"],\#(services)}"#)
        #expect(!last.warnings.contains { $0.contains("not published") })
    }

    /// The published block is that of the feature, wherever it is promoted to:
    /// a new directory does not lose it, and that of another feature is not it.
    @Test
    func thePublishedHostBlockFollowsTheFeatureNotTheDirectory() async throws {
        let checkout = try PromotionCheckout()
        defer { checkout.remove() }
        try checkout.writeSourceTree()
        try checkout.writeFeature(host: #"{"consentRequiredTools":["example.write"]}"#)
        let otherPath = "Sources/Features/OtherTools"
        try checkout.git.write(
            otherPath + "/" + SwiftFeatureRegistry.distributionManifestFilename,
            #"{"id":"other-tools","host":{"consentRequiredTools":["other.write"],"selectionAliases":["other"]}}"#
        )
        try await checkout.commit()
        _ = try await checkout.promote()
        try await checkout.commit()
        try checkout.writeFeature(host: nil)

        for path in ["Sources/Features/Moved", otherPath] {
            _ = try await checkout.promote(overwrite: true, directory: path)
            #expect(try checkout.publishedHost(in: path) == #"{"consentRequiredTools":["example.write"]}"#, "\(path)")
            try await checkout.commit()
        }
    }

    private func record(id: String, product: String) throws -> ZenFeatureCatalogRecord {
        try ZenFeatureCatalogRecord(object: [
            "id": id,
            "productName": product,
            "sourceRelativePath": "Sources/Features/\(id)",
            "isInstalledOnLinux": true
        ] as [String: Any])
    }
}

/// A throwaway ZenCODE checkout and, outside it, a feature root with one
/// Builder package.
private struct PromotionCheckout {
    static let featureID = "example-tools"
    static let featurePath = "Sources/Features/ExampleTools"
    static let declarativePath = "Sources/ZenPackageMetadata/feature-catalog.json"
    static let swiftPath = "Sources/ZenPackageMetadata/ZenBundledFeatureCatalog.swift"

    let git: MemoryWorkStateGitFixture
    let featureRootURL: URL

    var rootURL: URL { git.directory }

    init() throws {
        git = try MemoryWorkStateGitFixture.temporary()
        featureRootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("feature-promotion-\(UUID().uuidString)", isDirectory: true)
    }

    func remove() {
        git.remove()
        try? FileManager.default.removeItem(at: featureRootURL)
    }

    func writeCatalogs(_ records: [ZenFeatureCatalogRecord]) throws {
        let catalogs = try ZenFeatureCatalogRenderer.render(records)
        try git.write(Self.declarativePath, String(decoding: catalogs.declarativeCatalog, as: UTF8.self))
        try git.write(Self.swiftPath, String(decoding: catalogs.swiftCatalog, as: UTF8.self))
    }

    func writeSourceTree() throws {
        try git.write("Package.swift", "// swift-tools-version: 6.4\n")
        try git.write("Sources/ZenCODERuntime/Runtime.swift", "\n")
        try writeCatalogs([])
    }

    func writeFeature(host: String?, description: String = "An example.") throws {
        let directoryURL = featureRootURL.appendingPathComponent(Self.featureID, isDirectory: true)
        let sourcesURL = directoryURL.appendingPathComponent("Sources/Example", isDirectory: true)
        try FileManager.default.createDirectory(at: sourcesURL, withIntermediateDirectories: true)
        try Data("print(1)\n".utf8).write(to: sourcesURL.appendingPathComponent("main.swift"))
        try Data(
            """
            // swift-tools-version: 6.4
            import PackageDescription

            let package = Package(
                name: "\(Self.featureID)",
                dependencies: [
                    // zencode:package-path
                    .package(name: "ZenCODE", path: "/nonexistent")
                ],
                targets: [
                    .executableTarget(
                        name: "\(Self.featureID)",
                        path: "Sources/Example",
                        swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")]
                    )
                ]
            )

            """.utf8
        ).write(to: directoryURL.appendingPathComponent("Package.swift"))
        let host = host.map { #","host":\#($0)"# } ?? ""
        try Data(
            #"""
            {"schemaVersion":2,"id":"\#(Self.featureID)","description":"\#(description)",
            "executable":".build/release/\#(Self.featureID)","enabled":false,"tools":[],
            "toolNamePrefixes":["example."],"discoversToolsAtRuntime":true,
            "build":{"system":"swiftpm","packagePath":".","product":"\#(Self.featureID)"},
            "generated":{"by":"ZenCODE","promotionReady":true}\#(host)}
            """#.utf8
        ).write(to: directoryURL.appendingPathComponent(SwiftFeatureRegistry.manifestFilename))
    }

    func commit() async throws {
        if !FileManager.default.fileExists(atPath: rootURL.appendingPathComponent(".git").path) {
            try await git.initialize()
        }
        try await git.commitAll("Fixture", at: "2026-12-24T10:00:00+0100")
    }

    func promote(
        overwrite: Bool = false,
        directory: String = Self.featurePath
    ) async throws -> SwiftFeaturePromotionReport {
        try await SwiftFeatureRuntime(featureSearchRoots: [featureRootURL]).promoteFeature(arguments: [
            "id": Self.featureID,
            "checkoutPath": rootURL.path,
            "directory": directory,
            "linux": true,
            "build": false,
            "overwrite": overwrite
        ])
    }

    /// Replaces the `host` block of the published declaration, as an edit by
    /// hand followed by the generator does.
    func publishHost(_ host: String) throws {
        var declaration = try #require(
            JSONSerialization.jsonObject(with: distributionData(in: Self.featurePath)) as? [String: Any]
        )
        declaration["host"] = try JSONSerialization.jsonObject(with: Data(host.utf8))
        let data = try JSONSerialization.data(withJSONObject: declaration, options: [.sortedKeys])
        try git.write(
            Self.featurePath + "/" + SwiftFeatureRegistry.distributionManifestFilename,
            String(decoding: data, as: UTF8.self)
        )
        try writeCatalogs([ZenFeatureCatalogRecord(json: data)])
    }

    func changedPaths() async throws -> [String] {
        try await git.git(["status", "--short", "--untracked-files=all"])
            .split(whereSeparator: \.isNewline)
            .map { String($0.dropFirst(3)) }
            .sorted()
    }

    private func distributionData(in path: String) throws -> Data {
        try Data(
            contentsOf: rootURL
                .appendingPathComponent(path, isDirectory: true)
                .appendingPathComponent(SwiftFeatureRegistry.distributionManifestFilename)
        )
    }

    /// The published `host` block as compact JSON with sorted keys.
    func publishedHost(in path: String = Self.featurePath) throws -> String? {
        let value = try JSONDecoder().decode(JSONValue.self, from: distributionData(in: path))
        return value.objectValue?["host"]?.compactString(sortedKeys: true)
    }

    func catalogsAreThoseOfTheGenerator() throws -> Bool {
        let catalogs = try ZenFeatureCatalogRenderer.render([ZenFeatureCatalogRecord(json: distributionData(in: Self.featurePath))])
        return try Data(contentsOf: rootURL.appendingPathComponent(Self.declarativePath)) == catalogs.declarativeCatalog
            && Data(contentsOf: rootURL.appendingPathComponent(Self.swiftPath)) == catalogs.swiftCatalog
    }
}
