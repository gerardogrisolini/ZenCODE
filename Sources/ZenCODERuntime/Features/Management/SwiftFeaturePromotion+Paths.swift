//  Created by Gerardo Grisolini on 30/05/26.
//
// SwiftFeaturePromotion+Paths.swift

import Foundation
import ToolCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension SwiftFeatureRuntime {
    func promotionSourceURL(id: String, arguments: [String: Any]) throws -> URL {
        guard let record = SwiftFeatureRegistry.featureRecord(
            id: id, searchRoots: featureSearchRoots, fileManager: fileManager
        ), record.source == .generated, let manifestURL = record.manifestURL else {
            throw DirectToolError.notFound("Unknown generated Swift feature: \(id).")
        }
        let registeredURL = manifestURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        if let raw = arguments.string("sourcePath", "source_path", "featurePath", "feature_path")?.nilIfBlank {
            let url = resolvedInstallPath(raw)
            let explicitURL = (url.lastPathComponent == SwiftFeatureRegistry.manifestFilename
                ? url.deletingLastPathComponent() : url).resolvingSymlinksInPath().standardizedFileURL
            guard explicitURL == registeredURL else {
                throw DirectToolError.permissionDenied(
                    "sourcePath must identify the registered generated feature '\(id)'."
                )
            }
        }
        return registeredURL
    }

    func promotionDestinationURL(
        id: String,
        rootURL: URL,
        featuresRoot: URL,
        arguments: [String: Any]
    ) throws -> URL {
        let url: URL
        if let raw = arguments.string(
            "directory", "directoryPath", "directory_path", "targetPath", "target_path",
            "destination", "destinationPath", "destination_path"
        )?.nilIfBlank {
            let expanded = NSString(string: raw).expandingTildeInPath
            url = expanded.hasPrefix("/")
                ? URL(fileURLWithPath: expanded)
                : rootURL.appendingPathComponent(expanded)
        } else {
            url = featuresRoot.appendingPathComponent(Self.targetName(for: id), isDirectory: true)
        }
        let standardized = url.standardizedFileURL
        guard standardized.deletingLastPathComponent() == featuresRoot else {
            throw DirectToolError.permissionDenied(
                "Feature promotion destination must be exactly one directory below \(featuresRoot.path)."
            )
        }
        return standardized
    }
}
