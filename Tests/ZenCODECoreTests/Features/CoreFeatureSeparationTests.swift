//
//  CoreFeatureSeparationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The core knows generic contracts only: no optional feature is named in it,
//  and nothing in it builds on a feature package.
//

import Foundation
import Testing
import ZenPackageMetadata

@Suite
struct CoreFeatureSeparationTests {
    private static let coreSourceDirectories = [
        "ZenCODERuntime", "ZenCODECore", "ToolCore", "FeatureKit",
        "FeatureMCPBridgeKit", "LocalToolsSupport", "zen", "ZenCRON"
    ].map { "Sources/\($0)" }

    private static let coreManifests = ["Package.swift", "Sources/ZenCRON/Package.swift"]

    private static let featuresDirectory = "Sources/Features"

    @Test
    func coreSourcesNameNoOptionalFeature() throws {
        let detector = try Self.catalogDetector()
        let root = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let sources = try Self.coreEntries(in: root).filter { $0.pathExtension == "swift" }
            + [root.appendingPathComponent("Package.swift")]
        // Guards against a scan that silently finds nothing to read.
        #expect(sources.count > 500)

        var violations: [String] = []
        for source in sources {
            let path = String(source.path.dropFirst(root.path.count + 1))
            for finding in detector.findings(in: try String(contentsOf: source, encoding: .utf8)) {
                violations.append("\(path):\(finding.line): \(finding.name)")
            }
        }

        #expect(
            violations.isEmpty,
            """
            The core names an optional feature. Have the feature declare what it needs instead, \
            in the `hostContract` or preflight of its tool, or in the `host` block of its \
            feature-distribution.json. In a comment, describe the behavior without the name.
            \(violations.sorted().joined(separator: "\n"))
            """
        )
    }

    @Test
    func detectorReadsEveryNameFromTheCatalog() throws {
        let detector = try Self.catalogDetector()

        for feature in ZenBundledFeatureCatalog.all {
            let folder = URL(fileURLWithPath: feature.sourceRelativePath).lastPathComponent
            for reference in [feature.id, feature.productName, feature.sourceRelativePath, folder] {
                #expect(detector.findings(in: "let value = \"\(reference)\"").map(\.name) == [reference])
            }
        }

        // Member accesses, a domain, and the manifest directive that look like real names.
        let lookalikes = """
            // swift-tools-version: 6.4
            let root = git.root
            let words = swift.keywords
            let entries = try await browser.search(query)
            let link = "https://github.com/owner/repository"
            // Clone it from github.com.
            let message = "Detached at \\(git.root.path)."
            """
        #expect(detector.findings(in: lookalikes) == [])
    }

    @Test
    func detectorFindsEveryKindOfReference() throws {
        let detector = try Self.sampleDetector()
        let references: [(source: String, name: String)] = [
            (#"let id = "sample-tools""#, "sample-tools"),
            (#"let product = "sample-tools-feature""#, "sample-tools-feature"),
            ("// See Sources/Features/SampleTools.", "Sources/Features/SampleTools"),
            ("let type = SampleTools.self", "SampleTools"),
            (#"let id = "old-sample-tools""#, "old-sample-tools"),
            (#"let key = "feature:Samples""#, "Samples"),
            (#"let key = featurePackageKey(id: "Samples")"#, "Samples"),
            (#"let owner = Owner(featureID:"Samples")"#, "Samples"),
            (#"let alias = "RunSample""#, "RunSample"),
            ("// Calls sample.push first.", "sample.push"),
            (#"let tool = "sample.watch""#, "sample.watch"),
            (#"let pattern = "sample.*""#, "sample.*"),
            (#"name.hasPrefix("sample.")"#, "sample."),
            (#"let tool = "sample.\(verb)""#, "sample."),
            (#"let tool = "sample.SampleMove""#, "sample.SampleMove"),
            ("/// The `SampleRead` tool.", "SampleRead"),
            (#"let tool = "legacysample.run""#, "legacysample.run"),
            (#"let tool = "samplemail.send""#, "samplemail.send"),
            ("/* outer /* inner */ sample.read */", "sample.read"),
            (##"let raw = #"a "quoted" sample.read"#"##, "sample.read"),
            (#"let nested = "\(describe("sample.read")) done""#, "sample.read"),
            (#"let after = "\(value)" // sample.read"#, "sample.read")
        ]

        for reference in references {
            #expect(
                detector.findings(in: reference.source).map(\.name) == [reference.name],
                "\(reference.source)"
            )
        }

        let multiline = #"""
            let text = """
                First line.
                Use sample.read or \(tool.name).
                """
            let other = sample.read
            // sample.write
            """#
        #expect(detector.findings(in: multiline) == [
            CoreFeatureNameDetector.Finding(line: 3, name: "sample.read"),
            CoreFeatureNameDetector.Finding(line: 6, name: "sample.write")
        ])
    }

    @Test
    func detectorIgnoresLookalikes() throws {
        let detector = try Self.sampleDetector()
        let lookalikes = [
            "let root = sample.root",
            "let entries = try await sample.search(query)",
            #"let message = "Detached at \(sample.root.path).""#,
            #"let link = "https://sample.com/owner""#,
            "// Read on api.sample.org and sample.net.",
            #"let path = "/Toolchains/SampleDefault.toolchain/bin""#,
            #"let platforms = ["Samples", "linux"]"#,
            #"let platform = Platform(name: "Samples")"#,
            "// Runs on Samples.",
            "// This is one sample. Another follows.",
            "// ``isSampleReadBlock(_:)`` holds.",
            "let value = MySampleTools()",
            #"let name = "Sample""#
        ]

        for source in lookalikes {
            #expect(detector.findings(in: source) == [], "\(source)")
        }
    }

    @Test
    func coreDoesNotImportDependOnOrLinkToAFeaturePackage() throws {
        let fileManager = FileManager.default
        let root = try RepositoryTestSupport.packageRoot(containing: #filePath)
        let features = root.appendingPathComponent(Self.featuresDirectory, isDirectory: true)

        var modules = Set<String>()
        for feature in ZenBundledFeatureCatalog.all {
            let package = root.appendingPathComponent(feature.sourceRelativePath, isDirectory: true)
            for group in ["Sources", "Tests"] {
                let directory = package.appendingPathComponent(group, isDirectory: true)
                let targets = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
                modules.formUnion(targets.map { $0.replacingOccurrences(of: "-", with: "_") })
            }
        }
        #expect(modules.count >= ZenBundledFeatureCatalog.all.count)

        let entries = try Self.coreEntries(in: root)
        for entry in entries {
            if let destination = try? fileManager.destinationOfSymbolicLink(atPath: entry.path) {
                let target = URL(fileURLWithPath: destination, relativeTo: entry.deletingLastPathComponent())
                    .resolvingSymlinksInPath()
                #expect(
                    !target.path.hasPrefix(features.resolvingSymlinksInPath().path),
                    "\(entry.path) links into \(Self.featuresDirectory)"
                )
            } else if entry.pathExtension == "swift" {
                let imported = try String(contentsOf: entry, encoding: .utf8)
                    .split(separator: "\n")
                    .compactMap(Self.importedModule)
                #expect(modules.isDisjoint(with: imported), "\(entry.path) imports a feature module")
            }
        }

        for manifest in Self.coreManifests {
            let contents = try String(contentsOf: root.appendingPathComponent(manifest), encoding: .utf8)
            let literals = contents.matches(of: /"([^"\n]*)"/).map { String($0.output.1) }
            #expect(!literals.isEmpty)
            for literal in literals {
                #expect(
                    !literal.split(separator: "/").contains("Features") && !modules.contains(literal),
                    "\(manifest) depends on \(literal)"
                )
            }
        }
    }

    /// The module an `import` line names, if it is one.
    private static func importedModule(of line: Substring) -> String? {
        let words = line.split(whereSeparator: \.isWhitespace)
        guard let keyword = words.firstIndex(of: "import"),
              words[..<keyword].allSatisfy({
                  $0.hasPrefix("@") || ["public", "package", "internal", "fileprivate", "private"].contains($0)
              }) else {
            return nil
        }
        let kinds: Set<Substring> = ["actor", "class", "enum", "func", "let", "protocol", "struct", "typealias", "var"]
        return words[(keyword + 1)...]
            .first { !kinds.contains($0) }
            .flatMap { $0.split(separator: ".").first }
            .map(String.init)
    }

    /// Every file and symbolic link of the core source directories, build
    /// products and ZenCRON's tests aside.
    private static func coreEntries(in root: URL) throws -> [URL] {
        try coreSourceDirectories.flatMap { directory -> [URL] in
            let url = root.appendingPathComponent(directory, isDirectory: true)
            let enumerator = try #require(FileManager.default.enumerator(atPath: url.path))
            var entries: [URL] = []
            while let path = enumerator.nextObject() as? String {
                let components = path.split(separator: "/")
                let isDirectory = enumerator.fileAttributes?[.type] as? FileAttributeType == .typeDirectory
                if components.last == ".build" || directory.hasSuffix("ZenCRON") && path == "Tests" {
                    if isDirectory {
                        enumerator.skipDescendants()
                    }
                } else if !isDirectory {
                    entries.append(url.appendingPathComponent(path))
                }
            }
            return entries
        }
    }

    private static func catalogDetector() throws -> CoreFeatureNameDetector {
        try CoreFeatureNameDetector(declarations: ZenBundledFeatureCatalog.all.map(\.declarationJSON))
    }

    /// A detector for a made-up feature with every kind of declared name.
    private static func sampleDetector() throws -> CoreFeatureNameDetector {
        try CoreFeatureNameDetector(declarations: [
            """
            {
                "id": "sample-tools",
                "productName": "sample-tools-feature",
                "sourceRelativePath": "Sources/Features/SampleTools",
                "toolNamePrefixes": ["sample.", "Sample"],
                "toolNameAliases": ["RunSample"],
                "host": {
                    "legacyIDs": ["Samples", "old-sample-tools"],
                    "consentRequiredTools": ["legacysample.run"],
                    "liveFrameTools": ["sample.watch"],
                    "services": [{"kind": "mail.send", "tool": "samplemail.send"}]
                }
            }
            """
        ])
    }
}
