import Foundation

/// Writes the `Info.plist` that `Scripts/install.sh` links into `zen`, and the
/// entitlements it signs `zen` with, as `Info.plist` and `zen.entitlements` in
/// the directory given as argument. Both come from the sources the ZenCODE app
/// uses: `ZenCodeSigning` and the usage descriptions of the feature catalog.
/// Run it from the repository root:
///
///     swiftc Sources/ZenPackageMetadata/ZenPackageMetadata.swift \
///         Sources/ZenCODERuntime/Support/App/ZenCodeSigning.swift \
///         Scripts/GenerateZenSigningFiles.swift -o /tmp/generate-zen-signing-files
///     /tmp/generate-zen-signing-files DIRECTORY
@main
enum GenerateZenSigningFiles {
    /// The part of `feature-catalog.json` that is read here.
    struct Catalog: Decodable {
        struct Feature: Decodable {
            struct Host: Decodable {
                var applicationUsageDescriptions: [String: String]?
            }

            var host: Host?
        }

        var features: [Feature]
    }

    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else {
                throw CocoaError(.fileNoSuchFile, userInfo: [
                    NSLocalizedDescriptionKey: "usage: generate-zen-signing-files DIRECTORY"
                ])
            }
            try write(to: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func write(to directory: URL) throws {
        let catalogURL = URL(fileURLWithPath: "Sources/ZenPackageMetadata/feature-catalog.json")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalogURL))
        // The first feature of the catalog wins, as in
        // `SwiftBundledFeatureCatalog.applicationUsageDescriptions`.
        let usageDescriptions = catalog.features.reduce(into: [String: String]()) { result, feature in
            result.merge(feature.host?.applicationUsageDescriptions ?? [:]) { first, _ in first }
        }
        let info = ZenCodeSigning.zenInfo(
            version: ZenPackageMetadata.version,
            featureUsageDescriptions: usageDescriptions
        )
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: directory.appendingPathComponent("Info.plist"), options: .atomic)
        try ZenCodeSigning.entitlementsData()
            .write(to: directory.appendingPathComponent("zen.entitlements"), options: .atomic)
    }
}
