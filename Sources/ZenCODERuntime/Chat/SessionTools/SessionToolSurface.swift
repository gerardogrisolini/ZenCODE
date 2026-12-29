//
//  SessionToolSurface.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  Where the user of a session is: the words the texts of the `sessions.*`
//  tools have for that place.
//

/// Where a session is for its user, as the `sessions.*` tools name it.
public enum SessionToolSurface: Sendable {
    /// In the window of the app.
    case app
    /// In a terminal of its own, apart from the session that calls.
    case terminal

    /// Why `sessions.answer` cannot answer a request.
    public var userOnlyText: String {
        "Only the user can decide this request, in \(place). Ask the user to look at it there."
    }

    /// What follows such a request where a session is described.
    package var userOnlyRequestText: String {
        "Only the user can decide it, in \(place): ask the user to look at it there."
    }

    /// Who shows the options a description leaves out.
    package var optionsViewer: String {
        place
    }

    /// What `sessions.stop` calls a line without a text that waited for an
    /// answer.
    package var waitingLine: String {
        switch self {
        case .app: "What the app was asking there"
        case .terminal: "What the terminal was asking there"
        }
    }

    private var place: String {
        switch self {
        case .app: "the app"
        case .terminal: "the terminal of that session"
        }
    }
}
