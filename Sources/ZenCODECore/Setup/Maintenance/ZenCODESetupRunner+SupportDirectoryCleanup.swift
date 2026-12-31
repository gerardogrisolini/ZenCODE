//
//  ZenCODESetupRunner+SupportDirectoryCleanup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 06/11/26.
//
//  Setup › Data management › Clean support directory: free disk space in the
//  support directory by deleting only data that is regenerated when needed
//  (what the features declare for their directories, the dependency downloads
//  and intermediate build files of the installed features, and the build
//  directory of the macOS app) or that nothing uses any more (ZenCRON), after
//  an explicit confirmation.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import ZenCODERuntime

/// The support directory cleanup flow of the data management submenu.
///
/// Every path is derived from the support directory passed in, never from the
/// environment, so tests run on a temporary directory. The inventory, the menu
/// builder, the renderers and ``applySupportDirectoryCleanup(_:supportDirectoryURL:fileManager:)``
/// are pure of terminal I/O; the interactive flow only wires them to prompts.
/// Only the exact listed paths are removed: a candidate is skipped when it is
/// not a strict descendant of the support directory or when it, or any
/// directory between it and the support directory, is a symbolic link. The
/// paths a feature declares are also checked before they become candidates
/// (see `DeclaredSupportDirectory`).
extension ZenCODESetupRunner {
    /// One kind of regenerable data: one a feature declares for a directory of
    /// its own, or one of the application.
    enum SupportCleanupGroup: Hashable, Sendable {
        case declared(DeclaredSupportDirectory.CleanupGroup, in: DeclaredSupportDirectory)
        case featureDependencies
        case featureIntermediates
        case appBuild
        case retiredZenCRON

        /// Every group in menu order: the declared ones, then those of the
        /// application.
        static func all(declaredIn directories: [DeclaredSupportDirectory]) -> [SupportCleanupGroup] {
            directories.flatMap { directory in
                directory.cleanupGroups.map { SupportCleanupGroup.declared($0, in: directory) }
            } + [.featureDependencies, .featureIntermediates, .appBuild, .retiredZenCRON]
        }

        var title: String {
            switch self {
            case let .declared(group, _): group.title
            case .featureDependencies: "Feature dependency downloads"
            case .featureIntermediates: "Feature intermediate build files"
            case .appBuild: "App build directory"
            case .retiredZenCRON: "ZenCRON"
            }
        }

        var detail: String {
            switch self {
            case let .declared(group, _):
                group.detail
            case .featureDependencies:
                "package repositories and checkouts of the installed features; downloaded again on the next feature update"
            case .featureIntermediates:
                "intermediate build files of the installed features; the built executables are kept"
            case .appBuild:
                "app/build, the macOS app build cache; the installed app (app/current) is kept"
            case .retiredZenCRON:
                "bin/ZenCRON and zencron, which scheduled prompts do not use any more"
            }
        }
    }

    /// One path to delete and the bytes it occupies.
    struct SupportCleanupItem: Hashable, Sendable {
        let url: URL
        let bytes: Int64
    }

    /// The paths of one group found under the support directory.
    struct SupportCleanupGroupInventory: Hashable, Sendable {
        let group: SupportCleanupGroup
        let items: [SupportCleanupItem]
        /// Why the group is not offered although it has paths to delete.
        let skipReason: String?

        var totalBytes: Int64 {
            items.reduce(0) { $0 + $1.bytes }
        }
    }

    /// What ``applySupportDirectoryCleanup(_:supportDirectoryURL:fileManager:)`` did.
    struct SupportCleanupResult: Equatable, Sendable {
        struct Skip: Hashable, Sendable {
            let group: SupportCleanupGroup
            let reason: String
        }

        struct Failure: Hashable, Sendable {
            let url: URL
            let reason: String
        }

        var deleted: [SupportCleanupItem] = []
        var skipped: [Skip] = []
        var failures: [Failure] = []

        /// Bytes measured by the inventory for the deleted paths.
        var freedBytes: Int64 {
            deleted.reduce(0) { $0 + $1.bytes }
        }
    }

    /// Whether a candidate can be deleted.
    enum SupportCleanupPathCheck: Equatable, Sendable {
        case safe
        case missing
        case unsafe(String)
    }

    /// Matches `SwiftFeatureRegistry.appFeatureRootURL`.
    static let supportCleanupFeaturesDirectoryName = "features"

    // MARK: - Inventory

    /// The groups that have something to delete under `supportDirectoryURL`,
    /// in menu order, with the size of every path. A declared group carries a
    /// ``SupportCleanupGroupInventory/skipReason`` while a live process holds
    /// the lock of its directory. Walks the listed directories, so it can take
    /// a few seconds.
    ///
    /// `supportDirectories` are the directories the features declare, whether
    /// or not those are installed: their data outlives them. An invalid
    /// declaration is ignored. `crontab` tells whether ZenCRON is still used.
    static func supportCleanupInventory(
        supportDirectoryURL: URL,
        supportDirectories: [SwiftFeatureHostDeclaration.SupportDirectory] =
            SwiftBundledFeatureCatalog.supportDirectories,
        crontab: any CrontabClient
    ) -> [SupportCleanupGroupInventory] {
        let rootURL = supportDirectoryURL.standardizedFileURL
        let declaredDirectories = DeclaredSupportDirectory.validated(supportDirectories)
        return SupportCleanupGroup.all(declaredIn: declaredDirectories).compactMap { group in
            let items = supportCleanupCandidateURLs(
                for: group,
                supportDirectoryURL: rootURL
            )
            .filter {
                supportCleanupPathCheck($0, supportDirectoryURL: rootURL) == .safe
            }
            .map {
                SupportCleanupItem(
                    url: $0,
                    bytes: supportCleanupAllocatedBytes(at: $0)
                )
            }
            guard !items.isEmpty else {
                return nil
            }
            return SupportCleanupGroupInventory(
                group: group,
                items: items,
                skipReason: supportCleanupInUseReason(group, supportDirectoryURL: rootURL, crontab: crontab)
            )
        }
    }

    /// The paths a group would delete, before the existence and symbolic-link
    /// checks.
    static func supportCleanupCandidateURLs(
        for group: SupportCleanupGroup,
        supportDirectoryURL: URL
    ) -> [URL] {
        let rootURL = supportDirectoryURL.standardizedFileURL
        switch group {
        case let .declared(cleanupGroup, directory):
            let directoryURL = directory.url(in: rootURL)
            return cleanupGroup.paths.map { components in
                components.reduce(directoryURL) {
                    $0.appendingPathComponent($1, isDirectory: true)
                }
            }
        case .featureDependencies:
            return supportCleanupFeatureDirectories(supportDirectoryURL: rootURL).flatMap { featureURL in
                let buildURL = featureURL.appendingPathComponent(".build", isDirectory: true)
                return [
                    buildURL.appendingPathComponent("repositories", isDirectory: true),
                    buildURL.appendingPathComponent("checkouts", isDirectory: true)
                ]
            }
        case .featureIntermediates:
            // Only the Swift Build layout keeps the products in `out/Products`
            // (where `.build/release` points); elsewhere nothing is removed.
            return supportCleanupFeatureDirectories(
                supportDirectoryURL: rootURL
            ).flatMap { featureURL -> [URL] in
                let outURL = featureURL
                    .appendingPathComponent(".build", isDirectory: true)
                    .appendingPathComponent("out", isDirectory: true)
                let productsURL = outURL.appendingPathComponent("Products", isDirectory: true)
                guard supportCleanupItemType(productsURL) == .typeDirectory,
                      let names = try? FileManager.default.contentsOfDirectory(atPath: outURL.path) else {
                    return []
                }
                return names
                    .filter { $0 != "Products" }
                    .sorted()
                    .map { outURL.appendingPathComponent($0, isDirectory: false) }
            }
        case .appBuild:
            #if os(macOS)
            return [ZenAppInstallation.Layout(supportDirectory: rootURL).buildDirectory]
            #else
            return []
            #endif
        case .retiredZenCRON:
            return RetiredZenCRON.files(supportDirectory: rootURL)
        }
    }

    /// The installed features: every real (not linked) directory under
    /// `<support>/features` whose name does not start with `.`, which
    /// excludes the install, staging and backup directories.
    private static func supportCleanupFeatureDirectories(supportDirectoryURL: URL) -> [URL] {
        let featuresURL = supportDirectoryURL.appendingPathComponent(
            supportCleanupFeaturesDirectoryName,
            isDirectory: true
        )
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: featuresURL.path) else {
            return []
        }
        return names
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { featuresURL.appendingPathComponent($0, isDirectory: true) }
            .filter { supportCleanupItemType($0) == .typeDirectory }
    }

    // MARK: - Path safety and sizes

    /// `.safe` when `url` is a strict descendant of `supportDirectoryURL`
    /// that exists and is reached without any symbolic link: neither the
    /// path itself nor a directory between it and the support directory is a
    /// link. Nothing is resolved.
    static func supportCleanupPathCheck(
        _ url: URL,
        supportDirectoryURL: URL
    ) -> SupportCleanupPathCheck {
        let rootPath = supportDirectoryURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        // Compared and split by bytes, as the file system reads a path: a `/`
        // followed by a combining mark separates too, though the two are one
        // `Character`.
        guard path.utf8.starts(with: prefix.utf8), path.utf8.count > prefix.utf8.count else {
            return .unsafe("outside the support directory \(rootPath)")
        }
        var currentPath = String(decoding: prefix.utf8.dropLast(), as: UTF8.self)
        for component in path.utf8.dropFirst(prefix.utf8.count).split(separator: UInt8(ascii: "/")) {
            currentPath += "/" + String(decoding: component, as: UTF8.self)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: currentPath),
                  let type = attributes[.type] as? FileAttributeType else {
                return .missing
            }
            if type == .typeSymbolicLink {
                return .unsafe("\(currentPath) is a symbolic link; left in place")
            }
        }
        return .safe
    }

    /// The type of the item itself, without following a final link.
    private static func supportCleanupItemType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// Disk bytes of the regular files at or under `url`, without following
    /// symbolic links: the allocated size when the file system reports it,
    /// otherwise the logical size.
    static func supportCleanupAllocatedBytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]
        func bytes(_ values: URLResourceValues?) -> Int64 {
            guard let values, values.isSymbolicLink != true, values.isRegularFile == true else {
                return 0
            }
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        let rootValues = try? url.resourceValues(forKeys: keys)
        guard rootValues?.isSymbolicLink != true else {
            return 0
        }
        guard rootValues?.isDirectory == true else {
            return bytes(rootValues)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }
        var total: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            total += bytes(try? fileURL.resourceValues(forKeys: keys))
        }
        return total
    }

    static func supportCleanupByteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Process locks

    /// The live process that owns the lock at `lockURL`, if any: the owner is
    /// the `hostname-pid` target of that symbolic link.
    static func supportCleanupLockOwnerPID(lockURL: URL) -> Int32? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lockURL.path) else {
            return nil
        }
        return supportCleanupLockOwnerPID(lockTarget: target) { pid in
            kill(pid, 0) == 0 || errno == EPERM
        }
    }

    /// The pid after the last `-` of a lock target when it is positive and
    /// `isAlive` accepts it.
    static func supportCleanupLockOwnerPID(
        lockTarget: String,
        isAlive: (Int32) -> Bool
    ) -> Int32? {
        guard let separator = lockTarget.lastIndex(of: "-"),
              let pid = Int32(lockTarget[lockTarget.index(after: separator)...]),
              pid > 0,
              isAlive(pid) else {
            return nil
        }
        return pid
    }

    /// Why `group` cannot be deleted now: the live process that holds the lock
    /// of its declared directory, the line of the crontab that needs it, or `nil`.
    private static func supportCleanupInUseReason(
        _ group: SupportCleanupGroup,
        supportDirectoryURL: URL,
        crontab: any CrontabClient
    ) -> String? {
        if group == .retiredZenCRON {
            return RetiredZenCRON.reasonToKeepFiles(crontab: crontab)
        }
        guard case let .declared(_, directory) = group, let lock = directory.processLock else {
            return nil
        }
        let directoryURL = directory.url(in: supportDirectoryURL)
        let lockURL = directoryURL.appendingPathComponent(lock.entry, isDirectory: false)
        guard let pid = supportCleanupLockOwnerPID(lockURL: lockURL) else {
            return nil
        }
        return "\(lock.processName) (pid \(pid)) is using the \(lock.resourceName) \(directoryURL.path); close it and run the cleanup again."
    }

    // MARK: - App install lock

    #if os(macOS)
    enum SupportCleanupLockAttempt: Equatable {
        case acquired(Int32)
        case busy
        case failed(String)
    }

    /// Takes the `zen --ui` install lock without waiting. Release an
    /// acquired descriptor with `ZenAppInstallation.releaseInstallLock`.
    static func tryAcquireAppInstallLock(
        layout: ZenAppInstallation.Layout
    ) -> SupportCleanupLockAttempt {
        let descriptor = open(
            layout.installLockFile.path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW,
            S_IRUSR | S_IWUSR
        )
        guard descriptor >= 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        var status: Int32 = 0
        repeat {
            status = flock(descriptor, LOCK_EX | LOCK_NB) == 0 ? 0 : errno
        } while status == EINTR
        guard status == 0 else {
            _ = close(descriptor)
            return status == EWOULDBLOCK ? .busy : .failed(String(cString: strerror(status)))
        }
        return .acquired(descriptor)
    }
    #endif

    // MARK: - Apply

    /// Deletes the paths of `groups`. A declared group is skipped when a live
    /// process holds the lock of its directory now, ZenCRON when `crontab` still
    /// needs it, and the app build directory while a `zen --ui` holds its
    /// install lock (held here for the whole deletion). A path that is gone is ignored; one that became
    /// unsafe or cannot be removed is reported without stopping the others.
    static func applySupportDirectoryCleanup(
        _ groups: [SupportCleanupGroupInventory],
        supportDirectoryURL: URL,
        crontab: any CrontabClient
    ) -> SupportCleanupResult {
        let rootURL = supportDirectoryURL.standardizedFileURL
        var result = SupportCleanupResult()
        for inventory in groups {
            if let reason = supportCleanupInUseReason(
                inventory.group, supportDirectoryURL: rootURL, crontab: crontab
            ) {
                result.skipped.append(.init(group: inventory.group, reason: reason))
                continue
            }
            #if os(macOS)
            if inventory.group == .appBuild {
                let layout = ZenAppInstallation.Layout(supportDirectory: rootURL)
                switch tryAcquireAppInstallLock(layout: layout) {
                case let .acquired(descriptor):
                    removeSupportCleanupItems(
                        inventory.items,
                        supportDirectoryURL: rootURL,
                        into: &result
                    )
                    ZenAppInstallation.releaseInstallLock(descriptor)
                case .busy:
                    result.skipped.append(
                        .init(
                            group: inventory.group,
                            reason: "a zen --ui is installing the app (\(layout.installLockFile.path) is locked); run the cleanup again when it finishes."
                        )
                    )
                case let .failed(reason):
                    result.skipped.append(
                        .init(
                            group: inventory.group,
                            reason: "the install lock \(layout.installLockFile.path) cannot be taken: \(reason)."
                        )
                    )
                }
                continue
            }
            #endif
            removeSupportCleanupItems(
                inventory.items,
                supportDirectoryURL: rootURL,
                into: &result
            )
        }
        return result
    }

    private static func removeSupportCleanupItems(
        _ items: [SupportCleanupItem],
        supportDirectoryURL: URL,
        into result: inout SupportCleanupResult
    ) {
        for item in items {
            switch supportCleanupPathCheck(item.url, supportDirectoryURL: supportDirectoryURL) {
            case .missing:
                continue
            case let .unsafe(reason):
                result.failures.append(.init(url: item.url, reason: reason))
                continue
            case .safe:
                break
            }
            do {
                try FileManager.default.removeItem(at: item.url)
                result.deleted.append(item)
            } catch {
                result.failures.append(.init(url: item.url, reason: error.localizedDescription))
            }
        }
    }
}
