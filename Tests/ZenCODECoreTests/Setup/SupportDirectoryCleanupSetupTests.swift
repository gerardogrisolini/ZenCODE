//
//  SupportDirectoryCleanupSetupTests.swift
//  ZenCODECoreTests
//
//  Data management › Clean support directory: inventory, path safety, process
//  and app install locks, deletion, menu items and report rendering, always on
//  a temporary support directory.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct SupportDirectoryCleanupSetupTests {
    typealias Runner = ZenCODESetupRunner
    typealias Declaration = SwiftFeatureHostDeclaration.SupportDirectory

    static let sample = Declaration(
        path: "sample",
        processLock: .init(entry: "InUse", processName: "Sample", resourceName: "sample store"),
        cleanupGroups: [
            .init(title: "Sample model", detail: "downloaded again", paths: ["model", "model-index"]),
            .init(
                title: "Sample caches",
                detail: "rebuilt; settings are kept",
                paths: ["profile/Cache", "profile/Code Cache", "shared.bin"]
            )
        ]
    )

    static let applicationTitles: [String] = {
        var titles = ["Feature dependency downloads", "Feature intermediate build files"]
        #if os(macOS)
        titles.append("App build directory")
        #endif
        return titles + ["ZenCRON build directory"]
    }()

    struct Fixture {
        let rootURL: URL
        let supportURL: URL
        /// A directory next to the support directory, the target of links.
        let outsideURL: URL

        init() throws {
            rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("zencode-support-cleanup-\(UUID().uuidString)", isDirectory: true)
                .standardizedFileURL
            supportURL = rootURL.appendingPathComponent("support", isDirectory: true)
            outsideURL = rootURL.appendingPathComponent("outside", isDirectory: true)
            try FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outsideURL, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(at: rootURL)
        }

        func url(_ relativePath: String) -> URL {
            supportURL.appendingPathComponent(relativePath)
        }

        func path(_ relativePath: String) -> String {
            url(relativePath).path
        }

        func exists(_ relativePath: String) -> Bool {
            FileManager.default.fileExists(atPath: path(relativePath))
        }

        func isLink(_ relativePath: String) -> Bool {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: path(relativePath))) != nil
        }

        func file(_ relativePath: String, bytes: Int = 4_096) throws {
            let fileURL = url(relativePath)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(repeating: 0x41, count: bytes).write(to: fileURL)
        }

        func link(_ relativePath: String, to destination: String) throws {
            let linkURL = url(relativePath)
            try FileManager.default.createDirectory(
                at: linkURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: destination)
        }

        func inventory(
            _ declarations: [Declaration] = [SupportDirectoryCleanupSetupTests.sample]
        ) -> [ZenCODESetupRunner.SupportCleanupGroupInventory] {
            ZenCODESetupRunner.supportCleanupInventory(
                supportDirectoryURL: supportURL,
                supportDirectories: declarations
            )
        }

        /// A full support directory: every regenerable path plus the files
        /// the cleanup must keep.
        func populate() throws {
            // The declared groups.
            try file("sample/model/1.0/weights.bin", bytes: 8_192)
            try file("sample/model-index/store.db")
            try file("sample/profile/Cache/data/0")
            try file("sample/profile/Code Cache/js/index")
            try file("sample/shared.bin")
            // Data of the declared directory that must survive.
            try file("sample/profile/settings")
            try file("sample/state.json")

            // Feature with the Swift Build layout.
            try file("features/alpha/feature.json")
            try file("features/alpha/.build/repositories/dep-1234/HEAD")
            try file("features/alpha/.build/checkouts/dep/Package.swift")
            try file("features/alpha/.build/out/Products/Release/alpha-exe", bytes: 2_048)
            try file("features/alpha/.build/out/build.db")
            try file("features/alpha/.build/out/Intermediates.noindex/alpha.build/main.o")
            try link("features/alpha/.build/release", to: "out/Products/Release")
            try file("features/alpha/.build/artifacts/binary.artifactbundle/info.json")
            try file("features/alpha/.build/workspace-state.json")
            // Feature with the native layout: no out/Products, no checkouts.
            try file("features/beta/feature.json")
            try file("features/beta/.build/repositories/dep-5678/HEAD")
            try file("features/beta/.build/release/beta-exe")
            try file("features/beta/.build/out/stray")
            // Hidden install, staging and backup directories are never touched.
            for name in [
                ".zencode-feature-install-1",
                ".zencode-feature-staging-2",
                ".zencode-feature-backup-3"
            ] {
                try file("features/\(name)/.build/repositories/dep/HEAD")
                try file("features/\(name)/.build/checkouts/dep/Package.swift")
                try file("features/\(name)/.build/out/Products/Release/exe")
                try file("features/\(name)/.build/out/build.db")
            }

            // App and ZenCRON.
            try file("app/build/arm64-apple-macosx/release/ZenCODE")
            try file("app/current/ZenCODE")
            try file("zencron/package/Package.swift")
            try file("zencron/package/.build/release/ZenCRON")
            try file("bin/ZenCRON")

            // Other support data.
            try file("settings.json")
            try file("memory/global/memory.graph.json")
        }

        /// Paths of the full fixture by group title, in inventory order.
        func expectedPaths() -> [String: [String]] {
            var expected: [String: [String]] = [
                "Sample model": ["sample/model", "sample/model-index"].map(path),
                "Sample caches": [
                    "sample/profile/Cache",
                    "sample/profile/Code Cache",
                    "sample/shared.bin"
                ].map(path),
                "Feature dependency downloads": [
                    "features/alpha/.build/repositories",
                    "features/alpha/.build/checkouts",
                    "features/beta/.build/repositories"
                ].map(path),
                "Feature intermediate build files": [
                    "features/alpha/.build/out/Intermediates.noindex",
                    "features/alpha/.build/out/build.db"
                ].map(path),
                "ZenCRON build directory": [path("zencron/package/.build")]
            ]
            #if os(macOS)
            expected["App build directory"] = [path("app/build")]
            #endif
            return expected
        }

        /// Everything the cleanup must keep in the full fixture.
        static let protectedPaths = [
            "sample/profile/settings",
            "sample/state.json",
            "features/alpha/feature.json",
            "features/alpha/.build/out/Products/Release/alpha-exe",
            "features/alpha/.build/artifacts/binary.artifactbundle/info.json",
            "features/alpha/.build/workspace-state.json",
            "features/beta/feature.json",
            "features/beta/.build/release/beta-exe",
            "features/beta/.build/out/stray",
            "features/.zencode-feature-install-1/.build/repositories/dep/HEAD",
            "features/.zencode-feature-staging-2/.build/checkouts/dep/Package.swift",
            "features/.zencode-feature-backup-3/.build/out/build.db",
            "app/current/ZenCODE",
            "zencron/package/Package.swift",
            "bin/ZenCRON",
            "settings.json",
            "memory/global/memory.graph.json"
        ]
    }

    private static func pathsByTitle(
        _ inventory: [ZenCODESetupRunner.SupportCleanupGroupInventory]
    ) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: inventory.map { ($0.group.title, $0.items.map(\.url.path)) })
    }

    // MARK: - Inventory

    @Test
    func inventoryFindsExactlyTheRegenerablePaths() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.populate()

        let inventory = fixture.inventory()

        #expect(inventory.map(\.group.title) == ["Sample model", "Sample caches"] + Self.applicationTitles)
        #expect(Self.pathsByTitle(inventory) == fixture.expectedPaths())
        #expect(inventory.allSatisfy { $0.skipReason == nil })
        #expect(inventory.allSatisfy { group in group.items.allSatisfy { $0.bytes > 0 } })

        let listed = Set(inventory.flatMap { $0.items.map(\.url.path) })
        for protected in Fixture.protectedPaths.map(fixture.path) {
            #expect(!listed.contains { protected == $0 || protected.hasPrefix($0 + "/") }, "\(protected)")
        }

        // Every offered group is a menu item, preselected by its value.
        let items = Runner.supportCleanupMenuItems(inventory)
        #expect(items.map(\.value) == inventory.map(\.group))
        #expect(Set(items.map(\.value)).count == items.count)
        #expect(items.first?.detail?.hasSuffix(", downloaded again") == true)
    }

    /// The groups of the bundled catalog, pinned to what the cleanup offered
    /// before they were declared by the feature that owns the directory.
    @Test
    func catalogGroupsKeepTheirOrderTitlesDetailsAndPaths() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let model = [
            "OptGuideOnDeviceModel",
            "OptGuideOnDeviceClassifierModel",
            "OptGuidePredictionModels",
            "optimization_guide_model_store"
        ].map { "browser/\($0)" }
        let caches = [
            "Default/Cache",
            "Default/Code Cache",
            "Default/GPUCache",
            "Default/Service Worker/CacheStorage",
            "Default/Service Worker/ScriptCache",
            "GrShaderCache",
            "GraphiteDawnCache",
            "ShaderCache",
            "GPUPersistentCache"
        ].map { "browser/\($0)" }
        for directory in model + caches {
            try fixture.file("\(directory)/data")
        }
        let kept = [
            "browser/Default/Cookies",
            "browser/Default/Login Data",
            "browser/Default/Service Worker/Database/LOG",
            "browser/Local State",
            "browser/snapshot-authorizations.json",
            "browser/viewport-presets.json"
        ]
        for path in kept {
            try fixture.file(path)
        }
        try fixture.file("zencron/package/.build/release/ZenCRON")

        // The default declarations are those of the catalog.
        let inventory = Runner.supportCleanupInventory(supportDirectoryURL: fixture.supportURL)

        #expect(inventory.map(\.group.title) == [
            "Browser on-device AI model", "Browser caches", "ZenCRON build directory"
        ])
        #expect(Array(inventory.map(\.group.detail).prefix(2)) == [
            "Chrome downloads it again when needed (Gemini Nano, ~4 GB)",
            "HTTP, code, GPU and shader caches of the browser profile; cookies, logins and settings are kept"
        ])
        #expect(Array(inventory.map { $0.items.map(\.url.path) }.prefix(2)) == [
            model.map(fixture.path), caches.map(fixture.path)
        ])
        #expect(Runner.supportCleanupMenuItems(inventory).map(\.value) == inventory.map(\.group))

        let pid = ProcessInfo.processInfo.processIdentifier
        try fixture.link("browser/SingletonLock", to: "my-host-\(pid)")
        let blocked = Runner.applySupportDirectoryCleanup(inventory, supportDirectoryURL: fixture.supportURL)
        let message = "Chrome (pid \(pid)) is using the browser profile \(fixture.path("browser")); "
            + "close it and run the cleanup again."
        #expect(blocked.skipped.map(\.reason) == [message, message])
        #expect(blocked.deleted.map(\.url.path) == [fixture.path("zencron/package/.build")])

        try FileManager.default.removeItem(at: fixture.url("browser/SingletonLock"))
        let result = Runner.applySupportDirectoryCleanup(
            Array(inventory.prefix(2)),
            supportDirectoryURL: fixture.supportURL
        )
        #expect(result.failures.isEmpty)
        #expect(result.deleted.map(\.url.path) == (model + caches).map(fixture.path))
        for path in kept {
            #expect(fixture.exists(path), "\(path)")
        }
    }

    @Test
    func anInvalidDeclarationOffersAndDeletesNothing() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.file("memory/global/memory.graph.json")
        try fixture.file("features/alpha/feature.json")
        try fixture.file("sample/cache/data")
        try Data("keep".utf8).write(to: fixture.outsideURL.appendingPathComponent("keep"))
        func declaration(_ path: String, paths: [String]) -> Declaration {
            Declaration(path: path, cleanupGroups: [.init(title: path, detail: "", paths: paths)])
        }

        let inventory = fixture.inventory([
            declaration("memory", paths: ["global"]),
            declaration("Features", paths: ["alpha"]),
            declaration("..", paths: ["outside"]),
            declaration(fixture.outsideURL.path, paths: ["keep"]),
            declaration("sample", paths: ["cache", "../memory"]),
            declaration("other", paths: [fixture.outsideURL.path])
        ])

        #expect(inventory.isEmpty)
    }

    @Test
    func inventorySkipsLinkedCandidatesAndLinkedFeatureDirectories() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outsideCache = fixture.outsideURL.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideCache, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outsideCache.appendingPathComponent("data"))
        let outsideFeature = fixture.outsideURL.appendingPathComponent("feature", isDirectory: true)
        try FileManager.default.createDirectory(
            at: outsideFeature.appendingPathComponent(".build/repositories", isDirectory: true),
            withIntermediateDirectories: true
        )
        try fixture.file("memory/global/memory.graph.json")
        // A link leaving the support directory, one staying inside it but
        // leaving the declared directory, and a linked feature.
        try fixture.link("sample/model", to: outsideCache.path)
        try fixture.link("sample/model-index", to: fixture.path("memory"))
        try fixture.link("features/linked", to: outsideFeature.path)
        try fixture.file("sample/shared.bin")

        let inventory = fixture.inventory()

        #expect(Self.pathsByTitle(inventory) == ["Sample caches": [fixture.path("sample/shared.bin")]])
        let result = Runner.applySupportDirectoryCleanup(inventory, supportDirectoryURL: fixture.supportURL)
        #expect(result.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outsideCache.appendingPathComponent("data").path))
        #expect(fixture.exists("memory/global/memory.graph.json"))
        #expect(fixture.isLink("sample/model"))
        #expect(fixture.isLink("sample/model-index"))
        #expect(FileManager.default.fileExists(
            atPath: outsideFeature.appendingPathComponent(".build/repositories").path
        ))
    }

    @Test(arguments: ["outside", "memory"])
    func aLinkedDeclaredDirectoryIsLeftAlone(target: String) throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let targetURL = target == "outside" ? fixture.outsideURL : fixture.url(target)
        for name in ["model/data", "profile/Cache/data", "shared.bin"] {
            let url = targetURL.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("keep".utf8).write(to: url)
        }
        try fixture.link("sample", to: targetURL.path)

        #expect(fixture.inventory().isEmpty)
    }

    @Test
    func pathCheckAcceptsOnlyUnlinkedDescendants() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.file("sample/cache/data")
        try fixture.link("sample/profile", to: fixture.outsideURL.path)
        try FileManager.default.createDirectory(
            at: fixture.outsideURL.appendingPathComponent("Cache", isDirectory: true),
            withIntermediateDirectories: true
        )
        func check(_ url: URL) -> Runner.SupportCleanupPathCheck {
            Runner.supportCleanupPathCheck(url, supportDirectoryURL: fixture.supportURL)
        }

        #expect(check(fixture.url("sample/cache")) == .safe)
        #expect(check(fixture.url("sample/Missing")) == .missing)
        #expect(check(fixture.supportURL) != .safe)
        #expect(check(fixture.outsideURL) != .safe)
        #expect(check(fixture.url("../outside/Cache")) != .safe)
        #expect(check(fixture.rootURL.appendingPathComponent("support-other/x")) != .safe)
        // Through a linked directory, and the link itself.
        #expect(check(fixture.url("sample/profile/Cache")) != .safe)
        #expect(check(fixture.url("sample/profile")) != .safe)
    }

    /// A `/` followed by a combining mark is one `Character`: the check splits
    /// bytes, so a link before it is still found.
    @Test
    func pathCheckFindsALinkBeforeACombiningMark() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let name = "\u{301}data"
        try fixture.link("sample/profile", to: fixture.outsideURL.path)
        try FileManager.default.createDirectory(
            at: fixture.outsideURL.appendingPathComponent(name, isDirectory: true),
            withIntermediateDirectories: true
        )
        let url = fixture.url("sample/profile").appendingPathComponent(name, isDirectory: true)

        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(
            Runner.supportCleanupPathCheck(url, supportDirectoryURL: fixture.supportURL)
                == .unsafe("\(fixture.path("sample/profile")) is a symbolic link; left in place")
        )
    }

    // MARK: - Process lock

    @Test
    func declaredGroupsAreBlockedWhileALiveProcessHoldsTheLock() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.populate()
        let pid = ProcessInfo.processInfo.processIdentifier
        try fixture.link("sample/InUse", to: "my-host-\(pid)")

        let inventory = fixture.inventory()

        let message = "Sample (pid \(pid)) is using the sample store \(fixture.path("sample")); "
            + "close it and run the cleanup again."
        #expect(inventory.prefix(2).map(\.skipReason) == [message, message])
        #expect(inventory.dropFirst(2).allSatisfy { $0.skipReason == nil })
        #expect(Runner.supportCleanupMenuItems(inventory).map(\.value.title) == Self.applicationTitles)
        let skipped = try #require(Runner.renderSupportCleanupSkippedGroups(inventory))
        #expect(skipped.contains("Skipped Sample model"))
        #expect(skipped.contains("Skipped Sample caches"))
        #expect(skipped.contains(fixture.path("sample")))
    }

    @Test
    func applyRechecksTheLockBeforeDeleting() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.populate()
        let inventory = fixture.inventory()
        #expect(inventory.allSatisfy { $0.skipReason == nil })
        // The owner starts between the inventory and the confirmation.
        try fixture.link("sample/InUse", to: "my-host-\(ProcessInfo.processInfo.processIdentifier)")

        let result = Runner.applySupportDirectoryCleanup(inventory, supportDirectoryURL: fixture.supportURL)

        #expect(result.skipped.map(\.group.title) == ["Sample model", "Sample caches"])
        #expect(result.skipped.allSatisfy { $0.reason.contains("Sample (pid") })
        #expect(result.failures.isEmpty)
        for path in fixture.expectedPaths()["Sample model"]! + fixture.expectedPaths()["Sample caches"]! {
            #expect(FileManager.default.fileExists(atPath: path), "\(path)")
        }
        #expect(!fixture.exists("features/alpha/.build/repositories"))
        #expect(!fixture.exists("zencron/package/.build"))
    }

    @Test
    func lockOwnerIsTheLivePidAfterTheLastDash() {
        func owner(_ target: String, alive: Bool = true) -> Int32? {
            Runner.supportCleanupLockOwnerPID(lockTarget: target) { _ in alive }
        }

        #expect(owner("my-host-name-123") == 123)
        #expect(owner("host-123", alive: false) == nil)
        for target in ["123", "host-", "host-abc", "host-0", ""] {
            #expect(owner(target) == nil, "\(target)")
        }
    }

    // MARK: - Apply

    @Test
    func applyDeletesOnlyTheSelectedGroupsAndKeepsProtectedFiles() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.populate()
        let inventory = fixture.inventory()
        let selected = inventory.filter { $0.group.title != "Sample model" }

        let result = Runner.applySupportDirectoryCleanup(selected, supportDirectoryURL: fixture.supportURL)

        #expect(result.failures.isEmpty)
        #expect(result.skipped.isEmpty)
        #expect(Set(result.deleted) == Set(selected.flatMap(\.items)))
        #expect(result.freedBytes == selected.reduce(0) { $0 + $1.totalBytes })
        #expect(result.freedBytes > 0)
        let expected = fixture.expectedPaths()
        for path in expected["Sample model"]! {
            #expect(FileManager.default.fileExists(atPath: path), "\(path)")
        }
        for group in selected.map(\.group.title) {
            for path in expected[group]! {
                #expect(!FileManager.default.fileExists(atPath: path), "\(path)")
            }
        }
        for protected in Fixture.protectedPaths {
            #expect(fixture.exists(protected), "\(protected)")
        }
        // The feature still runs from `.build/release`.
        #expect(fixture.isLink("features/alpha/.build/release"))
        #expect(fixture.exists("features/alpha/.build/release/alpha-exe"))
        #expect(fixture.exists("features/alpha/.build/out/Products/Release/alpha-exe"))
        // Nothing left to clean but the unselected group.
        #expect(fixture.inventory().map(\.group.title) == ["Sample model"])
    }

    @Test
    func applyReportsAFailureAndContinuesWithTheOtherPaths() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.file("features/alpha/.build/repositories/dep/HEAD")
        try fixture.file("features/alpha/.build/checkouts/dep/Package.swift")
        try fixture.file("features/beta/.build/repositories/dep/HEAD")
        let inventory = fixture.inventory()
        // A candidate replaced by a link after the inventory, and one outside
        // the support directory, are left in place.
        try FileManager.default.removeItem(at: fixture.url("features/alpha/.build/checkouts"))
        try fixture.link("features/alpha/.build/checkouts", to: fixture.outsideURL.path)
        try Data("keep".utf8).write(to: fixture.outsideURL.appendingPathComponent("keep"))
        let forged = Runner.SupportCleanupGroupInventory(
            group: .zencronBuild,
            items: [Runner.SupportCleanupItem(url: fixture.outsideURL, bytes: 4)],
            skipReason: nil
        )
        // A path already gone is ignored.
        try FileManager.default.removeItem(at: fixture.url("features/beta/.build/repositories"))

        let result = Runner.applySupportDirectoryCleanup(
            inventory + [forged],
            supportDirectoryURL: fixture.supportURL
        )

        #expect(result.deleted.map(\.url.path) == [fixture.path("features/alpha/.build/repositories")])
        #expect(result.failures.map(\.url.path) == [
            fixture.path("features/alpha/.build/checkouts"),
            fixture.outsideURL.path
        ])
        #expect(result.failures.first?.reason.contains("symbolic link") == true)
        #expect(result.failures.last?.reason.contains("outside the support directory") == true)
        #expect(fixture.isLink("features/alpha/.build/checkouts"))
        #expect(FileManager.default.fileExists(atPath: fixture.outsideURL.appendingPathComponent("keep").path))
        let summary = Runner.renderSupportCleanupSummary(result)
        #expect(summary.contains("Not deleted:"))
        #expect(summary.contains("- \(fixture.outsideURL.path): outside the support directory"))
    }

    #if os(macOS)
    @Test
    func appBuildIsSkippedWhileTheInstallLockIsHeld() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.file("app/build/release/ZenCODE")
        try fixture.file("app/current/ZenCODE")
        let layout = ZenAppInstallation.Layout(supportDirectory: fixture.supportURL)
        let inventory = fixture.inventory()
        #expect(inventory.map(\.group) == [.appBuild])

        // A `zen --ui` holds the lock.
        let descriptor = open(layout.installLockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        #expect(descriptor >= 0)
        #expect(flock(descriptor, LOCK_EX) == 0)
        let blocked = Runner.applySupportDirectoryCleanup(inventory, supportDirectoryURL: fixture.supportURL)
        ZenAppInstallation.releaseInstallLock(descriptor)

        #expect(blocked.deleted.isEmpty)
        #expect(blocked.skipped.map(\.group) == [.appBuild])
        #expect(blocked.skipped.first?.reason.contains("zen --ui is installing") == true)
        #expect(fixture.exists("app/build/release/ZenCODE"))

        let result = Runner.applySupportDirectoryCleanup(inventory, supportDirectoryURL: fixture.supportURL)
        #expect(result.skipped.isEmpty)
        #expect(!fixture.exists("app/build"))
        #expect(fixture.exists("app/current/ZenCODE"))
    }
    #endif
}
