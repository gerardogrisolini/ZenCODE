//  Created by Gerardo Grisolini on 30/05/26.
//
// SwiftFeaturePromotion.swift
//
// Transactional promotion of Builder-generated Swift packages into a ZenCODE
// source checkout. This operation never commits, pushes, or creates a PR.

import Foundation
import ToolCore
import ZenPackageMetadata
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension SwiftFeatureRuntime {
    /// Promotion runs as a fixed sequence of phases. Staging and transaction
    /// directories are removed, and the publication lock is released, when
    /// this function returns: the lock stays held from publication through
    /// the Git status read and the report.
    func promoteFeature(arguments: [String: Any]) async throws -> SwiftFeaturePromotionReport {
        let source = try resolvePromotionSource(arguments: arguments)
        let target = try await resolvePromotionCheckout(source: source, arguments: arguments)
        try validatePromotionSource(source)

        let stagingURL = target.featuresRoot.deletingLastPathComponent()
            .appendingPathComponent(".zencode-feature-promotion-\(UUID().uuidString)", isDirectory: true)
        let transactionURL = target.rootURL
            .appendingPathComponent(".zencode-feature-promotion-transaction-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fileManager.removeItem(at: stagingURL)
            try? fileManager.removeItem(at: transactionURL)
        }
        let staged = try stagePromotionPackage(
            source: source,
            target: target,
            stagingURL: stagingURL,
            arguments: arguments
        )
        let preflight = try await preflightStagedPackage(staged, source: source, arguments: arguments)
        try finalizeStagedPackage(staged, source: source, target: target)

        let promotionLockDescriptor = try acquirePromotionPublicationLock(gitCommonDirectoryURL: target.git.commonDirectory)
        defer { releasePromotionPublicationLock(promotionLockDescriptor) }

        let catalogUpdates = try await publishPromotion(staged, target: target, transactionURL: transactionURL)
        return await promotionReport(
            source: source,
            target: target,
            staged: staged,
            catalogUpdates: catalogUpdates,
            preflight: preflight
        )
    }

    // MARK: - Promotion phases

    /// The registered generated feature being promoted.
    private struct PromotionSource {
        let id: String
        let url: URL
        let manifestURL: URL
        let resolvedData: Data?
        let manifest: SwiftFeatureManifest
    }

    /// The Git checkout and the destination the feature is published to.
    private struct PromotionTarget {
        let checkoutURL: URL
        let git: PromotionGitCheckout
        let branch: String
        let rootURL: URL
        let featuresRoot: URL
        let destinationURL: URL
        let overwrite: Bool
        let destinationExists: Bool
    }

    /// The package copied into staging, before preflight.
    private struct PromotionStagedPackage {
        let stagingURL: URL
        let packageURL: URL
        let stagedManifestURL: URL
        let record: ZenFeatureCatalogRecord
        /// The catalog-only `host` keys of the source, which are not published.
        let ignoredHostKeys: [String]
    }

    /// Staged validation and the optional build and `--list-tools` results.
    private struct PromotionPreflight {
        let validation: SwiftFeatureValidationReport
        let buildReport: SwiftFeatureBuildReport?
        let listedTools: [String]
    }

    private func resolvePromotionSource(arguments: [String: Any]) throws -> PromotionSource {
        guard explicitFeatures == nil else {
            throw DirectToolError.permissionDenied(
                "Feature promotion is unavailable for an explicitly constructed runtime."
            )
        }
        let id = try Self.requiredFeatureID(arguments)
        guard Self.isValidFeatureID(id) else {
            throw DirectToolError.invalidInput(
                "Feature id '\(id)' is invalid. Use letters, numbers, dots, underscores, and hyphens."
            )
        }
        guard Self.bundledFeatureDefinition(id: id) == nil else {
            throw DirectToolError.permissionDenied(
                "Bundled feature '\(id)' is already in the catalog. Promote a generated feature with a new id."
            )
        }

        let sourceURL = try promotionSourceURL(id: id, arguments: arguments)
        let sourceManifestURL = sourceURL.appendingPathComponent(SwiftFeatureRegistry.manifestFilename)
        let sourceResolvedData = try Self.promotionPackageResolvedData(in: sourceURL, fileManager: fileManager)
        guard fileManager.fileExists(atPath: sourceManifestURL.path) else {
            throw DirectToolError.notFound("Feature manifest not found: \(sourceManifestURL.path)")
        }
        let sourceManifest: SwiftFeatureManifest
        do {
            sourceManifest = try JSONDecoder().decode(
                SwiftFeatureManifest.self,
                from: Data(contentsOf: sourceManifestURL)
            )
        } catch {
            throw DirectToolError.permissionDenied(
                "Invalid feature manifest at \(sourceManifestURL.path): \(error.localizedDescription)"
            )
        }
        guard sourceManifest.id == id else {
            throw DirectToolError.permissionDenied(
                "Feature id '\(id)' does not match manifest id '\(sourceManifest.id)'."
            )
        }
        guard sourceManifest.generated != nil else {
            throw DirectToolError.permissionDenied(
                "Feature '\(id)' is not a Builder-generated feature and cannot be promoted."
            )
        }
        guard sourceManifest.generated?.adoptedFrom?.nilIfBlank == nil else {
            throw DirectToolError.permissionDenied(
                "Adopted feature '\(id)' cannot be promoted; promote the original generated feature instead."
            )
        }
        try Self.assertPromotionManifestPathsAreConfined(sourceManifest, featureDirectoryURL: sourceURL)
        return PromotionSource(
            id: id,
            url: sourceURL,
            manifestURL: sourceManifestURL,
            resolvedData: sourceResolvedData,
            manifest: sourceManifest
        )
    }

    private func resolvePromotionCheckout(
        source: PromotionSource,
        arguments: [String: Any]
    ) async throws -> PromotionTarget {
        let checkoutArgument = arguments.string(
            "checkoutPath", "checkout_path", "repositoryPath", "repository_path",
            "repository", "zenPackagePath", "zen_package_path", "dependencyPath",
            "dependency_path", "checkout", "root"
        )?.nilIfBlank
        let checkoutURL = try Self.zenCODESourceCheckoutURL(
            explicitURL: checkoutArgument.map(resolvedInstallPath),
            fileManager: fileManager
        )
        let git = try await requirePromotionGitCheckout(at: checkoutURL)
        guard let branch = git.branch else {
            throw DirectToolError.permissionDenied(
                "The Git checkout at \(git.root.path) is detached. Check out a branch before promoting."
            )
        }
        let rootURL = git.root
        guard fileManager.fileExists(atPath: rootURL.appendingPathComponent("Package.swift").path) else {
            throw DirectToolError.permissionDenied(
                "The Git checkout is incomplete: Package.swift is missing at \(rootURL.path)."
            )
        }
        for requiredDirectory in ["Sources/ZenCODERuntime", "Sources/ZenPackageMetadata"] {
            guard fileManager.fileExists(atPath: rootURL.appendingPathComponent(requiredDirectory).path) else {
                throw DirectToolError.permissionDenied(
                    "The Git checkout is incomplete: missing \(requiredDirectory)."
                )
            }
        }

        let featuresRoot = rootURL
            .appendingPathComponent("Sources", isDirectory: true)
            .appendingPathComponent("Features", isDirectory: true)
            .standardizedFileURL
        let destinationURL = try promotionDestinationURL(
            id: source.id,
            rootURL: rootURL,
            featuresRoot: featuresRoot,
            arguments: arguments
        )
        let overwrite = arguments.bool("overwrite", "replace") ?? false
        let destinationExists = fileManager.fileExists(atPath: destinationURL.path)
        guard !destinationExists || overwrite else {
            throw DirectToolError.permissionDenied(
                "Feature destination already exists at \(destinationURL.path). Pass overwrite=true to replace it."
            )
        }
        guard source.url.standardizedFileURL.path != destinationURL.path else {
            throw DirectToolError.permissionDenied("Promotion source and destination are the same directory.")
        }
        return PromotionTarget(
            checkoutURL: checkoutURL,
            git: git,
            branch: branch,
            rootURL: rootURL,
            featuresRoot: featuresRoot,
            destinationURL: destinationURL,
            overwrite: overwrite,
            destinationExists: destinationExists
        )
    }

    private func validatePromotionSource(_ source: PromotionSource) throws {
        let sourceValidation = try validateFeature(arguments: ["manifestPath": source.manifestURL.path])
        let blockingSourceErrors = Self.blockingValidationErrors(sourceValidation)
        guard blockingSourceErrors.isEmpty else {
            throw DirectToolError.permissionDenied(
                "Feature validation failed before promotion:\n" + blockingSourceErrors.joined(separator: "\n")
            )
        }
    }

    private func stagePromotionPackage(
        source: PromotionSource,
        target: PromotionTarget,
        stagingURL: URL,
        arguments: [String: Any]
    ) throws -> PromotionStagedPackage {
        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        try copyPromotionDirectoryContents(from: source.url, to: stagingURL)
        try removePromotionArtifacts(from: stagingURL)

        let packageURL = stagingURL.appendingPathComponent("Package.swift")
        guard fileManager.fileExists(atPath: packageURL.path) else {
            throw DirectToolError.permissionDenied("Feature package is missing Package.swift.")
        }
        let packageContents = try String(contentsOf: packageURL, encoding: .utf8)
        // Staging is outside Sources/Features, so the final relative dependency
        // is not valid until publication. Build against the checkout's absolute
        // path, then rewrite to the relocatable final path after preflight.
        let rewritten = try Self.promotionPackageManifestRewritingZenPackagePath(
            packageContents,
            zenPackagePath: target.rootURL.path,
            packageURL: packageURL
        )
        let normalizedPackage = try Self.normalizedPromotionPackageManifest(rewritten, packageURL: packageURL)
        try normalizedPackage.write(to: packageURL, atomically: true, encoding: .utf8)

        let productName = Self.promotionProductName(
            manifest: source.manifest,
            packageContents: normalizedPackage,
            fallback: source.id
        )
        guard Self.packageManifestDeclaresProduct(normalizedPackage, productName: productName) else {
            throw DirectToolError.permissionDenied(
                "Package.swift does not declare the manifest product '\(productName)'."
            )
        }
        let sourceRelativePath = Self.relativePath(from: target.rootURL, to: target.destinationURL)
        guard let linux = Self.platformLinuxArgument(arguments) else {
            throw DirectToolError.invalidInput(
                "Feature promotion requires an explicit Linux decision (linux=true or linux=false)."
            )
        }
        let distributionURL = stagingURL.appendingPathComponent(
            SwiftFeatureRegistry.distributionManifestFilename
        )
        let (host, ignoredHostKeys) = try promotionHostBlock(source: source, target: target)
        let distributionData = try Self.promotionDistributionManifestData(
            sourceManifest: source.manifest,
            productName: productName,
            sourceRelativePath: sourceRelativePath,
            isInstalledOnLinux: linux,
            normalizedDescription: Self.promotionDescription(manifest: source.manifest),
            normalizedToolNamePrefixes: Self.promotionToolNamePrefixes(manifest: source.manifest, id: source.id),
            host: host
        )
        try distributionData.write(to: distributionURL, options: [.atomic])

        let stagedManifestURL = stagingURL.appendingPathComponent(SwiftFeatureRegistry.manifestFilename)
        try distributionData.write(to: stagedManifestURL, options: [.atomic])
        return PromotionStagedPackage(
            stagingURL: stagingURL,
            packageURL: packageURL,
            stagedManifestURL: stagedManifestURL,
            record: try ZenFeatureCatalogRecord(json: distributionData),
            ignoredHostKeys: ignoredHostKeys
        )
    }

    /// The `host` block of the promoted feature: the keys of its `feature.json`
    /// over those already published in the checkout, so that a key the source
    /// does not declare keeps its published value. `consentRequiredTools` is
    /// the union of both: a promotion can add a tool that needs consent, never
    /// take out a published one.
    ///
    /// The catalog-only keys of the source declare nothing before the promotion
    /// and do not start to with it: they keep their published value too, and
    /// `ignoredKeys` names them.
    private func promotionHostBlock(
        source: PromotionSource,
        target: PromotionTarget
    ) throws -> (block: Any?, ignoredKeys: [String]) {
        let manifest = try promotionManifestObject(at: source.manifestURL)
        var declared = manifest?["host"].flatMap { $0 is NSNull ? nil : $0 }
        var ignoredKeys: [String] = []
        if let block = declared as? [String: Any] {
            let catalogOnlyKeys = SwiftFeatureHostDeclaration.catalogOnlyKeys
            ignoredKeys = block.filter { catalogOnlyKeys.contains($0.key) && !($0.value is NSNull) }.keys.sorted()
            let publishable = block.filter { !catalogOnlyKeys.contains($0.key) }
            declared = publishable.isEmpty ? nil : publishable
        }
        let published = try publishedPromotionHostBlock(id: source.id, target: target)
        return (Self.mergedPromotionHostBlock(published: published, declared: declared), ignoredKeys)
    }

    /// The `host` block the checkout already has for the feature `id`: that of
    /// the package at the destination, or that of its catalog record when the
    /// destination has no package, or the one of another feature.
    private func publishedPromotionHostBlock(id: String, target: PromotionTarget) throws -> Any? {
        let distribution = try promotionManifestObject(
            at: target.destinationURL.appendingPathComponent(SwiftFeatureRegistry.distributionManifestFilename)
        )
        if let distribution, distribution["id"] as? String == id {
            return distribution["host"].flatMap { $0 is NSNull ? nil : $0 }
        }
        return try promotionCatalogRecords(at: Self.promotionDeclarativeCatalogURL(rootURL: target.rootURL))
            .first { $0.id == id }?
            .host
    }

    private func promotionManifestObject(at url: URL) throws -> [String: Any]? {
        guard fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    }

    private static func mergedPromotionHostBlock(published: Any?, declared: Any?) -> Any? {
        guard let published = published as? [String: Any], let block = declared as? [String: Any] else {
            // With one block there is nothing to merge; a block that is not an
            // object is left for the catalog record to refuse.
            return declared ?? published
        }
        var merged = published.merging(block.filter { !($0.value is NSNull) }) { _, new in new }
        let consentKey = "consentRequiredTools"
        if let kept = published[consentKey] as? [String] {
            let added = block[consentKey] as? [String] ?? []
            merged[consentKey] = kept + added.filter { !kept.contains($0) }
        }
        return merged
    }

    private func preflightStagedPackage(
        _ staged: PromotionStagedPackage,
        source: PromotionSource,
        arguments: [String: Any]
    ) async throws -> PromotionPreflight {
        var validation = try validateFeature(arguments: ["manifestPath": staged.stagedManifestURL.path])
        let blockingStagedErrors = Self.blockingValidationErrors(validation)
        guard blockingStagedErrors.isEmpty else {
            throw DirectToolError.permissionDenied(
                "Feature validation failed in staging:\n" + blockingStagedErrors.joined(separator: "\n")
            )
        }

        let shouldBuild = arguments.bool("build", "verifyBuild") ?? true
        var buildReport: SwiftFeatureBuildReport?
        var listedTools: [String] = []
        if shouldBuild {
            var buildArguments: [String: Any] = ["manifestPath": staged.stagedManifestURL.path]
            if let timeout = arguments.int("timeoutSeconds", "timeout") {
                buildArguments["timeoutSeconds"] = timeout
            }
            buildReport = try await buildFeature(arguments: buildArguments)
            guard buildReport?.ok == true else {
                throw DirectToolError.permissionDenied(
                    "Feature build failed during promotion:\n" + (buildReport?.stderr ?? "No diagnostics.")
                )
            }
            let executable = SwiftFeatureRegistry.resolvedExecutableURL(
                source.manifest.executable,
                relativeTo: staged.stagingURL
            )
            listedTools = try await promotionListTools(
                executableURL: executable,
                workingDirectory: staged.stagingURL
            )
            validation = try validateFeature(arguments: ["manifestPath": staged.stagedManifestURL.path])
        }
        return PromotionPreflight(validation: validation, buildReport: buildReport, listedTools: listedTools)
    }

    /// Drops build artefacts, restores the source `Package.resolved` when the
    /// staged one is missing, and rewrites the ZenCODE dependency to the
    /// relocatable path it has once published.
    private func finalizeStagedPackage(
        _ staged: PromotionStagedPackage,
        source: PromotionSource,
        target: PromotionTarget
    ) throws {
        try removePromotionArtifacts(from: staged.stagingURL)
        let stagedResolvedURL = staged.stagingURL.appendingPathComponent("Package.resolved")
        if !fileManager.fileExists(atPath: stagedResolvedURL.path), let sourceResolvedData = source.resolvedData {
            try sourceResolvedData.write(to: stagedResolvedURL, options: .atomic)
        }

        let finalPackageContents = try String(contentsOf: staged.packageURL, encoding: .utf8)
        let finalRelativeRoot = Self.relativePath(from: target.destinationURL, to: target.rootURL)
        let finalPackage = try Self.promotionPackageManifestRewritingZenPackagePath(
            finalPackageContents,
            zenPackagePath: finalRelativeRoot,
            packageURL: staged.packageURL
        )
        try finalPackage.write(to: staged.packageURL, atomically: true, encoding: .utf8)
    }

    /// Publishes the staged package and the catalogs; the caller holds the
    /// publication lock. A failure while moving the package or writing the
    /// catalogs rolls the destination and every catalog back, and is thrown
    /// as `persistenceFailed` wrapping the original error (or the rollback
    /// error, when the rollback itself is incomplete). Earlier failures
    /// (catalog preparation, the Git safety check, the backups) are thrown
    /// unchanged, before anything is published.
    private func publishPromotion(
        _ staged: PromotionStagedPackage,
        target: PromotionTarget,
        transactionURL: URL
    ) async throws -> [PromotionCatalogUpdate] {
        let catalogUpdates = try preparePromotionCatalogUpdates(
            record: staged.record,
            rootURL: target.rootURL,
            overwrite: target.overwrite
        )
        try await assertPromotionControlledPathsAreSafe(
            gitRoot: target.rootURL,
            paths: [target.destinationURL] + catalogUpdates.map(\.url),
            destinationExisted: target.destinationExists,
            overwrite: target.overwrite
        )

        try fileManager.createDirectory(at: transactionURL, withIntermediateDirectories: true)
        let destinationBackupURL = transactionURL.appendingPathComponent("destination", isDirectory: true)
        let catalogBackups = try catalogUpdates.map(\.url).reduce(into: [URL: PromotionCatalogBackup]()) { result, url in
            result[url] = fileManager.fileExists(atPath: url.path)
                ? .contents(try Data(contentsOf: url))
                : .absent
        }
        var published = false
        do {
            if target.destinationExists {
                try fileManager.moveItem(at: target.destinationURL, to: destinationBackupURL)
            }
            try fileManager.createDirectory(
                at: target.destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: staged.stagingURL, to: target.destinationURL)
            published = true
            for update in catalogUpdates {
                try fileManager.createDirectory(at: update.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try update.data.write(to: update.url, options: [.atomic])
            }
        } catch {
            let publicationError = error
            do {
                try Self.rollbackPromotionPublication(
                    fileManager: fileManager,
                    destinationURL: target.destinationURL,
                    destinationExisted: target.destinationExists,
                    destinationBackupURL: destinationBackupURL,
                    published: published,
                    catalogBackups: catalogBackups
                )
            } catch {
                throw DirectToolError.persistenceFailed(
                    "Feature promotion failed and rollback was incomplete: \(error.localizedDescription)"
                )
            }
            throw DirectToolError.persistenceFailed(
                "Feature promotion failed; package and catalogs were rolled back: \(publicationError.localizedDescription)"
            )
        }
        return catalogUpdates
    }

    private func promotionReport(
        source: PromotionSource,
        target: PromotionTarget,
        staged: PromotionStagedPackage,
        catalogUpdates: [PromotionCatalogUpdate],
        preflight: PromotionPreflight
    ) async -> SwiftFeaturePromotionReport {
        let changedPaths = await promotionGitChangedPaths(
            rootURL: target.rootURL,
            paths: [target.destinationURL] + catalogUpdates.map(\.url)
        )
        var warnings: [String] = []
        if source.manifest.generated?.promotionReady != true {
            warnings.append("This package predates promotion-ready scaffolds; its origin was preserved in feature-distribution.json.")
        }
        if !staged.ignoredHostKeys.isEmpty {
            warnings.append(
                "These host keys of feature.json count only in the catalog and were not published: "
                    + staged.ignoredHostKeys.joined(separator: ", ")
                    + ". To declare them, edit feature-distribution.json and regenerate the catalog."
            )
        }
        if target.branch == "main" {
            warnings.append("Promotion was prepared on main; review the changes and create a feature branch before committing.")
        }
        return SwiftFeaturePromotionReport(
            id: source.id,
            sourcePath: source.url.path,
            checkoutPath: target.checkoutURL.path,
            gitRoot: target.rootURL.path,
            gitBranch: target.branch,
            destinationPath: target.destinationURL.path,
            manifestPath: target.destinationURL.appendingPathComponent(SwiftFeatureRegistry.distributionManifestFilename).path,
            packagePath: target.destinationURL.appendingPathComponent("Package.swift").path,
            catalogPaths: catalogUpdates.map(\.url.path),
            changedPaths: changedPaths,
            overwritten: target.destinationExists,
            built: preflight.buildReport?.ok == true,
            listedTools: preflight.listedTools,
            validation: preflight.validation,
            build: preflight.buildReport,
            warnings: warnings
        )
    }

    static func blockingValidationErrors(_ validation: SwiftFeatureValidationReport) -> [String] {
        validation.errors.filter { !$0.hasPrefix("Executable is missing or not executable:") }
    }
}
