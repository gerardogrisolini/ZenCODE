#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
#if canImport(os)
import os
#endif
import ZenCODERuntime

extension TerminalInteractiveLineReader {
    /// What the `/subagent` detail does with the panel keys. The `/artifacts`
    /// panel routes its keys through the same modes: its file list is a
    /// ``list``, a file's diff a ``detail``. Both open modes are modal: the
    /// panel hides the input panel and owns every key but end-of-input,
    /// swallowing those it does not bind, so the draft never changes behind
    /// it. The `/memory` panel adds the list with a search (``memoryList(isEditingSearch:isFiltered:)``)
    /// and the two modes of an entry that may be changed (``memoryDetail(_:)``,
    /// ``memoryDeleteConfirmation``).
    enum SubAgentDetailMode: Sendable, Equatable {
        /// No detail is open: every key belongs to the draft.
        case closed
        /// The detail lists the sub-agents in progress, and binds its
        /// navigation keys, `Enter` and `q` besides `Esc`.
        case list
        /// The list of the `/memory` entries, with a search: the navigation
        /// keys, `Enter` and `Esc` as in ``list``, but every typed character
        /// (`q`, `Q` and `/` included), a paste and `Backspace` edit the search
        /// (``TerminalSubAgentDetailAction/memorySearch(_:)``), so `q` does not
        /// close the list. The two values only choose the help the border
        /// shows: whether the operator is typing a search, and whether the
        /// list is filtered by one; they change no key.
        case memoryList(isEditingSearch: Bool, isFiltered: Bool)
        /// The detail shows an agent, and binds only the keys that scroll it
        /// and `Esc`.
        case detail
        /// The detail of a `/memory` entry the operator may act on: the keys
        /// of ``detail``, and the letters of `actions`, in either case.
        case memoryDetail(MemoryEntryActions)
        /// The detail of an `/artifacts` file whose whole file can be shown
        /// (``FileChangeArtifactDiff/canShowWholeFile(_:contextLines:lineLimit:)``):
        /// the keys of ``detail``, and `F`, in either case
        /// (``TerminalSubAgentDetailAction/toggleWholeFile``). The value only
        /// chooses the help the border shows, whether `F` switches to the
        /// whole file or back to the changed lines; it changes no key.
        case artifactDetail(showsWholeFile: Bool)
        /// The confirmation of deleting a `/memory` entry: only `Y` confirms,
        /// `N` and `Esc` cancel, and every other key, `Enter` included, is
        /// swallowed.
        case memoryDeleteConfirmation
    }

    /// The actions of the detail of a `/memory` entry: the ones its grant
    /// allows, the ones that apply to the entry shown.
    struct MemoryEntryActions: OptionSet, Sendable {
        let rawValue: Int

        /// `A`: archive an active entry.
        static let archive = MemoryEntryActions(rawValue: 1 << 0)
        /// `R`: restore an archived entry.
        static let restore = MemoryEntryActions(rawValue: 1 << 1)
        /// `D`: delete the entry, after a confirmation.
        static let delete = MemoryEntryActions(rawValue: 1 << 2)

        /// The action a letter asks for, in either case, if `self` has it.
        func action(forLetter letter: String) -> TerminalSubAgentDetailAction.MemoryEntryAction? {
            switch letter.lowercased() {
            case "a" where contains(.archive): .archive
            case "r" where contains(.restore): .restore
            case "d" where contains(.delete): .delete
            default: nil
            }
        }
    }

    /// Sets what the `/subagent` detail does with the panel keys and the
    /// panel mode override that goes with it in one critical section, so no
    /// reader of the panel state (the key routing, a render snapshot) sees the
    /// mode of one and the panel mode of the other;
    /// ``SubAgentDetailMode/closed`` gives every key back to the draft.
    /// Synchronous like ``setSharedChatReaderOpen(_:)`` so the routing
    /// changes before the next key is reduced, and it does not render: the
    /// caller redraws the panel with ``refreshPanel()``. The mode survives
    /// panel stops and resumes; only the chat loop that opened the detail
    /// changes it.
    func setSubAgentDetailMode(
        _ mode: SubAgentDetailMode,
        panelModeOverride override: TerminalPanelModeOverride?
    ) {
        withPanelLock { state in
            state.panelSubAgentDetailMode = mode
            if mode != .closed {
                state.editor.resetPressAndHold()
            }
            applyPanelOverlayLocked(override, state: &state)
        }
    }

    /// Semantic action of a key for the `/subagent` detail in `mode`, or
    /// `nil` for a key the detail does not bind, which the open panel
    /// swallows in either mode. In both modes the arrows, the page keys and
    /// `Home`/`End` scroll (the controller turns the arrows into the list
    /// focus) and `Esc` closes. Only the list binds `Enter` (open the focused
    /// agent) and `q`/`Q` (``TerminalSubAgentDetailAction/closeList``, which
    /// closes only the list): in an agent's detail they are swallowed too.
    /// The `/memory` list, ``SubAgentDetailMode/memoryList(isEditingSearch:isFiltered:)``,
    /// keeps the navigation, `Enter` (open) and `Esc` of the list but gives
    /// every typed character, `q`, `Q` and `/` included, and every paste to
    /// its search (``TerminalSubAgentDetailAction/memorySearch(_:)``, `input`),
    /// and `Backspace` too (`deleteBackward`); its other keys are swallowed.
    /// Only ``SubAgentDetailMode/memoryDetail(_:)`` binds `A`, `R` and `D` (and
    /// only those its actions allow), only ``SubAgentDetailMode/artifactDetail(showsWholeFile:)``
    /// binds `F` (the whole file of an `/artifacts` file), and only
    /// ``SubAgentDetailMode/memoryDeleteConfirmation`` binds `Y` (confirm), `N`
    /// and `Esc` (cancel): there every other key, scrolling included, is
    /// swallowed.
    static func subAgentDetailAction(
        for key: Key,
        mode: SubAgentDetailMode
    ) -> TerminalSubAgentDetailAction? {
        switch (mode, key) {
        case (.closed, _): nil
        case (.memoryDeleteConfirmation, .character("y")), (.memoryDeleteConfirmation, .character("Y")):
            .memoryEntry(.confirmDelete)
        case (.memoryDeleteConfirmation, .character("n")), (.memoryDeleteConfirmation, .character("N")),
             (.memoryDeleteConfirmation, .cancel):
            .memoryEntry(.cancelDelete)
        case (.memoryDeleteConfirmation, _): nil
        case let (.memoryList, .character(text)), let (.memoryList, .paste(text)):
            .memorySearch(.input(text))
        case (.memoryList, .backspace): .memorySearch(.deleteBackward)
        case (.memoryList, .enter), (.memoryList, .newline): .confirm
        case (_, .up): .scrollUp
        case (_, .down): .scrollDown
        case (_, .pageUp): .pageUp
        case (_, .pageDown): .pageDown
        case (_, .home), (_, .bufferStart): .top
        case (_, .end), (_, .bufferEnd): .bottom
        case (_, .cancel): .close
        case (.list, .enter), (.list, .newline): .confirm
        case (.list, .character("q")), (.list, .character("Q")): .closeList
        case let (.memoryDetail(actions), .character(letter)):
            actions.action(forLetter: letter).map(TerminalSubAgentDetailAction.memoryEntry)
        case (.artifactDetail, .character("f")), (.artifactDetail, .character("F")): .toggleWholeFile
        default: nil
        }
    }
}
