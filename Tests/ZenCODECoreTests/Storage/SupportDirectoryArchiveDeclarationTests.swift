//
//  SupportDirectoryArchiveDeclarationTests.swift
//  ZenCODE
//
//  The directories the features declare in the support directory: which
//  declarations are accepted, and which entries of the accepted ones the
//  backup leaves out.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SupportDirectoryArchiveDeclarationTests {
    typealias Declaration = SwiftFeatureHostDeclaration.SupportDirectory

    private static func declaration(
        path: String = "sample",
        excluded: [String] = [],
        lockEntry: String? = nil,
        cleanupPaths: [String] = ["cache"]
    ) -> Declaration {
        Declaration(
            path: path,
            archiveExcludedEntries: excluded,
            processLock: lockEntry.map {
                .init(entry: $0, processName: "Sample", resourceName: "sample store")
            },
            cleanupGroups: [.init(title: "Sample caches", detail: "rebuilt", paths: cleanupPaths)]
        )
    }

    // MARK: - Validation

    @Test
    func aDeclarationInsideTheSupportDirectoryIsAccepted() throws {
        let directory = try #require(DeclaredSupportDirectory(Self.declaration(
            path: "sample/store",
            excluded: ["Running", ".state"],
            lockEntry: "InUse",
            cleanupPaths: ["cache", "profile/Code Cache", ".hidden", "features", "..cache"]
        )))

        #expect(directory.components == ["sample", "store"])
        #expect(directory.archiveExcludedEntries == ["Running", ".state"])
        #expect(directory.processLock?.entry == "InUse")
        #expect(directory.cleanupGroups.map(\.paths) == [
            [["cache"], ["profile", "Code Cache"], [".hidden"], ["features"], ["..cache"]]
        ])
        let support = URL(fileURLWithPath: "/tmp/support", isDirectory: true)
        #expect(directory.url(in: support).path == "/tmp/support/sample/store")
        // Only the whole name is reserved.
        for path in ["features-cache", "my-memory", "application"] {
            #expect(DeclaredSupportDirectory(Self.declaration(path: path)) != nil, "\(path)")
        }
    }

    @Test(arguments: [
        "", "/", "/sample", "/tmp/sample", "sample/", "sample//store",
        ".", "..", "./sample", "../sample", "sample/..", "sample/../..", "sample/./store",
        "sample\u{0}", "features\u{0}sample", "sample\nstore",
        // Hidden: the application's own temporaries live there.
        ".sample", ".zencode-import-sample",
        // Not ASCII: a file system could read it as a reserved name ("sessions").
        "\u{17F}essions", "caf\u{E9}", "sample/\u{301}", "sample/\u{301}store"
    ])
    func aDirectoryOutsideTheRulesIsIgnored(path: String) {
        #expect(DeclaredSupportDirectory(Self.declaration(path: path)) == nil)
    }

    @Test(arguments: [
        "features", "sessions", "source", "app", "memory", "usage", "projects",
        "task-graphs", "worktrees", "skills", "ds4", "voice", "bin", "zencron", "embeddings"
    ])
    func aDirectoryOfTheApplicationCannotBeDeclared(name: String) {
        for path in [name, "\(name)/sample", name.uppercased(), name.capitalized] {
            #expect(DeclaredSupportDirectory(Self.declaration(path: path)) == nil, "\(path)")
        }
    }

    @Test
    func theReservedNamesFollowTheOnesTheApplicationUses() {
        let names = DeclaredSupportDirectory.reservedDirectoryNames
        #if os(macOS)
        #expect(names.contains(ZenAppInstallation.appDirectoryName))
        #endif
        #expect(names.contains(SwiftFeatureRuntime.supportSourceCheckoutDirectoryName))
        #expect(names.contains(MemoryGraphLocation.directoryName))
        #expect(names.allSatisfy { $0 == $0.lowercased() })
    }

    @Test(arguments: [
        "", "/", "/etc", "..", "../memory", "cache/..", "cache/../../memory", ".", "cache/./data",
        "cache/", "cache//data", "cache\u{0}", "cache/\u{7F}",
        // Not ASCII.
        "caf\u{E9}", "cache/\u{301}data", "cache/\u{2025}"
    ])
    func oneCleanupPathLeavingTheDirectoryVoidsTheDeclaration(path: String) {
        #expect(DeclaredSupportDirectory(Self.declaration(cleanupPaths: ["cache", path])) == nil)
    }

    @Test(arguments: [
        "", ".", "..", "nested/InUse", "../InUse", "/InUse", "InUse\u{0}",
        // Not ASCII.
        "InUs\u{E9}", "\u{17F}tate"
    ])
    func aLockOrExcludedEntryThatIsNotOneNameVoidsTheDeclaration(name: String) {
        #expect(DeclaredSupportDirectory(Self.declaration(lockEntry: name)) == nil)
        #expect(DeclaredSupportDirectory(Self.declaration(excluded: [name])) == nil)
    }

    @Test
    func validationKeepsTheOrderOfTheAcceptedDeclarations() {
        let accepted = DeclaredSupportDirectory.validated([
            Self.declaration(path: "second"),
            Self.declaration(path: "features"),
            Self.declaration(path: "first")
        ])

        #expect(accepted.map(\.components) == [["second"], ["first"]])
    }

    // MARK: - Archive

    /// The archived paths and the skipped links of a support directory holding
    /// `files` and, for each of `links`, a dangling symbolic link.
    private static func export(
        files: [String],
        links: [String] = [],
        supportDirectories: [Declaration]? = nil
    ) throws -> (entries: [String], skippedLinks: [String]) {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("zencode-archive-declarations-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true).standardizedFileURL
        for path in files + links {
            try fileManager.createDirectory(
                at: support.appendingPathComponent(path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
        for path in files {
            try Data("data\n".utf8).write(to: support.appendingPathComponent(path))
        }
        for path in links {
            try fileManager.createSymbolicLink(
                atPath: support.appendingPathComponent(path).path,
                withDestinationPath: "nowhere-42"
            )
        }

        let archiveURL = root.appendingPathComponent("backup.tar.gz")
        let collection = if let supportDirectories {
            try SupportDirectoryArchive.collectExportEntries(
                sourceURL: support,
                archiveURL: archiveURL,
                additionalExcludedArchiveURL: nil,
                fileManager: fileManager,
                supportDirectories: supportDirectories
            )
        } else {
            try SupportDirectoryArchive.collectExportEntries(
                sourceURL: support,
                archiveURL: archiveURL,
                additionalExcludedArchiveURL: nil,
                fileManager: fileManager
            )
        }
        return (collection.entries.map(\.path), collection.skippedSymbolicLinks.map(\.path))
    }

    @Test
    func exportLeavesTheDeclaredRuntimeEntriesOut() throws {
        let result = try Self.export(
            files: [
                "sample/Running", "sample/store.json", "sample/profile/Running",
                "nested/store/Running", "nested/Running", "other/Running", "Running"
            ],
            links: ["sample/InUse", "sample/Socket", "sample/Other"],
            supportDirectories: [
                Self.declaration(excluded: ["Running", "InUse", "Socket"]),
                Self.declaration(path: "nested/store", excluded: ["Running"])
            ]
        )

        // Only directly inside the declaring directory, whatever the type.
        #expect(result.entries == [
            "Running", "nested/Running", "other/Running", "sample/profile/Running", "sample/store.json"
        ])
        #expect(result.skippedLinks == ["sample/Other"])
    }

    @Test
    func anIgnoredDeclarationExcludesNothing() throws {
        let result = try Self.export(
            files: ["sample/Running", "memory/Running"],
            supportDirectories: [
                Self.declaration(excluded: ["Running"], cleanupPaths: ["../memory"]),
                Self.declaration(path: "memory", excluded: ["Running"])
            ]
        )

        #expect(result.entries == ["memory/Running", "sample/Running"])
    }

    @Test
    func exportWithTheCatalogLeavesTheSameRuntimeEntriesOut() throws {
        let runtimeNames = [
            "RunningChromeVersion", "DevToolsActivePort", "SingletonLock", "SingletonSocket", "SingletonCookie"
        ]
        let result = try Self.export(
            files: ["browser/RunningChromeVersion", "browser/DevToolsActivePort", "browser/Local State"]
                + runtimeNames.map { "browser/Default/\($0)" }
                + ["elsewhere/SingletonLock"],
            links: ["browser/SingletonLock", "browser/SingletonSocket", "browser/SingletonCookie"]
        )

        #expect(result.entries == (
            ["browser/Local State", "elsewhere/SingletonLock"]
                + runtimeNames.map { "browser/Default/\($0)" }
        ).sorted())
        #expect(result.skippedLinks.isEmpty)

        let catalog = try #require(
            DeclaredSupportDirectory.validated(SwiftBundledFeatureCatalog.supportDirectories)
                .first { $0.components == ["browser"] }
        )
        #expect(catalog.archiveExcludedEntries == Set(runtimeNames))
    }

    @Test
    func everyCatalogDeclarationIsValid() {
        let declarations = SwiftBundledFeatureCatalog.supportDirectories
        #expect(DeclaredSupportDirectory.validated(declarations).count == declarations.count)
    }
}
