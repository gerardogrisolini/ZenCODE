//
//  ACPAttachmentLimitsTests.swift
//  ZenCODE
//
//  What a `session/prompt` may attach to a turn: a file of the session's
//  workspace or of a temporary directory, no larger than the limit, and of a
//  media kind — a `resource` carrying a document is not an image. An inline
//  image is told from another by its bytes, not by name and size alone.
//

import Foundation
@testable import ZenCODECore
import Testing
import ToolCore

@Suite
struct ACPAttachmentLimitsTests {
    private static func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-attachments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func resourceBlock(uri: String, mimeType: String = "image/png") -> [Any] {
        [[
            "type": "resource",
            "resource": [
                "uri": uri,
                "mimeType": mimeType,
            ],
        ] as [String: Any]]
    }

    private static func inlineImageBlock(
        _ data: Data,
        mimeType: String = "image/png",
        name: String? = nil
    ) -> [String: Any] {
        var block: [String: Any] = [
            "type": "image",
            "mimeType": mimeType,
            "data": data.base64EncodedString(),
        ]
        if let name {
            block["name"] = name
        }
        return block
    }

    @Test
    func aFileInsideTheWorkspaceIsRead() async throws {
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let file = workspace.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: Self.resourceBlock(uri: file.absoluteString),
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.count == 1)
        #expect(attachments.first?.kind == .image)
        #expect(attachments.first?.data == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test
    func aFileOfATemporaryDirectoryIsRead() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("acp-shot-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: Self.resourceBlock(uri: file.path),
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.count == 1)
    }

    /// A prompt is the client's: it must not turn the agent into a reader of
    /// arbitrary paths, whose content would be forwarded to the provider.
    @Test
    func aFileOutsideTheWorkspaceAndTheTemporaryDirectoriesIsNotRead() async throws {
        let outside = URL(fileURLWithPath: "/var/tmp", isDirectory: true)
            .appendingPathComponent("acp-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let file = outside.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: file)
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: Self.resourceBlock(uri: file.path),
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.isEmpty)
        #expect(
            !ZenCODEACPBridge.isReadableAttachmentLocation(file, cwd: workspace.path)
        )
    }

    @Test
    func aFileLargerThanTheLimitIsNotRead() async throws {
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let file = workspace.appendingPathComponent("huge.png")
        let oversized = Data(repeating: 0, count: ZenCODEACPBridge.maximumAttachmentBytes + 1)
        try oversized.write(to: file)

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: Self.resourceBlock(uri: file.path),
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.isEmpty)
    }

    /// Unnamed inline images of one MIME type take the same name, so two
    /// different ones of one length must not be taken for a repeat: the second
    /// would silently never reach the model.
    @Test
    func twoDistinctInlineImagesOfTheSameTypeAndLengthAreBothKept() async throws {
        let first = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        let second = Data([0x89, 0x50, 0x4E, 0x47, 0x03, 0x04])
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: [Self.inlineImageBlock(first), Self.inlineImageBlock(second)],
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.map(\.data) == [first, second])
        #expect(attachments.allSatisfy { $0.kind == .image })
        #expect(attachments.map(\.contentType) == ["image/png", "image/png"])
        #expect(Set(attachments.map(\.originalFilename)).count == 1)
    }

    /// The same holds for images that carry the same explicit name.
    @Test
    func twoDistinctInlineImagesWithTheSameNameAndLengthAreBothKept() async throws {
        let first = Data([1, 2, 3, 4])
        let second = Data([4, 3, 2, 1])
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: [
                Self.inlineImageBlock(first, name: "shot.png"),
                Self.inlineImageBlock(second, name: "shot.png"),
            ],
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.map(\.data) == [first, second])
    }

    /// A block repeated verbatim is attached once, in its first position, and
    /// the distinct blocks around it keep their order.
    @Test
    func aRepeatedInlineImageIsAttachedOnceAndTheOrderIsKept() async throws {
        let first = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let second = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: [
                Self.inlineImageBlock(first),
                Self.inlineImageBlock(second),
                Self.inlineImageBlock(first),
                Self.inlineImageBlock(second),
            ],
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.map(\.data) == [first, second])
    }

    /// An inline image over the limit is dropped without taking the place of,
    /// or hiding, the valid ones around it.
    @Test
    func anInlineImageLargerThanTheLimitIsDroppedAndTheOthersKeepTheirOrder() async throws {
        let first = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let second = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
        let oversized = Data(repeating: 0, count: ZenCODEACPBridge.maximumAttachmentBytes + 1)
        let workspace = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let attachments = await ZenCODEACPBridge.promptAttachments(
            from: [
                Self.inlineImageBlock(first),
                Self.inlineImageBlock(oversized),
                Self.inlineImageBlock(second),
            ],
            renderedPromptText: "",
            cwd: workspace.path
        )

        #expect(attachments.map(\.data) == [first, second])
    }
}
