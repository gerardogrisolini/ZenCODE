//
//  SwiftFeatureHostDeclarationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
@testable import ZenCODERuntime
import ToolCore
import ZenPackageMetadata
import Testing

/// The `host` block: its wire format, the rule that combines the installed
/// manifest with the catalog, and what the catalog declares today.
@Suite
struct SwiftFeatureHostDeclarationTests {
    private typealias Host = SwiftFeatureHostDeclaration

    // MARK: - Wire format

    @Test
    func unknownKeysAreIgnoredAndEmptyFieldsAreNotEncoded() throws {
        let host = try JSONDecoder().decode(
            Host.self,
            from: Data(#"{"consentRequiredTools":["x.write"],"future":{"a":1},"profiles":[]}"#.utf8)
        )
        #expect(host == Host(consentRequiredTools: ["x.write"]))
        #expect(try JSONEncoder().encode(host) == Data(#"{"consentRequiredTools":["x.write"]}"#.utf8))
        #expect(try JSONEncoder().encode(Host()) == Data("{}".utf8))
    }

    @Test
    func aFieldOfTheWrongTypeIsAnErrorAndNotAMissingConsentRule() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Host.self, from: Data(#"{"consentRequiredTools":"x.write"}"#.utf8))
        }
    }

    @Test
    func manifestKeepsItsHostBlockAndOmitsAMissingOne() throws {
        let plain = try manifest(host: nil)
        #expect(plain.host == nil)
        #expect(try encodedKeys(plain).contains("host") == false)

        let declared = try manifest(host: #"{"selectionAliases":["ex"],"legacyIDs":["old"]}"#)
        #expect(declared.host == Host(selectionAliases: ["ex"], legacyIDs: ["old"]))
        let reloaded = try JSONDecoder().decode(SwiftFeatureManifest.self, from: JSONEncoder().encode(declared))
        #expect(reloaded.host == declared.host)
    }

    // MARK: - Resolution

    @Test
    func aFeatureWithoutItsOwnBlockUsesTheCatalog() throws {
        let entry = try #require(SwiftBundledFeatureCatalog.entries.first { $0.host != nil })
        #expect(SwiftBundledFeatureCatalog.host(forFeatureID: entry.metadata.id) == entry.host)
        #expect(bundle(id: entry.metadata.id, host: nil).host == entry.host)
        #expect(SwiftBundledFeatureCatalog.host(forFeatureID: "unknown-feature") == nil)
    }

    @Test
    func aManifestReplacesTheCatalogExceptForCatalogOnlyFields() throws {
        let entry = try #require(
            SwiftBundledFeatureCatalog.entries.first { $0.host?.applicationUsageDescriptions.isEmpty == false }
        )
        let declared = Host(
            selectionAliases: ["mine"],
            services: [Host.Service(kind: "mail.send", tool: "local.mail")],
            profiles: [Host.Profile(role: "developer", instructions: "Obey the feature.")],
            applicationUsageDescriptions: ["NSCameraUsageDescription": "Because."],
            supportDirectories: [Host.SupportDirectory(path: "memory")],
            toolFileAccess: ["local.write": ToolFileAccess(editsFilesWhen: [])]
        )

        let bundled = try #require(bundle(id: entry.metadata.id, host: declared).host)
        #expect(bundled.selectionAliases == ["mine"])
        #expect(bundled.services == entry.host?.services)
        #expect(bundled.profiles == entry.host?.profiles)
        #expect(bundled.applicationUsageDescriptions == entry.host?.applicationUsageDescriptions)
        #expect(bundled.supportDirectories == entry.host?.supportDirectories)
        #expect(bundled.toolFileAccess == entry.host?.toolFileAccess)

        #expect(bundle(id: "local-feature", host: declared).host == Host(selectionAliases: ["mine"]))
    }

    @Test
    func anInstalledManifestReachesTheRecordAndTheBundle() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("feature-host-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let directoryURL = rootURL.appendingPathComponent("example", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try manifestData(host: #"{"consentRequiredTools":["example.write"]}"#)
            .write(to: directoryURL.appendingPathComponent(SwiftFeatureRegistry.manifestFilename))

        let record = try #require(SwiftFeatureRegistry.featureRecord(id: "example", searchRoots: [rootURL]))
        #expect(record.host == Host(consentRequiredTools: ["example.write"]))
        #expect(SwiftFeatureBundle(record: record, source: .generated, isCore: false).host == record.host)
    }

    /// An installed copy holds no `host` block of its own, so it follows the
    /// catalog, and the block of the source does not make it look outdated.
    @Test
    func installingAFeatureLeavesItsHostBlockToTheCatalog() async throws {
        let entry = try #require(SwiftBundledFeatureCatalog.entries.first { $0.host != nil })
        let packageRootURL = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let featureRootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("feature-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: featureRootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: featureRootURL) }
        let runtime = SwiftFeatureRuntime(featureSearchRoots: [featureRootURL])

        let package = try await runtime.materializeFeaturePackage(
            definition: entry.definition,
            sourceDirectoryURL: packageRootURL.appendingPathComponent(entry.metadata.sourceRelativePath),
            zenPackageRootURL: packageRootURL,
            displayName: "Example",
            enabled: true
        )

        let manifest = try JSONDecoder().decode(
            SwiftFeatureManifest.self,
            from: Data(contentsOf: package.manifestURL)
        )
        #expect(manifest.host == nil)
        let record = try #require(
            SwiftFeatureRegistry.featureRecord(id: entry.metadata.id, searchRoots: [featureRootURL])
        )
        #expect(record.host == entry.host)
        let feature = try #require(await runtime.optionalFeatures().first { $0.id == entry.metadata.id })
        #expect(feature.installed)
        #expect(
            try await runtime.isOptionalFeatureUpdateAvailable(feature, zenPackageRootURL: packageRootURL) == false
        )
    }

    // MARK: - Consent

    @Test
    func consentRulesOfTheCatalogCannotBeRemovedByAManifest() {
        let catalog: Set<String> = ["git.push", "git.restore", "macos.run", "desktop.run"]
        #expect(SwiftBundledFeatureCatalog.consentRequiredToolNames == catalog)
        #expect(
            SwiftBundledFeatureCatalog.consentRequiredToolNames(including: [
                bundle(id: "git-tools", host: Host()),
                bundle(id: "local-feature", host: Host(consentRequiredTools: ["local.write"]), prefix: "local.")
            ]) == catalog.union(["local.write"])
        )
    }

    /// A manifest gates the tools its own feature serves only: a misspelled or
    /// foreign name gates nothing of anybody else.
    @Test
    func aManifestGatesOnlyTheToolsOfItsFeature() {
        let declared = Host(consentRequiredTools: ["sample.write", "sample.listed", "other.read", "smaple.run"])
        let listed = SwiftFeatureBundle(
            id: "sample-tools",
            executableURL: URL(fileURLWithPath: "/nonexistent/sample-tools"),
            tools: [ToolDescriptor(name: "sample.listed", description: "D", inputSchema: "{}")],
            toolNameAliases: ["sample.write"],
            manifestHost: declared
        )

        #expect(
            SwiftBundledFeatureCatalog.consentRequiredToolNames(including: [listed])
                == SwiftBundledFeatureCatalog.consentRequiredToolNames.union(["sample.write", "sample.listed"])
        )
    }

    // MARK: - Live frames

    /// A feature installed before it declared its contract, without a block of
    /// its own, is still known to share the screen.
    @Test
    func theCatalogKnowsTheToolsThatShareLiveFrames() throws {
        let tools = SwiftBundledFeatureCatalog.entries.flatMap { $0.host?.liveFrameTools ?? [] }
        #expect(tools == ["macos.screen"])
        #expect(bundle(id: "macos-tools", host: nil).host?.liveFrameTools == tools)
        #expect(bundle(id: "macos-tools", host: Host(liveFrameTools: ["x.share"])).host?.liveFrameTools == ["x.share"])

        let host = Host(liveFrameTools: ["x.share"])
        #expect(try JSONEncoder().encode(host) == Data(#"{"liveFrameTools":["x.share"]}"#.utf8))
        #expect(try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(host)) == host)
    }

    // MARK: - Selection

    @Test
    func earlierIDsStaySelectableAsBareIDsAndPackageKeys() {
        let host = Host(selectionAliases: ["ex"], legacyIDs: ["old-tools"])
        #expect(host.selectionReferences == ["ex", "old-tools", "feature:old-tools"])
        // The removed desktop package is not an earlier ID: a grant of it must
        // not turn into a grant of the unified feature.
        #expect(featureIDsByLegacyID == ["macOS": "macos-tools"])
    }

    /// An alias or an earlier ID that named two features would be ambiguous.
    @Test
    func selectionReferencesAreUniqueAcrossTheCatalog() {
        let references = SwiftBundledFeatureCatalog.entries.flatMap { entry in
            [entry.metadata.id] + (entry.host?.selectionReferences ?? [])
        }
        #expect(Set(references).count == references.count)
    }

    // MARK: - Profiles

    /// The features each recommended profile has by default are the ones the
    /// catalog assigns to its role.
    @Test(arguments: AgentProfileRole.allCases)
    func contributionsMatchTheDefaultToolsOfTheRole(role: AgentProfileRole) throws {
        let profile = try #require(AgentProfileStore.defaultProfiles().first { $0.role == role })
        let prefix = TerminalToolSelectionCatalog.featurePackageKeyPrefix
        let defaultFeatureIDs = profile.tools
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .map { featureIDsByLegacyID[$0] ?? $0 }

        #expect(
            SwiftBundledFeatureCatalog.profileContributions(for: role).map(\.featureID).sorted()
                == defaultFeatureIDs.sorted()
        )
    }

    /// The contributed lines appear in the recommended instructions right after
    /// the title of their section, on every platform.
    @Test(arguments: AgentProfileRole.allCases)
    func contributedInstructionsOpenTheirSectionOfTheProfile(role: AgentProfileRole) throws {
        let instructions = try #require(
            AgentProfileStore.defaultProfiles().first { $0.role == role }?.instructions
        )
        let contributions = SwiftBundledFeatureCatalog.profileContributions(
            for: role,
            includingUnsupportedPlatforms: true
        )
        for contribution in contributions {
            guard let added = contribution.instructions else { continue }
            let section = try #require(contribution.section)
            #expect(instructions.contains("\n\n\(section):\n\(added)\n"))
        }
    }

    @Test
    func contributionsOfAnUnsupportedPlatformAreListedOnlyOnRequest() {
        let all = SwiftBundledFeatureCatalog.profileContributions(for: .generic, includingUnsupportedPlatforms: true)
        #expect(all.map(\.featureID) == ["macos-tools", "web-tools"])
        #if os(macOS)
        #expect(SwiftBundledFeatureCatalog.profileContributions(for: .generic) == all)
        #else
        #expect(SwiftBundledFeatureCatalog.profileContributions(for: .generic).map(\.featureID) == ["web-tools"])
        #endif
    }

    // MARK: - Services

    @Test
    func servicesAreFoundByKindAmongTheGivenFeatures() throws {
        let mail = Host.Service(
            kind: "mail.send",
            tool: "macos.mail",
            arguments: ["action": .string("send"), "confirm": .bool(true)]
        )
        #expect(
            SwiftBundledFeatureCatalog.catalogServiceProviders(ofKind: "mail.send")
                == [.init(featureID: "macos-tools", service: mail)]
        )

        // A service of an installed manifest is not one: services come from
        // the catalog only, so the host calls nothing a manifest adds.
        let local = Host.Service(kind: "mail.send", tool: "local.mail")
        let bundles = [
            bundle(id: "local-feature", host: Host(services: [local])),
            bundle(id: "macos-tools", host: Host(services: [local]))
        ]
        #expect(
            SwiftBundledFeatureCatalog.serviceProviders(ofKind: "mail.send", in: bundles)
                == [.init(featureID: "macos-tools", service: mail)]
        )
        #expect(SwiftBundledFeatureCatalog.serviceProviders(ofKind: "mail.send", in: []).isEmpty)
        #expect(SwiftBundledFeatureCatalog.serviceProviders(ofKind: "mail.read", in: bundles).isEmpty)
    }

    // MARK: - Application and support directory

    #if os(macOS)
    @Test
    func usageDescriptionsAreThoseOfTheApplicationBundle() {
        let info = ZenAppInstallation.applicationBundleInfo(version: "1.0.0", hasIcon: false)
        #expect(!SwiftBundledFeatureCatalog.applicationUsageDescriptions.isEmpty)
        for (key, description) in SwiftBundledFeatureCatalog.applicationUsageDescriptions {
            #expect(info[key] as? String == description)
        }
    }
    #endif

    /// Cleanup deletes the declared paths, so none may leave its directory.
    @Test
    func supportDirectoryPathsStayInsideTheSupportDirectory() {
        #expect(!SwiftBundledFeatureCatalog.supportDirectories.isEmpty)
        for directory in SwiftBundledFeatureCatalog.supportDirectories {
            let paths = [directory.path] + directory.cleanupGroups.flatMap(\.paths)
            for path in paths {
                let components = path.split(separator: "/", omittingEmptySubsequences: false)
                #expect(components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }, "\(path)")
            }
            let names = directory.archiveExcludedEntries + [directory.processLock?.entry].compactMap(\.self)
            #expect(names.allSatisfy { !$0.isEmpty && !$0.contains("/") })
        }
    }

    // MARK: - Fixtures

    /// The current ID of a renamed catalog feature, by each of its earlier IDs.
    private var featureIDsByLegacyID: [String: String] {
        Dictionary(
            uniqueKeysWithValues: SwiftBundledFeatureCatalog.entries.flatMap { entry in
                (entry.host?.legacyIDs ?? []).map { ($0, entry.metadata.id) }
            }
        )
    }

    private func bundle(id: String, host: Host?, prefix: String? = nil) -> SwiftFeatureBundle {
        SwiftFeatureBundle(
            id: id,
            executableURL: URL(fileURLWithPath: "/nonexistent/\(id)"),
            tools: [],
            toolNamePrefixes: prefix.map { [$0] } ?? [],
            manifestHost: host
        )
    }

    private func manifestData(host: String?) -> Data {
        let host = host.map { #","host":\#($0)"# } ?? ""
        return Data(
            #"{"schemaVersion":2,"id":"example","executable":"example","tools":[],"discoversToolsAtRuntime":true\#(host)}"#
                .utf8
        )
    }

    private func manifest(host: String?) throws -> SwiftFeatureManifest {
        try JSONDecoder().decode(SwiftFeatureManifest.self, from: manifestData(host: host))
    }

    private func encodedKeys(_ manifest: SwiftFeatureManifest) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any]
        return Set((object ?? [:]).keys)
    }
}
