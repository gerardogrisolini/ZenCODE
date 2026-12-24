import Foundation

/// Generates `feature-catalog.json` and `ZenBundledFeatureCatalog.swift` from
/// the `feature-distribution.json` of every package under `Sources/Features`.
/// Run it from the repository root after editing one of those files:
///
///     swiftc Sources/ZenPackageMetadata/ZenFeatureCatalogRenderer.swift \
///         Scripts/GenerateFeatureCatalog.swift -o /tmp/generate-feature-catalog
///     /tmp/generate-feature-catalog
///
/// With `--check` it writes nothing and fails when a generated file is stale.
@main
enum GenerateFeatureCatalog {
    static func main() {
        do {
            try run(check: CommandLine.arguments.dropFirst() == ["--check"])
        } catch {
            fatalError(error.localizedDescription)
        }
    }

    static func run(check: Bool) throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let featuresRoot = root.appendingPathComponent("Sources/Features", isDirectory: true)
        let packageURLs = try FileManager.default.contentsOfDirectory(
            at: featuresRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }

        let records = try packageURLs.map { packageURL in
            let manifestURL = packageURL.appendingPathComponent("feature-distribution.json")
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                throw GeneratorError("missing per-package manifest: \(manifestURL.path)")
            }
            let record = try ZenFeatureCatalogRecord(json: Data(contentsOf: manifestURL))
            let expectedPath = packageURL.path.replacingOccurrences(of: root.path + "/", with: "")
            guard record.sourceRelativePath == expectedPath else {
                throw GeneratorError("sourceRelativePath mismatch for \(record.id)")
            }
            return record
        }

        let catalogs = try ZenFeatureCatalogRenderer.render(records)
        let metadataRoot = root.appendingPathComponent("Sources/ZenPackageMetadata", isDirectory: true)
        try writeOrCheck(
            catalogs.declarativeCatalog,
            at: metadataRoot.appendingPathComponent("feature-catalog.json"),
            check: check
        )
        try writeOrCheck(
            catalogs.swiftCatalog,
            at: metadataRoot.appendingPathComponent("ZenBundledFeatureCatalog.swift"),
            check: check
        )
        print(check ? "Feature catalog generation is deterministic and current." : "Generated feature catalog (\(records.count) entries).")
    }

    static func writeOrCheck(_ data: Data, at url: URL, check: Bool) throws {
        if check {
            guard (try? Data(contentsOf: url)) == data else {
                throw GeneratorError("generated file is stale: \(url.path)")
            }
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    struct GeneratorError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
