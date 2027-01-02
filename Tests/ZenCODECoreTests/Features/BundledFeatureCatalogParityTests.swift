//
//  BundledFeatureCatalogParityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import ToolCore
@testable import ZenPackageMetadata
import Testing

@Suite
struct BundledFeatureCatalogParityTests {
    @Test
    func runtimeDefinitionsUseStableDistributionIdentity() {
        let definitionsByID = Dictionary(
            uniqueKeysWithValues: SwiftFeatureRuntime.bundledFeatureDefinitions().map { ($0.id, $0) }
        )

        #expect(definitionsByID.count == ZenBundledFeatureCatalog.all.count)
        for feature in ZenBundledFeatureCatalog.all {
            let definition = definitionsByID[feature.id]
            #expect(definition?.executableName == feature.productName)
            #expect(definition?.sourceRelativePath == feature.sourceRelativePath)
        }
        #expect(
            definitionsByID.values
                .filter(\.supportsPersistentSession)
                .map(\.id)
                .sorted() == ["debug-tools", "macos-tools", "xcode-tools"]
        )
    }

    @Test
    func sourcePathsAndPackageProductsMatchDistributionCatalog() throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)

        for feature in ZenBundledFeatureCatalog.all {
            let featurePackageURL = packageRoot
                .appendingPathComponent(feature.sourceRelativePath, isDirectory: true)
            let manifestURL = featurePackageURL.appendingPathComponent("Package.swift")
            #expect(
                FileManager.default.fileExists(
                    atPath: manifestURL.path
                )
            )

            let manifest = try String(contentsOf: manifestURL, encoding: .utf8)
            #expect(
                manifest.contains(
                    "\(SwiftFeatureRuntime.zenPackagePathMarker)\n        .package(name: \"ZenCODE\", path: \"../../..\")"
                )
            )

            let products = try dumpedPackageProducts(at: featurePackageURL)
            #expect(products.executable.contains(feature.productName))
        }
    }

    @Test
    func rootPackageDoesNotDeclareOptionalFeatureProducts() throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let rootProducts = try dumpedPackageProducts(at: packageRoot).all
        let featureProducts = Set(ZenBundledFeatureCatalog.all.map(\.productName))

        #expect(rootProducts.isDisjoint(with: featureProducts))
    }

    @Test
    func xcodeImplementationIsPackageOwnedAndAbsentFromRootGraph() throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let rootManifest = try String(
            contentsOf: packageRoot.appendingPathComponent("Package.swift"),
            encoding: .utf8
        )
        #expect(!rootManifest.contains("XcodeToolsFeature"))

        let coreRoot = packageRoot.appendingPathComponent("Sources/ZenCODERuntime", isDirectory: true)
        for relativePath in [
            "ZenCODE/Support/LinuxXcodeToolCompatibility.swift",
            "Support/Compatibility/LinuxXcodeToolCompatibility.swift"
        ] {
            let legacyShim = coreRoot.appendingPathComponent(relativePath)
            #expect(!FileManager.default.fileExists(atPath: legacyShim.path))
        }
        #expect(
            !FileManager.default.fileExists(
                atPath: packageRoot.appendingPathComponent("Sources/XcodeToolsFeature").path
            )
        )

        let featureManifest = try String(
            contentsOf: packageRoot.appendingPathComponent(
                "Sources/Features/XcodeTools/Package.swift"
            ),
            encoding: .utf8
        )
        #expect(featureManifest.contains("name: \"XcodeToolsFeature\""))
        #expect(featureManifest.contains("dependencies: [\"XcodeToolsFeature\"]"))

        let rootSourceDirectories = [
            "Sources/ZenCODECore",
            "Sources/ZenCODERuntime",
            "Sources/ZenPackageMetadata",
            "Sources/zen",
            "Sources/FeatureKit",
            "Sources/FeatureMCPBridgeKit",
            "Sources/LocalToolsSupport",
            "Sources/ToolCore"
        ]
        for relativePath in rootSourceDirectories {
            let sourceRoot = packageRoot.appendingPathComponent(relativePath, isDirectory: true)
            for sourceURL in swiftSourceFiles(below: sourceRoot) {
                let source = try String(contentsOf: sourceURL, encoding: .utf8)
                #expect(
                    !source.contains("import XcodeToolsFeature"),
                    "Root source imports package-owned Xcode implementation: \(sourceURL.path)"
                )
            }
        }
    }

    @Test
    func linuxInstallationEligibilityIsCatalogDrivenAndExcludesMacOSOnlyFeatures() throws {
        // Features whose integration only exists on macOS. Keeping the list
        // explicit means dropping a platform gate, or adding a macOS-only
        // feature without one, both fail here instead of silently shipping an
        // uninstallable package to Linux users.
        let macOSOnlyIDs: Set<String> = ["gpt-live-tools", "macos-tools", "xcode-tools"]
        let linuxProducts = Set(ZenBundledFeatureCatalog.linuxInstallerProductNames)
        let linuxFeatureIDs = Set(
            ZenBundledFeatureCatalog.all
                .filter(\.isInstalledOnLinux)
                .map(\.id)
        )
        let allFeatureIDs = Set(ZenBundledFeatureCatalog.all.map(\.id))

        for id in macOSOnlyIDs {
            let feature = try #require(ZenBundledFeatureCatalog.feature(id: id))
            #expect(!feature.isInstalledOnLinux)
            #expect(!linuxProducts.contains(feature.productName))
        }
        #expect(linuxFeatureIDs == allFeatureIDs.subtracting(macOSOnlyIDs))
        #expect(linuxProducts.contains("swift-tools-feature"))
    }

    @Test
    func standaloneCIMatrixIsPerPlatformAndPreservesLinuxEligibility() throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let scratchPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-feature-ci-matrix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchPath, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchPath) }

        let generator = scratchPath.appendingPathComponent("feature-ci-matrix")
        _ = try runProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: [
                "swiftc",
                "Sources/ZenPackageMetadata/ZenBundledFeatureCatalog.swift",
                "Scripts/FeatureCIMatrix.swift",
                "-o", generator.path
            ],
            currentDirectoryURL: packageRoot
        )
        func generate(_ arguments: [String]) throws -> Data {
            try runProcess(
                executableURL: generator,
                arguments: arguments,
                currentDirectoryURL: packageRoot
            )
        }

        let allFeatures = ZenBundledFeatureCatalog.all
        let linuxFeatures = allFeatures.filter(\.isInstalledOnLinux)

        // Linux: one entry per feature installed on Linux, in the Swift container.
        let linuxEntries = try matrixEntries(from: generate(["--platform", "linux"]))
        #expect(linuxEntries.count == linuxFeatures.count)
        for feature in allFeatures {
            let entries = linuxEntries.filter { $0["feature"] == feature.id }
            #expect(entries.count == (feature.isInstalledOnLinux ? 1 : 0))
            for linux in entries {
                #expect(linux["platform"] == "linux")
                #expect(linux["os"] == "ubuntu-24.04")
                #expect(linux["container"] == "swift:6.4-noble")
                #expect(linux["product"] == feature.productName)
                #expect(linux["packagePath"] == feature.sourceRelativePath)
            }
        }

        // macOS: one entry per feature, on the xcode-27 runner without a container.
        let macOSEntries = try matrixEntries(from: generate(["--platform", "macos"]))
        #expect(macOSEntries.count == allFeatures.count)
        for feature in allFeatures {
            let entries = macOSEntries.filter { $0["feature"] == feature.id }
            #expect(entries.count == 1)
            let macOS = try #require(entries.first)
            #expect(macOS["platform"] == "macos")
            #expect(macOS["os"] == "xcode-27")
            #expect(macOS["container"] == "")
            #expect(macOS["product"] == feature.productName)
            #expect(macOS["packagePath"] == feature.sourceRelativePath)
        }

        // macOS as TSV: the single macOS job loops over these rows.
        let tsv = String(
            decoding: try generate(["--platform", "macos", "--format", "tsv"]),
            as: UTF8.self
        )
        #expect(tsv.hasSuffix("\n"))
        #expect(
            tsv.dropLast().components(separatedBy: "\n")
                == allFeatures.map { "\($0.id)\t\($0.productName)\t\($0.sourceRelativePath)" }
        )
    }

    @Test
    func nativeAndStaticallyDeclaredBundledToolsHaveExplicitPresentations() {
        let nativeDescriptors = DirectToolCatalog.baseDescriptors
        let missingNative = nativeDescriptors
            .filter { $0.presentation == nil }
            .map(\.name)
        #expect(missingNative.isEmpty)

        let staticBundledDescriptors = SwiftFeatureRuntime
            .bundledFeatureDefinitions()
            .filter { !$0.discoversToolsAtRuntime }
            .flatMap(\.tools)
        let missingBundled = staticBundledDescriptors
            .filter { $0.presentation == nil }
            .map(\.name)
        #expect(missingBundled.isEmpty)
    }

    /// The generated install manifest is only valid when it declares tools or
    /// discovers them at runtime; otherwise installing or updating the
    /// optional feature always fails validation.
    @Test
    func everyOptionalFeatureDeclaresOrDiscoversTools() {
        let toollessIDs = SwiftFeatureRuntime
            .bundledFeatureDefinitions()
            .filter { !$0.isCore && !$0.discoversToolsAtRuntime && $0.tools.isEmpty }
            .map(\.id)
        #expect(toollessIDs.isEmpty)
    }

    /// The name shown in the setup Features menu and written to the installed
    /// `feature.json` keeps brand casing instead of capitalizing the ID.
    @Test
    func optionalFeatureDisplayNamesKeepBrandCasing() {
        let displayNames = Dictionary(
            uniqueKeysWithValues: ZenBundledFeatureCatalog.all.map {
                ($0.id, SwiftFeatureRuntime.adoptedDisplayName(for: $0.id))
            }
        )
        #expect(displayNames["macos-tools"] == "macOS")
        #expect(displayNames["xcode-tools"] == "Xcode")
        #expect(displayNames["git-tools"] == "Git")
    }

    /// `swift test` checks what `GenerateFeatureCatalog --check` does: both
    /// generated files come from the per-package declarations.
    @Test
    func generatedCatalogsMatchThePerPackageDeclarations() throws {
        let packageRoot = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let metadataRoot = packageRoot.appendingPathComponent("Sources/ZenPackageMetadata", isDirectory: true)
        let catalogs = try ZenFeatureCatalogRenderer.render(distributionRecords(packageRoot: packageRoot))

        #expect(
            try Data(contentsOf: metadataRoot.appendingPathComponent(ZenBundledFeatureCatalog.declarativeCatalogFilename))
                == catalogs.declarativeCatalog
        )
        #expect(
            try Data(contentsOf: metadataRoot.appendingPathComponent("ZenBundledFeatureCatalog.swift"))
                == catalogs.swiftCatalog
        )
    }

    /// Decoding ignores unknown keys, so a misspelled one would silently drop a
    /// consent rule: what the declaration says must survive the typed model.
    @Test
    func hostDeclarationsAreFullyUnderstoodByTheRuntime() throws {
        for metadata in ZenBundledFeatureCatalog.all {
            let declaration = try #require(
                try JSONSerialization.jsonObject(with: Data(metadata.declarationJSON.utf8)) as? [String: Any]
            )
            let host = try SwiftBundledFeatureCatalog.entry(for: metadata).host
            guard let declared = declaration["host"] else {
                #expect(host == nil)
                continue
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            #expect(
                try JSONValue(jsonObject: declared).jsonData(outputFormatting: encoder.outputFormatting)
                    == encoder.encode(host),
                "The host block of \(metadata.id) has a key or a value the runtime does not read."
            )
        }
    }

    @Test
    func catalogLiteralsEscapeEveryJSONCharacter() {
        #expect(ZenFeatureCatalogRenderer.literal(#"{"a":"b\n"}"#) == #""{\"a\":\"b\\n\"}""#)
        #expect(ZenFeatureCatalogRenderer.literal("\\(x) \n\r\u{07} è") == #""\\(x) \n\r\u{7} è""#)
    }

    private func distributionRecords(packageRoot: URL) throws -> [ZenFeatureCatalogRecord] {
        try ZenBundledFeatureCatalog.all.map { feature in
            try ZenFeatureCatalogRecord(
                json: Data(
                    contentsOf: packageRoot
                        .appendingPathComponent(feature.sourceRelativePath, isDirectory: true)
                        .appendingPathComponent(SwiftFeatureRegistry.distributionManifestFilename)
                )
            )
        }
    }

    private func dumpedPackageProducts(at packageRoot: URL) throws -> DumpedPackageProducts {
        let environment = ProcessInfo.processInfo.environment

        let scratchPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-dump-package-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: scratchPath)
        }

        let data = try runProcess(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: [
                "swift",
                "package",
                // The manifests are our own, and under `local.exec` SwiftPM cannot start its sandbox.
                "--disable-sandbox",
                "--scratch-path",
                scratchPath.path,
                "dump-package"
            ],
            currentDirectoryURL: packageRoot,
            environment: environment
        )
        let object = try JSONSerialization.jsonObject(with: data)
        let package = try #require(object as? [String: Any])
        let products = try #require(package["products"] as? [[String: Any]])
        return DumpedPackageProducts(
            all: Set(products.compactMap { $0["name"] as? String }),
            executable: Set(products.compactMap { product in
                guard let name = product["name"] as? String,
                      let type = product["type"] as? [String: Any],
                      type.keys.contains("executable") else {
                    return nil
                }
                return name
            })
        )
    }

    private func swiftSourceFiles(below root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return enumerator.compactMap { value in
            guard let url = value as? URL,
                  url.pathExtension == "swift" else {
                return nil
            }
            return url
        }
    }

    private func matrixEntries(from data: Data) throws -> [[String: String]] {
        let matrix = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(matrix["include"] as? [[String: String]])
    }

    private func runProcess(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL,
        environment: [String: String]? = nil
    ) throws -> Data {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        // Not in the output: a warning of SwiftPM would make the JSON unreadable.
        process.standardError = FileHandle.standardError
        try process.run()
        // Drain the pipe before waiting. `swift package dump-package` emits a
        // full manifest JSON document, which can exceed a pipe buffer and
        // otherwise leave both processes waiting on one another.
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errorText = String(decoding: outputData, as: UTF8.self)
            throw CatalogProcessError(
                executable: executableURL.path,
                status: process.terminationStatus,
                errorText: errorText
            )
        }
        return outputData
    }

    private struct CatalogProcessError: LocalizedError {
        let executable: String
        let status: Int32
        let errorText: String

        var errorDescription: String? {
            "\(executable) exited with status \(status): \(errorText)"
        }
    }

    private struct DumpedPackageProducts {
        let all: Set<String>
        let executable: Set<String>
    }
}
