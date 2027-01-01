//
//  ChatConsentText.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The texts of a tool-consent request that the terminal card and the macOS
//  app's consent sheet write the same way. The layout, the cut of a long
//  command, and the styling stay with each front end.
//

/// The texts of a tool-consent request shared by the terminal card
/// (`LocalExecPermissionAuthorizer`) and the macOS app's consent sheet.
public enum ChatConsentText {
    /// The one-line scope of "Always" a consent card shows for `request`. It is
    /// saved for every session and folder: for `local.exec` it covers the
    /// executables, or the exact command when they cannot all be told with what
    /// they are given or a redirection writes a file; for any other gated tool,
    /// the exact request.
    public static func alwaysScopeText(for request: AgentToolAuthorizationRequest) -> String {
        switch LocalExecPermissionPolicy.alwaysGrant(for: request) {
        case .executables: executablesScopeText
        case .operation: exactRequestScopeText
        }
    }

    /// The scope of "Always" by tool name only. For a `local.exec` command that
    /// is approved as a whole, ``alwaysScopeText(for:)`` says so.
    public static func alwaysScopeText(forToolName toolName: String) -> String {
        toolName == "local.exec" ? executablesScopeText : exactRequestScopeText
    }

    private static let executablesScopeText = "always · remembered across sessions"
    private static let exactRequestScopeText = "always · this exact request, across sessions"

    /// Collapses newlines, tabs, and repeated whitespace into single spaces,
    /// so an untrusted field becomes one logical line.
    static func singleLined(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `text` without the terminal control characters (ESC, CSI/OSC
    /// introducers, carriage return, bell, …) of an untrusted request field,
    /// so a crafted command or title cannot clear, overwrite, or spoof a
    /// consent surface. Newlines and tabs are kept; other control characters
    /// become a space.
    static func sanitized(_ text: String) -> String {
        LocalExecPermissionPolicy.sanitizedForTerminal(text)
    }

    /// An untrusted request field as one line: ``sanitized(_:)``, then
    /// ``singleLined(_:)``.
    public static func oneLine(_ text: String) -> String {
        singleLined(sanitized(text))
    }
}
