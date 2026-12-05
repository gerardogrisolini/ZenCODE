//
//  TerminalAttachmentPickerTests.swift
//  ZenCODE
//
//  The multiple-selection attachment picker of `/attach`: the rows of the
//  checkbox menu that cannot be ticked, the ticks that outlive a change of
//  folder, what Enter does on each kind of row, and the `/attach` command that
//  stages every file a host returns. The interactive loop itself needs a
//  terminal; its pure steps are checked here, and the folders are throwaway
//  directories named by a UUID.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("TerminalAttachmentPickerTests")
struct TerminalAttachmentPickerTests {
    // MARK: - Checkbox menu

    private typealias Menu = TerminalCheckboxMenu
    private typealias MenuItem = TerminalCheckboxMenuItem<String>

    /// `..` and a folder (neither can be ticked), then two files.
    private static let menuItems: [MenuItem] = [
        MenuItem(value: "/d", title: "..", detail: "parent directory", isSelectable: false),
        MenuItem(value: "/d/sub", title: "sub/", detail: "directory", isSelectable: false),
        MenuItem(value: "/d/a.png", title: "a.png", detail: "image"),
        MenuItem(value: "/d/b.png", title: "b.png", detail: "image"),
    ]

    private static func multipleSelection(_ state: Menu.SelectionState<String>) -> Set<String>? {
        guard case let .multiple(values) = state else { return nil }
        return values
    }

    @Test
    func anItemIsSelectableByDefault() {
        let item = MenuItem(value: "a", title: "a", detail: nil)
        #expect(item.isSelectable)
        #expect(!MenuItem(value: "b", title: "b", detail: nil, isSelectable: false).isSelectable)
    }

    @Test
    func toggleOnANonSelectableItemDoesNothingInAMultipleMenu() {
        var state = Menu.SelectionState<String>.multiple(["/d/a.png"])
        for index in 0...1 {
            var focusedIndex = index
            let action = Menu.apply(
                key: .toggle, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex
            )
            #expect(action == .continue)
            #expect(Self.multipleSelection(state) == ["/d/a.png"])
            #expect(focusedIndex == index)
        }
    }

    @Test
    func toggleTicksAndUnticksASelectableItem() {
        var state = Menu.SelectionState<String>.multiple([])
        var focusedIndex = 2

        _ = Menu.apply(key: .toggle, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        #expect(Self.multipleSelection(state) == ["/d/a.png"])

        focusedIndex = 3
        _ = Menu.apply(key: .toggle, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        #expect(Self.multipleSelection(state) == ["/d/a.png", "/d/b.png"])

        focusedIndex = 2
        _ = Menu.apply(key: .toggle, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        #expect(Self.multipleSelection(state) == ["/d/b.png"])
    }

    @Test
    func selectAllLeavesOutTheNonSelectableItemsAndNoneClearsTheSelection() {
        var state = Menu.SelectionState<String>.multiple([])
        var focusedIndex = 0

        _ = Menu.apply(key: .selectAll, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        #expect(Self.multipleSelection(state) == ["/d/a.png", "/d/b.png"])

        _ = Menu.apply(key: .selectNone, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        #expect(Self.multipleSelection(state) == [])
    }

    @Test
    func enterConfirmsAMultipleMenuWhateverTheRowUnderTheCursor() {
        var state = Menu.SelectionState<String>.multiple(["/d/a.png"])
        var focusedIndex = 1
        let action = Menu.apply(
            key: .submit, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex
        )
        #expect(action == .submit)
        #expect(Self.multipleSelection(state) == ["/d/a.png"])
        #expect(focusedIndex == 1)
    }

    @Test
    func aSingleMenuIgnoresSelectability() {
        var state = Menu.SelectionState<String>.single(nil)
        var focusedIndex = 1
        let action = Menu.apply(
            key: .toggle, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex
        )
        #expect(action == .submit)
        guard case let .single(value) = state else {
            Issue.record("The state of a single menu must stay single.")
            return
        }
        #expect(value == "/d/sub")

        _ = Menu.apply(key: .selectAll, items: Self.menuItems, state: &state, focusedIndex: &focusedIndex)
        guard case .single = state else {
            Issue.record("Select all must not turn a single menu into a multiple one.")
            return
        }
    }

    @Test
    func aNonSelectableRowShowsNoCheckboxInAMultipleMenu() {
        let parent = Self.menuItems[0]
        let file = Self.menuItems[2]
        let ticked = Menu.SelectionState<String>.multiple(["/d/a.png"])
        let empty = Menu.SelectionState<String>.multiple([])

        #expect(Menu.checkboxMarker(for: parent, in: ticked) == "   ")
        #expect(Menu.checkboxMarker(for: file, in: ticked) == "[x]")
        #expect(Menu.checkboxMarker(for: file, in: empty) == "[ ]")
        // A single menu keeps its radio markers for every row.
        #expect(Menu.checkboxMarker(for: parent, in: .single("/d")) == "(x)")
        #expect(Menu.checkboxMarker(for: file, in: .single("/d")) == "( )")
    }

    @Test
    func theTitlesOfRowsWithAndWithoutACheckboxStayAligned() {
        let state = Menu.SelectionState<String>.multiple([])
        let parent = Self.menuItems[0]
        let file = Self.menuItems[2]

        for isFocused in [false, true] {
            // The menu frame draws every line through `fitLine`.
            let parentLine = Menu.fitLine(
                Menu.itemLine(for: parent, in: state, isFocused: isFocused, tableFocused: false),
                width: 80
            )
            let fileLine = Menu.fitLine(
                Menu.itemLine(for: file, in: state, isFocused: isFocused, tableFocused: false),
                width: 80
            )
            let parentPlain = TerminalANSIText.stripANSI(parentLine)
            let filePlain = TerminalANSIText.stripANSI(fileLine)
            let parentColumn = parentPlain.range(of: "..").map {
                parentPlain.distance(from: parentPlain.startIndex, to: $0.lowerBound)
            }
            let fileColumn = filePlain.range(of: "a.png").map {
                filePlain.distance(from: filePlain.startIndex, to: $0.lowerBound)
            }
            #expect(parentColumn != nil)
            #expect(parentColumn == fileColumn)
        }
    }

    // MARK: - Rows, title, and ticks across folders

    private static func entry(
        _ path: String,
        _ kind: TerminalAttachmentPickerEntry.Kind
    ) -> TerminalAttachmentPickerEntry {
        TerminalAttachmentPickerEntry(
            path: path,
            title: URL(fileURLWithPath: path).lastPathComponent,
            kind: kind
        )
    }

    @Test
    func theRowsOfAFolderTickOnlyFiles() {
        let directory = URL(fileURLWithPath: "/tmp/pick/dir", isDirectory: true)
        let entries = [
            Self.entry("/tmp/pick/dir/sub", .directory),
            Self.entry("/tmp/pick/dir/a.png", .image),
            Self.entry("/tmp/pick/dir/v.mp4", .video),
        ]

        let items = TerminalChat.attachmentPickerItems(in: directory, entries: entries)

        #expect(items.map(\.title) == ["..", "sub/", "a.png", "v.mp4"])
        #expect(items.map(\.value) == [
            "/tmp/pick", "/tmp/pick/dir/sub", "/tmp/pick/dir/a.png", "/tmp/pick/dir/v.mp4",
        ])
        #expect(items.map(\.detail) == ["parent directory", "directory", "image", "video"])
        #expect(items.map(\.isSelectable) == [false, false, true, true])
    }

    @Test
    func theRootFolderHasNoParentRow() {
        let items = TerminalChat.attachmentPickerItems(
            in: URL(fileURLWithPath: "/"),
            entries: [Self.entry("/a.png", .image)]
        )
        #expect(items.map(\.title) == ["a.png"])
    }

    @Test
    func theTitleCountsTheTicksOfEveryFolder() {
        let directory = URL(fileURLWithPath: "/tmp/pick/dir", isDirectory: true)
        #expect(
            TerminalChat.attachmentPickerTitle(directory: directory, selectedCount: 0)
                == "Attach image or video — /tmp/pick/dir"
        )
        #expect(
            TerminalChat.attachmentPickerTitle(directory: directory, selectedCount: 3)
                == "Attach image or video — /tmp/pick/dir · 3 selected"
        )
        #expect(TerminalChat.attachmentPickerHelpLines == [
            "↑/↓ move · Space/X toggle file · A all · N none · Enter open folder/attach · Esc/Q cancel"
        ])
    }

    @Test
    func theTitleFollowsEveryToggleOfTheFolderShown() {
        let directory = URL(fileURLWithPath: "/d", isDirectory: true)
        let folderFiles = ["/d/a.png", "/d/b.png"]
        let ticksOfOtherFolders = ["/other/x.png", "/d/b.png"]
        func title(_ folderSelection: Set<String>) -> String {
            TerminalChat.attachmentPickerTitle(
                directory: directory,
                selected: ticksOfOtherFolders,
                folderFilePaths: folderFiles,
                folderSelection: folderSelection
            )
        }

        // The menu opens on the ticks of this folder: the count is unchanged.
        #expect(title(["/d/b.png"]) == "Attach image or video — /d · 2 selected")
        // A tick in the folder shown counts at once, before any change of folder.
        #expect(title(["/d/a.png", "/d/b.png"]) == "Attach image or video — /d · 3 selected")
        // So does an untick, while the ticks of other folders stay counted.
        #expect(title([]) == "Attach image or video — /d · 1 selected")
        #expect(
            TerminalChat.attachmentPickerTitle(
                directory: directory,
                selected: [],
                folderFilePaths: folderFiles,
                folderSelection: []
            ) == "Attach image or video — /d"
        )
    }

    @Test
    func theMenuStartsFromTheTicksOfTheFolderItShows() {
        let selected = ["/other/x.png", "/d/a.png", "/d/sub/y.png"]
        #expect(
            TerminalChat.attachmentPickerFolderSelection(
                of: selected, folderFilePaths: ["/d/a.png", "/d/b.png"]
            ) == ["/d/a.png"]
        )
        #expect(
            TerminalChat.attachmentPickerFolderSelection(of: [], folderFilePaths: ["/d/a.png"]).isEmpty
        )
    }

    @Test
    func newTicksFollowTheOrderOfTheListingAfterTheEarlierOnes() {
        let merged = TerminalChat.mergedAttachmentSelection(
            ["/other/x.png"],
            folderFilePaths: ["/d/a.png", "/d/b.png", "/d/c.png"],
            folderSelection: ["/d/c.png", "/d/a.png"]
        )
        #expect(merged == ["/other/x.png", "/d/a.png", "/d/c.png"])
    }

    @Test
    func aFolderDropsItsUntickedFilesAndKeepsTheTicksOfOtherFolders() {
        let merged = TerminalChat.mergedAttachmentSelection(
            ["/other/x.png", "/d/b.png", "/d/a.png", "/another/z.png"],
            folderFilePaths: ["/d/a.png", "/d/b.png", "/d/c.png"],
            folderSelection: ["/d/a.png"]
        )
        #expect(merged == ["/other/x.png", "/d/a.png", "/another/z.png"])
    }

    @Test
    func allAndNoneActOnTheFolderShownOnly() {
        let folderFiles = ["/d/a.png", "/d/b.png", "/d/c.png"]
        let items = Self.menuItems + [MenuItem(value: "/d/c.png", title: "c.png", detail: "image")]
        var selected = ["/other/x.png", "/d/b.png"]

        // A: the menu starts from the ticks of this folder only.
        var state = Menu.SelectionState<String>.multiple(
            TerminalChat.attachmentPickerFolderSelection(of: selected, folderFilePaths: folderFiles)
        )
        var focusedIndex = 0
        _ = Menu.apply(key: .selectAll, items: items, state: &state, focusedIndex: &focusedIndex)
        selected = TerminalChat.mergedAttachmentSelection(
            selected,
            folderFilePaths: folderFiles,
            folderSelection: Self.multipleSelection(state) ?? []
        )
        #expect(selected == ["/other/x.png", "/d/b.png", "/d/a.png", "/d/c.png"])

        // N: only the files of this folder are unticked.
        state = .multiple(
            TerminalChat.attachmentPickerFolderSelection(of: selected, folderFilePaths: folderFiles)
        )
        _ = Menu.apply(key: .selectNone, items: items, state: &state, focusedIndex: &focusedIndex)
        selected = TerminalChat.mergedAttachmentSelection(
            selected,
            folderFilePaths: folderFiles,
            folderSelection: Self.multipleSelection(state) ?? []
        )
        #expect(selected == ["/other/x.png"])
    }

    // MARK: - Enter

    /// `.navigate` and `.confirm` as text, with the paths of their URLs.
    private static func described(_ step: TerminalAttachmentPickerStep?) -> String {
        switch step {
        case let .navigate(url)?: "navigate \(url.path)"
        case let .confirm(urls)?: "confirm \(urls.map(\.path).joined(separator: " "))"
        case nil: "none"
        }
    }

    private static let pickerDirectory = URL(fileURLWithPath: "/tmp/pick/dir", isDirectory: true)
    private static let pickerEntries = [
        entry("/tmp/pick/dir/sub", .directory),
        entry("/tmp/pick/dir/a.png", .image),
        entry("/tmp/pick/dir/v.mp4", .video),
    ]

    private static func step(on focusedPath: String, selected: [String]) -> String {
        described(
            TerminalChat.attachmentPickerStep(
                focusedPath: focusedPath,
                in: pickerDirectory,
                entries: pickerEntries,
                selected: selected
            )
        )
    }

    @Test
    func enterOnTheParentRowOpensTheParentFolderKeepingTheTicks() {
        #expect(Self.step(on: "/tmp/pick", selected: []) == "navigate /tmp/pick")
        #expect(
            Self.step(on: "/tmp/pick", selected: ["/tmp/pick/dir/a.png"]) == "navigate /tmp/pick"
        )
    }

    @Test
    func enterOnAFolderOpensIt() {
        #expect(Self.step(on: "/tmp/pick/dir/sub", selected: []) == "navigate /tmp/pick/dir/sub")
        #expect(
            Self.step(on: "/tmp/pick/dir/sub", selected: ["/tmp/pick/dir/a.png"])
                == "navigate /tmp/pick/dir/sub"
        )
    }

    @Test
    func enterOnAFileWithoutTicksAttachesThatFile() {
        #expect(Self.step(on: "/tmp/pick/dir/v.mp4", selected: []) == "confirm /tmp/pick/dir/v.mp4")
    }

    @Test
    func enterOnAFileWithTicksAttachesTheTicksOfEveryFolder() {
        let selected = ["/other/x.png", "/tmp/pick/dir/a.png"]
        #expect(
            Self.step(on: "/tmp/pick/dir/a.png", selected: selected)
                == "confirm /other/x.png /tmp/pick/dir/a.png"
        )
        // The file under the cursor is not added when it is not ticked.
        #expect(
            Self.step(on: "/tmp/pick/dir/v.mp4", selected: selected)
                == "confirm /other/x.png /tmp/pick/dir/a.png"
        )
    }

    @Test
    func enterOnARowOfNoMenuDoesNothing() {
        #expect(Self.step(on: "/tmp/pick/dir/gone.png", selected: []) == "none")
        // In `/` the parent row does not exist, so its path is no navigation.
        #expect(
            Self.described(
                TerminalChat.attachmentPickerStep(
                    focusedPath: "/",
                    in: URL(fileURLWithPath: "/"),
                    entries: [],
                    selected: []
                )
            ) == "none"
        )
    }

    // MARK: - Entries of a real folder

    private static func makeTemporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "zencode-attach-picker-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The attachment kind comes from the extension, so a byte is enough.
    private static func writeMedia(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data([0x01]).write(to: url)
        return url
    }

    @Test
    func theEntriesOfAFolderAreItsSubfoldersAndMediaFiles() throws {
        let folder = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: false
        )
        _ = try Self.writeMedia("b.png", in: folder)
        _ = try Self.writeMedia("a.jpg", in: folder)
        _ = try Self.writeMedia("clip.mp4", in: folder)
        _ = try Self.writeMedia(".hidden.png", in: folder)
        try Data("text".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        let entries = TerminalChat.attachmentPickerEntries(in: folder)
        let items = TerminalChat.attachmentPickerItems(in: folder.standardizedFileURL, entries: entries)

        #expect(entries.map(\.title) == ["sub", "a.jpg", "b.png", "clip.mp4"])
        #expect(entries.map(\.kind) == [.directory, .image, .image, .video])
        #expect(items.map(\.title) == ["..", "sub/", "a.jpg", "b.png", "clip.mp4"])
        #expect(items.map(\.isSelectable) == [false, false, true, true, true])
    }

    // MARK: - /attach with the picker

    /// A host that picks one file at a time, as every host did before the
    /// picker returned several.
    private struct SingleFilePickerHost: ChatInteractionHost {
        let file: URL?

        var capabilities: ChatChannelCapabilities { [.attachmentPicker] }

        func requestToolConsent(
            _ request: AgentToolAuthorizationRequest
        ) async -> ChatConsentDecision? {
            nil
        }

        func pickAttachment(startingAt directory: URL) async -> URL? {
            file
        }
    }

    @Test
    func aHostThatPicksOneFileOffersItAsTheOnlyChoice() async {
        let directory = URL(fileURLWithPath: "/tmp/pick", isDirectory: true)
        let file = URL(fileURLWithPath: "/tmp/pick/a.png")

        #expect(await SingleFilePickerHost(file: file).pickAttachments(startingAt: directory) == [file])
        #expect(await SingleFilePickerHost(file: nil).pickAttachments(startingAt: directory) == nil)
    }

    @Test
    func theSlotHostForwardsTheMultipleFilePicker() async {
        let directory = URL(fileURLWithPath: "/tmp/pick", isDirectory: true)
        let files = [
            URL(fileURLWithPath: "/tmp/pick/a.png"),
            URL(fileURLWithPath: "/tmp/pick/b.png"),
        ]
        let active = ScriptedChatInteractionHost(capabilities: [.attachmentPicker])
        await active.answerPickAttachments(files)
        let slotHost = ChatSlotInteractionHost(activeHost: active)

        let picked = await slotHost.pickAttachments(startingAt: directory)

        #expect(picked == files)
        #expect(await active.interactions == [.pickAttachments(startingAt: directory)])
    }

    @Test
    func attachWithoutArgumentsStagesEveryFileThePickerReturns() async throws {
        let home = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try Self.writeMedia("a.png", in: home)
        let second = try Self.writeMedia("b.jpg", in: home)
        let third = try Self.writeMedia("c.mov", in: home)

        try await withChatHarness(
            hostCapabilities: [.attachmentPicker],
            userHomeDirectoryURL: home
        ) { harness in
            await harness.host.answerPickAttachments([first, second, third])

            let outcome = await harness.controller.handleCommandLine("/attach", context: [])

            #expect(
                await harness.host.interactions
                    == [.pickAttachments(startingAt: home.standardizedFileURL)]
            )
            #expect(outcome.notices.first == .attachmentsAdded(addedCount: 3, pendingCount: 3))
            #expect(harness.controller.pendingAttachments.map(\.originalFilename) == [
                "a.png", "b.jpg", "c.mov",
            ])
            #expect(harness.controller.pendingAttachments.map(\.kind) == [.image, .image, .video])
        }
    }

    @Test
    func attachAddsThePickedFilesToTheOnesAlreadyStaged() async throws {
        let home = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try Self.writeMedia("a.png", in: home)
        let second = try Self.writeMedia("b.png", in: home)

        try await withChatHarness(
            hostCapabilities: [.attachmentPicker],
            userHomeDirectoryURL: home
        ) { harness in
            await harness.host.answerPickAttachments([first])
            await harness.host.answerPickAttachments([second])

            _ = await harness.controller.handleCommandLine("/attach", context: [])
            let outcome = await harness.controller.handleCommandLine("/attach", context: [])

            #expect(outcome.notices.first == .attachmentsAdded(addedCount: 1, pendingCount: 2))
            #expect(harness.controller.pendingAttachments.map(\.originalFilename) == ["a.png", "b.png"])
        }
    }

    @Test
    func aCancelledOrEmptyPickerLeavesThePendingAttachmentsAlone() async throws {
        let home = try Self.makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = try Self.writeMedia("a.png", in: home)

        try await withChatHarness(
            hostCapabilities: [.attachmentPicker],
            userHomeDirectoryURL: home
        ) { harness in
            await harness.host.answerPickAttachments([file])
            _ = await harness.controller.handleCommandLine("/attach", context: [])
            let staged = harness.controller.pendingAttachments
            #expect(staged.count == 1)

            // The operator cancelled.
            await harness.host.answerPickAttachments(nil)
            let cancelled = await harness.controller.handleCommandLine("/attach", context: [])
            #expect(cancelled == ChatCommandOutcome(notices: [.attachmentSelectionCancelled]))

            // The picker returned no file.
            await harness.host.answerPickAttachments([])
            let empty = await harness.controller.handleCommandLine("/attach", context: [])
            #expect(empty == ChatCommandOutcome(notices: [.attachmentSelectionCancelled]))

            #expect(harness.controller.pendingAttachments == staged)
        }
    }
}
