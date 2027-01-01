//
//  SessionTool.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The tools of the sessions of a host, `sessions.*`: what a model reads about
//  each of them, and how a call is presented.
//

import ToolCore

/// A tool on the sessions of the host. None of them deletes a session, and only
/// an `/exit` that ``send`` takes closes one.
public enum SessionTool: String, CaseIterable, Codable, Sendable {
    case list = "sessions.list"
    case open = "sessions.open"
    case send = "sessions.send"
    case message = "sessions.message"
    case status = "sessions.status"
    case read = "sessions.read"
    case answer = "sessions.answer"
    case stop = "sessions.stop"
    case show = "sessions.show"
}

extension SessionTool {
    /// Whether the tool gives another session text or work. Under a read-only
    /// grant such a call asks the user first: that session may do what the
    /// calling one may not.
    var sendsToAnotherSession: Bool {
        switch self {
        case .open, .send, .message, .answer: true
        case .list, .status, .read, .stop, .show: false
        }
    }

    /// The tool as the model of a session on `surface` reads it.
    ///
    /// None of the tools declares a host contract. Once one of them declares
    /// an effect, the Core offers a read-only profile only those that do: an
    /// Assistant configured read-only could not open or prompt a session.
    public func descriptor(for surface: SessionToolSurface) -> ToolDescriptor {
        ToolDescriptor(
            name: rawValue,
            description: summary(for: surface),
            inputSchema: inputSchema,
            presentation: presentation
        )
    }

    /// The description the model chooses the tool by.
    private func summary(for surface: SessionToolSurface) -> String {
        switch self {
        case .list:
            switch surface {
            case .app:
                "Lists the open sessions (short id, project, title, agent, model, state) and the known projects. "
                    + "Call it first whenever you need a session id or a project name, or the user asks what is open."
            case .terminal:
                "Lists the sessions you opened (short id, project, title, agent, model, state) and the known "
                    + "projects. Call it first whenever you need a session id or a project name, or the user asks "
                    + "what is open."
            }
        case .open:
            switch surface {
            case .app:
                "Opens a new session in a known project, without changing the session shown on screen. Use it "
                    + "when the user wants work started in a project, or apart from the open sessions. If it is "
                    + "still opening when this returns, it goes on by itself."
            case .terminal:
                "Opens a new session in a known project, in a new tab of the user's terminal, without leaving "
                    + "the current one. Use it when the user wants work started in another project, or apart from "
                    + "this session."
            }
        case .send:
            "Sends a prompt to a session: new work, or the next request. If the session is working, the prompt "
                + "waits in its queue until the turn ends; to reach the agents during the turn use sessions.message. "
                + "The only slash commands accepted are /plan, /goal, /review, /models, /think and /exit, but not "
                + "/plan delete and /plan clear, which only the user can run. /exit closes the session, after the "
                + "work ahead of it; what /sessions save did not keep is lost. Send it only when the user asks to "
                + "close that session."
        case .message:
            "Writes in the shared chat of a session, to correct, add to or ask about the work in progress while its "
                + "turn runs. For new work use sessions.send."
        case .status:
            "Summarizes one session: phase, last outcome, current activity, files, tasks, sub-agents, queue, and "
                + "the requests waiting for an answer, with an id when you can answer them. Use it when the user asks "
                + "how a session is going, and before sessions.answer."
        case .read:
            "Reads the text of a session, one page at a time: its last answer or its shared chat. Use it when the "
                + "user wants to know what the agents wrote; for progress use sessions.status."
        case .answer:
            "Answers a question a session is waiting on, with its options or in words, as the user decided. Take the "
                + "request id from sessions.status. A request without an id is the user's alone, "
                + Self.userOnlyRequests(on: surface)
        case .stop:
            "Stops the running turn of a session at once, with its sub-agents, or, without a turn, the command that "
                + "waits for an answer. The session stays open, and the next prompt of its queue starts. Use it only "
                + "when the user asks to stop."
        case .show:
            switch surface {
            case .app:
                "Shows a session in the app and brings the app to the front. Use it when the user asks to see it. "
                    + "The screen stays as it is while the user writes, or while the session on it waits for an "
                    + "answer. While the session to show waits for something only the user can decide, it is "
                    + "selected, but the app stays where it is: ask the user to go there."
            case .terminal:
                "Brings the tab of a session to the front. Use it when the user asks to see it."
            }
        }
    }

    /// Where the requests are that `sessions.answer` cannot answer.
    private static func userOnlyRequests(on surface: SessionToolSurface) -> String {
        switch surface {
        case .app: "in the app: a permission, a file to choose, a menu that the user or the app opened."
        case .terminal: "in the tab of that session: a permission, a file to choose, a menu that the user opened."
        }
    }

    private var inputSchema: String {
        switch self {
        case .list:
            Self.schema([:])
        case .open:
            Self.schema(
                [
                    "project": Self.text("Name or path of a project listed by sessions.list."),
                    "agent": Self.text("Name of the agent of the session. Omit it for the default."),
                    "model": Self.text("Name or id of the model of the session. Omit it for the default."),
                    "prompt": Self.text(
                        "First prompt, which the session starts working on at once. The rules of sessions.send hold."
                    )
                ],
                required: ["project"]
            )
        case .send:
            Self.sessionSchema(["text": Self.text("The prompt.")], required: ["text"])
        case .message:
            Self.sessionSchema(
                [
                    "text": Self.text("The message."),
                    "to": Self.text(
                        "Who receives it: \"coordinator\" (default), \"all\", or the name of a sub-agent from "
                            + "sessions.status."
                    )
                ],
                required: ["text"]
            )
        case .status, .stop, .show:
            Self.sessionSchema()
        case .read:
            Self.sessionSchema([
                "source": .object([
                    "type": .string("string"),
                    "enum": .array([.string("answer"), .string("chat")]),
                    "description": .string("\"answer\" (default) is the last answer, \"chat\" the shared chat.")
                ]),
                "page": .object([
                    "type": .string("integer"),
                    "minimum": .number(1),
                    "description": .string("Page of the text, starting at 1 (default 1).")
                ])
            ])
        case .answer:
            Self.sessionSchema(
                [
                    "request": Self.text("Id of the waiting request, from sessions.status."),
                    "choices": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("string")]),
                        "description": .string("The chosen options, by id or by exact name.")
                    ]),
                    "text": Self.text("Answer in words, for a request that takes words.")
                ],
                required: ["request"]
            )
        }
    }

    private var presentation: ToolPresentationDefinition {
        switch self {
        case .list:
            .standard(title: "Sessions", action: "List", kind: .read)
        case .open:
            .standard(title: "Session", action: "Open", kind: .create, targetKeyPaths: ["project"])
        case .send:
            Self.sessionPresentation(action: "Prompt", kind: .communicate)
        case .message:
            Self.sessionPresentation(action: "Message", kind: .communicate)
        case .status:
            Self.sessionPresentation(action: "Inspect", kind: .inspect)
        case .read:
            Self.sessionPresentation(action: "Read", kind: .read)
        case .answer:
            Self.sessionPresentation(action: "Answer", kind: .communicate)
        case .stop:
            Self.sessionPresentation(action: "Stop", kind: .manage)
        case .show:
            Self.sessionPresentation(action: "Show", kind: .manage)
        }
    }

    private static func sessionPresentation(action: String, kind: ToolPresentationKind) -> ToolPresentationDefinition {
        .standard(title: "Session", action: action, kind: kind, targetKeyPaths: ["session"])
    }

    private static func sessionSchema(_ properties: [String: JSONValue] = [:], required: [String] = []) -> String {
        schema(
            properties.merging(["session": text("Id of the session, from sessions.list.")]) { $1 },
            required: ["session"] + required
        )
    }

    private static func schema(_ properties: [String: JSONValue], required: [String] = []) -> String {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
            "additionalProperties": .bool(false)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(JSONValue.string))
        }
        return JSONValue.object(schema).compactString(sortedKeys: true)
    }

    private static func text(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }
}
