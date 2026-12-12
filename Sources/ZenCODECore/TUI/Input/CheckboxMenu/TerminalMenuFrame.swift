//
//  TerminalMenuFrame.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

/// Context a menu or prompt frame shows in its top border.
enum TerminalMenuFrame {
    /// The label that the menu and prompt frames opened by this task draw in
    /// their top border (`╭─ Label ───╮`). It is task-local, so a caller scopes
    /// it with `TerminalMenuFrame.$title.withValue(_:operation:)` and every
    /// menu or prompt opened inside that scope shows it. `nil` draws the plain
    /// border (`╭────╮`).
    @TaskLocal static var title: String?
}
