//  Created by Gerardo Grisolini on 30/05/26.
//
// SwiftFeaturePromotion+Catalog.swift

import Foundation
import ToolCore
import ZenPackageMetadata

extension SwiftFeatureRuntime {
    static func promotionProductName(
        manifest: SwiftFeatureManifest,
        packageContents: String,
        fallback: String
    ) -> String {
        if let product = manifest.build?.product?.nilIfBlank {
            return product
        }
        let pattern = #"(?:name|product):\s*"([A-Za-z0-9._-]+)""#
        if let expression = try? NSRegularExpression(pattern: pattern),
           let match = expression.firstMatch(
               in: packageContents,
               range: NSRange(packageContents.startIndex..<packageContents.endIndex, in: packageContents)
           ),
           let range = Range(match.range(at: 1), in: packageContents),
           let value = String(packageContents[range]).nilIfBlank {
            return value
        }
        return fallback
    }

    static func promotionDescription(manifest: SwiftFeatureManifest) -> String {
        manifest.description?.nilIfBlank
            ?? manifest.displayName?.nilIfBlank
            ?? "Swift feature for ZenCODE."
    }

    static func promotionToolNamePrefixes(manifest: SwiftFeatureManifest, id: String) -> [String] {
        if !manifest.toolNamePrefixes.isEmpty { return manifest.toolNamePrefixes }
        if let name = manifest.tools.first?.name, let dot = name.firstIndex(of: ".") {
            return [String(name[...dot])]
        }
        return [defaultToolPrefix(for: id) + "."]
    }

    struct PromotionCatalogUpdate: Sendable {
        let url: URL
        let data: Data
    }

    /// The new contents of the two generated catalog files once `record`, read
    /// from the promoted `feature-distribution.json`, is in the catalog.
    ///
    /// `ZenFeatureCatalogRenderer` writes them as
    /// `Scripts/GenerateFeatureCatalog.swift` does, so the generator finds
    /// nothing to change after a promotion.
    func preparePromotionCatalogUpdates(
        record: ZenFeatureCatalogRecord,
        rootURL: URL,
        overwrite: Bool
    ) throws -> [PromotionCatalogUpdate] {
        let declarativeURL = Self.promotionDeclarativeCatalogURL(rootURL: rootURL)
        let swiftURL = declarativeURL
            .deletingLastPathComponent()
            .appendingPathComponent("ZenBundledFeatureCatalog.swift")
            .standardizedFileURL

        do {
            var records = try promotionCatalogRecords(at: declarativeURL)
            if let collision = records.first(where: { $0.productName == record.productName && $0.id != record.id }) {
                throw DirectToolError.permissionDenied(
                    "Product '\(record.productName)' is already declared by feature '\(collision.id)'."
                )
            }
            guard overwrite || !records.contains(where: { $0.id == record.id }) else {
                throw DirectToolError.permissionDenied(
                    "Feature catalog already contains '\(record.id)'. Pass overwrite=true to replace it."
                )
            }
            records.removeAll { $0.id == record.id }
            records.append(record)

            let catalogs = try ZenFeatureCatalogRenderer.render(records)
            var updates = [PromotionCatalogUpdate(url: declarativeURL, data: catalogs.declarativeCatalog)]
            if fileManager.fileExists(atPath: swiftURL.path) {
                updates.append(PromotionCatalogUpdate(url: swiftURL, data: catalogs.swiftCatalog))
            }
            return updates
        } catch let error as ZenFeatureCatalogError {
            throw DirectToolError.permissionDenied("Could not update the feature catalog: \(error.message).")
        }
    }

    static func promotionDeclarativeCatalogURL(rootURL: URL) -> URL {
        rootURL
            .appendingPathComponent("Sources", isDirectory: true)
            .appendingPathComponent("ZenPackageMetadata", isDirectory: true)
            .appendingPathComponent(ZenBundledFeatureCatalog.declarativeCatalogFilename)
            .standardizedFileURL
    }

    /// The records of the checkout's `feature-catalog.json`, none when the
    /// file does not exist yet.
    func promotionCatalogRecords(at url: URL) throws -> [ZenFeatureCatalogRecord] {
        guard fileManager.fileExists(atPath: url.path) else {
            return []
        }
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw DirectToolError.permissionDenied("Feature catalog is not a JSON object: \(url.path)")
        }
        let schemaVersion = root["schemaVersion"] as? Int ?? ZenFeatureCatalogRenderer.schemaVersion
        guard schemaVersion == ZenFeatureCatalogRenderer.schemaVersion else {
            throw DirectToolError.permissionDenied(
                "Unsupported feature catalog schemaVersion \(schemaVersion): \(url.path)"
            )
        }
        return try (root["features"] as? [Any] ?? []).map(ZenFeatureCatalogRecord.init(object:))
    }
}
