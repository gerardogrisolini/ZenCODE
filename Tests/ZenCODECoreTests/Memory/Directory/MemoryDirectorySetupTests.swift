//
//  MemoryDirectorySetupTests.swift
//  ZenCODECoreTests (memory directory)
//
//  The "Memory directory" section of `zen --setup`: the folder is created
//  owner-only when missing, a path that cannot hold memory or that would
//  synchronize the local memory graphs is rejected and asked again instead of
//  aborting, and the device id is generated, sanitized and persisted in the
//  manifest.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite struct MemoryDirectorySetupTests {
    /// A throwaway root holding both the shared folder and the local memory
    /// graphs, so no test can reach the real support directory.
    private struct Sandbox {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        /// The local memory graphs, standing in for `<support>/memory`.
        var supportMemoryDirectory: URL {
            directory("support")
                .appendingPathComponent("memory", isDirectory: true)
        }

        func directory(_ name: String) -> URL {
            root.appendingPathComponent(name, isDirectory: true)
        }

        func permissions(of url: URL) throws -> Int? {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes[.posixPermissions] as? NSNumber)?.intValue
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// The error thrown by `body`, or `nil` when it does not throw.
    private func thrownError(_ body: () throws -> Void) -> (any Error)? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Folder creation

    @Test func aMissingDirectoryIsCreatedWithoutLeavingTheProbeBehind() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let path = sandbox.directory("shared")
            .appendingPathComponent("nested", isDirectory: true)
            .path
        let url = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
            path,
            supportMemoryDirectory: sandbox.supportMemoryDirectory
        )

        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: url.path)
        #expect(leftovers.isEmpty)
    }

    @Test func aPathThatCannotHoldMemoryIsRejectedWithAReason() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        // A regular file cannot contain the memory directory.
        let blocker = sandbox.root.appendingPathComponent("blocker", isDirectory: false)
        try Data().write(to: blocker)

        #expect(throws: ZenCODESetupError.self) {
            try ZenCODESetupRunner.validatedMemoryDirectoryURL(
                blocker.appendingPathComponent("child").path,
                supportMemoryDirectory: sandbox.supportMemoryDirectory
            )
        }
    }

    @Test func anUnusablePathIsAskedAgainInsteadOfAborting() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let blocker = sandbox.root.appendingPathComponent("blocker", isDirectory: false)
        try Data().write(to: blocker)
        let unusable = blocker.appendingPathComponent("child").path
        let usable = sandbox.directory("shared").path

        var attempts = 0
        var messages: [String] = []
        let selected = try ZenCODESetupRunner.promptValidatedMemoryDirectory(
            defaultValue: nil,
            supportMemoryDirectory: sandbox.supportMemoryDirectory,
            prompt: { _, _, _, _ in
                attempts += 1
                return attempts == 1 ? unusable : usable
            },
            write: { messages.append($0) }
        )

        #expect(attempts == 2)
        #expect(selected == usable)
        #expect(messages.contains { $0.contains("cannot be used") })
    }

    // MARK: - Local memory graphs

    @Test func theLocalMemoryGraphsAndTheirContentsAreRejected() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let support = sandbox.supportMemoryDirectory
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let inside = support.appendingPathComponent("projects", isDirectory: true)

        for path in [support.path, inside.path] {
            let error = thrownError {
                _ = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
                    path,
                    supportMemoryDirectory: support
                )
            }
            #expect(error is ZenCODESetupError)
            #expect(error?.localizedDescription.contains("must never be synchronized") == true)
            #expect(error?.localizedDescription.contains(support.path) == true)
        }
        #expect(!FileManager.default.fileExists(atPath: inside.path))
    }

    @Test func anAncestorOfTheLocalMemoryGraphsIsRejectedWithoutCreatingIt() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let support = sandbox.supportMemoryDirectory
        let ancestor = support.deletingLastPathComponent()

        let error = thrownError {
            _ = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
                ancestor.path,
                supportMemoryDirectory: support
            )
        }

        #expect(error is ZenCODESetupError)
        // Nothing was created on the way to the refused folder.
        #expect(!FileManager.default.fileExists(atPath: ancestor.path))
    }

    @Test func aSymlinkToTheLocalMemoryGraphsIsRejected() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let support = sandbox.supportMemoryDirectory
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let link = sandbox.directory("shared-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: support)
        let linkedInside = link.appendingPathComponent("projects", isDirectory: true)

        let error = thrownError {
            _ = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
                linkedInside.path,
                supportMemoryDirectory: support
            )
        }

        #expect(error is ZenCODESetupError)
        #expect(!FileManager.default.fileExists(atPath: linkedInside.path))
    }

    @Test func aSiblingWithAClosePrefixIsAccepted() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let support = sandbox.directory("memory")
        let sibling = sandbox.directory("memory-shared")

        let url = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
            sibling.path,
            supportMemoryDirectory: support
        )

        #expect(url.standardizedFileURL == sibling.standardizedFileURL)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    // MARK: - Permissions

    @Test func aCreatedDirectoryIsOwnerOnly() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let created = sandbox.directory("created")
        _ = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
            created.path,
            supportMemoryDirectory: sandbox.supportMemoryDirectory
        )

        let permissions = try sandbox.permissions(of: created)
        #expect(permissions == 0o700)
    }

    @Test func anExistingDirectoryKeepsItsPermissions() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let existing = sandbox.directory("existing")
        try FileManager.default.createDirectory(
            at: existing,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o755)]
        )
        // Set them explicitly: the create attributes above are masked by umask.
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: existing.path
        )

        _ = try ZenCODESetupRunner.validatedMemoryDirectoryURL(
            existing.path,
            supportMemoryDirectory: sandbox.supportMemoryDirectory
        )

        let permissions = try sandbox.permissions(of: existing)
        #expect(permissions == 0o755)
    }

    // MARK: - Prompt default

    @Test func thePromptProposesNoDefaultUntilADirectoryIsConfigured() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let support = sandbox.supportMemoryDirectory
        let first = sandbox.directory("shared").path
        let saved = sandbox.directory("saved").path

        var promptedDefaults: [String?] = []
        var allowedEmpty: [Bool] = []
        let selected = try ZenCODESetupRunner.promptValidatedMemoryDirectory(
            defaultValue: nil,
            supportMemoryDirectory: support,
            prompt: { _, defaultValue, allowEmpty, _ in
                promptedDefaults.append(defaultValue)
                allowedEmpty.append(allowEmpty)
                return first
            },
            write: { _ in }
        )
        #expect(selected == first)
        #expect(promptedDefaults == [nil] as [String?])
        #expect(allowedEmpty == [false])

        promptedDefaults.removeAll()
        let reconfigured = try ZenCODESetupRunner.promptValidatedMemoryDirectory(
            defaultValue: saved,
            supportMemoryDirectory: support,
            prompt: { _, defaultValue, _, _ in
                promptedDefaults.append(defaultValue)
                return saved
            },
            write: { _ in }
        )
        #expect(reconfigured == saved)
        #expect(promptedDefaults == [saved])
    }

    // MARK: - Device id

    @Test func anUnusableDeviceIdIsAskedAgainAndTheResultIsSanitized() throws {
        var inputs = ["!!!", "Mac.Book 1"]
        var written: [String] = []
        let deviceID = try ZenCODESetupRunner.promptMemoryDeviceId(
            defaultValue: nil,
            prompt: { _, _, _, _ in inputs.removeFirst() },
            write: { written.append($0) },
            generate: { "generated-1234" }
        )

        #expect(deviceID == "MacBook1")
        #expect(inputs.isEmpty)
        #expect(written.contains { $0.contains("Generated device id: generated-1234") })
        #expect(written.contains { $0.contains("must contain at least one") })
    }

    @Test func aSavedDeviceIdIsProposedAgain() throws {
        var promptedDefaults: [String?] = []
        let deviceID = try ZenCODESetupRunner.promptMemoryDeviceId(
            defaultValue: "macbook-a1b2",
            prompt: { _, defaultValue, _, _ in
                promptedDefaults.append(defaultValue)
                return "macbook-a1b2"
            },
            write: { _ in },
            generate: { "never-used" }
        )

        #expect(deviceID == "macbook-a1b2")
        #expect(promptedDefaults == ["macbook-a1b2"])
    }

    // MARK: - Persistence

    @Test func theSectionPersistsDirectoryAndDeviceIDInTheManifest() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        let directory = sandbox.directory("shared").path
        let manifest = ZenCODESetupRunner.manifestByUpdatingMemoryDirectory(
            AgentSettingsManifest(models: [], responseLanguage: "it"),
            directory: directory,
            deviceId: "macbook-a1b2"
        )

        #expect(manifest.memory?.directory == directory)
        #expect(manifest.memory?.deviceId == "macbook-a1b2")
        #expect(manifest.responseLanguage == "it")

        let json = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(AgentSettingsManifest.self, from: json)
        #expect(decoded.memory == manifest.memory)

        let cleared = ZenCODESetupRunner.manifestByUpdatingMemoryDirectory(
            manifest,
            directory: nil,
            deviceId: nil
        )
        #expect(cleared.memory == nil)
        let clearedJSON = try JSONEncoder().encode(cleared)
        #expect(String(decoding: clearedJSON, as: UTF8.self).contains("\"memory\"") == false)
    }
}
