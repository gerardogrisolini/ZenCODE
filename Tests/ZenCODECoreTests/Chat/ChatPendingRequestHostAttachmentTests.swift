//
//  ChatPendingRequestHostAttachmentTests.swift
//  ZenCODECoreTests
//
//  The attachment requests of `ChatPendingRequestHost`: `pickAttachment`
//  (one file, `.attachment`) and `pickAttachments` (one or more files,
//  `.attachments`). Each test builds a reducer and a host of its own over
//  placeholder URLs, so nothing touches the file system or `~/.zencode` and
//  the tests run in parallel with the other suites.
//

import Foundation
import Testing
import ZenCODERuntime

@Suite("ChatPendingRequestHostAttachmentTests", .timeLimit(.minutes(1)))
struct ChatPendingRequestHostAttachmentTests {
    private static let directory = URL(filePath: "/zen-attachments/start", directoryHint: .isDirectory)
    private static let first = URL(filePath: "/zen-attachments/start/a.png")
    private static let second = URL(filePath: "/zen-attachments/start/b.mov")

    /// A reducer and the host that publishes in it, for one test.
    private struct Fixture {
        let reducer: ChatSessionStateReducer
        let host: ChatPendingRequestHost

        init() {
            reducer = ChatSessionStateReducer(
                sessionID: "attachment-requests",
                workingDirectory: ChatPendingRequestHostAttachmentTests.directory,
                defaultOrigin: .app
            )
            host = ChatPendingRequestHost(reducer: reducer, capabilities: [.attachmentPicker])
        }

        /// The first request the snapshot publishes, as a client sees it.
        func publishedRequest() async throws -> ChatPendingRequest {
            for await update in await reducer.snapshots() {
                if let request = update.pendingRequests.first {
                    return request
                }
            }
            throw FixtureError.noRequestPublished
        }

        /// The ids of the requests still open in the snapshot.
        func openRequestIDs() async -> [UUID] {
            await reducer.snapshot.pendingRequests.map(\.id)
        }
    }

    private enum FixtureError: Error {
        case noRequestPublished
    }

    // MARK: - pickAttachments

    @Test("pickAttachments publishes its kind and returns the files of an attachments answer")
    func pickAttachmentsReturnsTheFiles() async throws {
        let fixture = Fixture()
        let picking = Task { await fixture.host.pickAttachments(startingAt: Self.directory) }
        defer { picking.cancel() }

        let request = try await fixture.publishedRequest()
        #expect(request.kind == .pickAttachments(startingAt: Self.directory))

        // The answer of the single-file request does not answer this one:
        // the request stays open until the client sends the right answer.
        let acceptedSingle = await fixture.host.resolve(request.id, answer: .attachment(Self.first))
        #expect(!acceptedSingle)
        #expect(await fixture.openRequestIDs() == [request.id])

        let accepted = await fixture.host.resolve(
            request.id,
            answer: .attachments([Self.first, Self.second])
        )
        #expect(accepted)
        #expect(await picking.value == [Self.first, Self.second])
        #expect(await fixture.openRequestIDs().isEmpty)
    }

    @Test("pickAttachments answers nil when the client refuses")
    func pickAttachmentsRefusal() async throws {
        let fixture = Fixture()
        let picking = Task { await fixture.host.pickAttachments(startingAt: Self.directory) }
        defer { picking.cancel() }

        let request = try await fixture.publishedRequest()
        let accepted = await fixture.host.resolve(request.id, answer: nil)
        #expect(accepted)
        #expect(await picking.value == nil)
        #expect(await fixture.openRequestIDs().isEmpty)
    }

    @Test("pickAttachments answers nil for an empty selection, as a cancellation")
    func pickAttachmentsEmptySelection() async throws {
        let fixture = Fixture()
        let picking = Task { await fixture.host.pickAttachments(startingAt: Self.directory) }
        defer { picking.cancel() }

        let request = try await fixture.publishedRequest()
        let accepted = await fixture.host.resolve(request.id, answer: .attachments([]))
        #expect(accepted)
        #expect(await picking.value == nil)
        #expect(await fixture.openRequestIDs().isEmpty)
    }

    // MARK: - pickAttachment

    @Test("pickAttachment keeps publishing its own kind, answered with one file")
    func pickAttachmentStaysSingle() async throws {
        let fixture = Fixture()
        let picking = Task { await fixture.host.pickAttachment(startingAt: Self.directory) }
        defer { picking.cancel() }

        let request = try await fixture.publishedRequest()
        #expect(request.kind == .pickAttachment(startingAt: Self.directory))

        // The answer of the multiple-file request does not answer this one.
        let acceptedMultiple = await fixture.host.resolve(request.id, answer: .attachments([Self.first]))
        #expect(!acceptedMultiple)
        #expect(await fixture.openRequestIDs() == [request.id])

        let accepted = await fixture.host.resolve(request.id, answer: .attachment(Self.first))
        #expect(accepted)
        #expect(await picking.value == Self.first)
        #expect(await fixture.openRequestIDs().isEmpty)
    }
}
