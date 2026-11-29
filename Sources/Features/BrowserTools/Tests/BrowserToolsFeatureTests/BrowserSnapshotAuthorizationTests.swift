import Foundation
@testable import BrowserToolsFeature
import Testing

@Suite
struct BrowserSnapshotAuthorizationTests {
    @Test
    func hostStoreIsPageScopedAtomicPersistentAndDocumentBound() throws {
        let root = temporarySnapshotStateDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let stateURL = root.appendingPathComponent("snapshot-authorizations.json")
        let firstStore = BrowserSnapshotStateStore(
            stateURL: stateURL,
            maximumPageCount: 2,
            maximumRefsPerSnapshot: 2
        )
        let firstDocument = BrowserDocumentIdentity(frameID: "frame-a", loaderID: "loader-a")
        let secondDocument = BrowserDocumentIdentity(frameID: "frame-a", loaderID: "loader-b")

        let firstRecorded = try firstStore.record(
            pageID: "page-a",
            snapshotID: "snapshot-a",
            allowedRefs: ["ax-1", "ax-2"],
            document: firstDocument
        )
        #expect(firstRecorded)

        // A newly-created store represents a later one-shot feature process;
        // it must see the Browser-owned record written by the snapshot process.
        let secondStore = BrowserSnapshotStateStore(
            stateURL: stateURL,
            maximumPageCount: 2,
            maximumRefsPerSnapshot: 2
        )
        let firstAuthorized = try secondStore.isAuthorized(
            pageID: "page-a",
            snapshotID: "snapshot-a",
            ref: "ax-1",
            document: firstDocument
        )
        #expect(firstAuthorized)

        // Recording the next snapshot atomically replaces (and revokes) the
        // previous one for this page.
        let secondRecorded = try secondStore.record(
            pageID: "page-a",
            snapshotID: "snapshot-b",
            allowedRefs: ["ax-3"],
            document: firstDocument
        )
        #expect(secondRecorded)
        let oldSnapshotAuthorized = try firstStore.isAuthorized(
            pageID: "page-a",
            snapshotID: "snapshot-a",
            ref: "ax-1",
            document: firstDocument
        )
        let newSnapshotAuthorized = try firstStore.isAuthorized(
            pageID: "page-a",
            snapshotID: "snapshot-b",
            ref: "ax-3",
            document: firstDocument
        )
        #expect(!oldSnapshotAuthorized)
        #expect(newSnapshotAuthorized)

        // A main-frame loader change fails closed and purges that page record.
        let changedDocumentAuthorized = try secondStore.isAuthorized(
            pageID: "page-a",
            snapshotID: "snapshot-b",
            ref: "ax-3",
            document: secondDocument
        )
        let restoredOldDocumentAuthorized = try firstStore.isAuthorized(
            pageID: "page-a",
            snapshotID: "snapshot-b",
            ref: "ax-3",
            document: firstDocument
        )
        #expect(!changedDocumentAuthorized)
        #expect(!restoredOldDocumentAuthorized)
    }





    private func temporarySnapshotStateDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserSnapshotAuthorizationTests-\(UUID().uuidString)", isDirectory: true)
    }
}
