//
//  MemoryTool+Project.swift
//  ZenCODE
//
//  The `project` argument of the read tools: the memory of a known project,
//  read by an agent that works across projects.
//

import Foundation
import ToolCore

extension MemoryTool {
    /// The name of the argument that points a read tool at a known project.
    static let projectArgumentName = "project"

    /// The project a read names with `project`.
    struct ProjectRead: Sendable, Equatable {
        /// What the agent passed, trimmed: the name or the absolute path.
        let reference: String
        /// The known project it names. Folders that share a name are the same
        /// project and one graph (see ``ProjectStorageKey``); this is the first
        /// of them, in the order of ``KnownProjects``.
        let project: KnownProject

        /// The folder whose workspace graph is read.
        var workspace: URL {
            URL(fileURLWithPath: project.path, isDirectory: true)
        }

        /// The first line of every result of a read of a project: it names the
        /// project and what kind of read it was.
        var headline: String {
            "Memory of project \(project.name) (\(project.path)): read-only, entries of all authors."
        }

        /// The project as the `rawResult` of a read reports it.
        var json: JSONValue {
            .object([
                "name": .string(project.name),
                "path": .string(project.path),
                "readOnly": .bool(true),
            ])
        }
    }

    /// Why a `project` argument is not accepted. The descriptions are written
    /// for the model that passed it.
    enum ProjectArgumentError: LocalizedError, Equatable {
        /// A session whose role does not work across projects passed `project`.
        case organizerOnly(tool: String)
        /// A tool that changes memory was given `project`, for any role.
        case readOnly(tool: String)
        case notAString(tool: String)
        case blank(tool: String)
        case notKnown(tool: String, reason: KnownProjectResolutionError)

        var errorDescription: String? {
            switch self {
            case let .organizerOnly(tool):
                return "\(tool) project: the project argument is only available to the Organizer. "
                    + "Omit it to use the memory of your own project."
            case let .readOnly(tool):
                return "\(tool) does not accept project: the memory of another project is read-only. "
                    + "Omit project to change your own memory."
            case let .notAString(tool):
                return "\(tool) project must be a string: the name or the absolute path "
                    + "of a known project."
            case let .blank(tool):
                return "\(tool) project is empty: pass the name or the absolute path "
                    + "of a known project (see Known projects), or omit it."
            case let .notKnown(tool, reason):
                return "\(tool) project: \(reason.errorDescription ?? "\(reason)")"
            }
        }
    }

    /// The `project` an argument list carries; `nil` when it is absent or
    /// `null`, which is how a client spells an optional it leaves out.
    private static func projectArgument(in arguments: [String: JSONValue]) -> JSONValue? {
        switch arguments[projectArgumentName] {
        case nil, .null?:
            return nil
        case let value?:
            return value
        }
    }

    /// The project a read tool is pointed at, resolved among the known
    /// projects; `nil` when `arguments` has no `project`, which reads the memory
    /// of the session as always.
    ///
    /// - Throws: ``ProjectArgumentError`` when the session's role does not work
    ///   across projects, when `project` is not a non-empty string, or when it
    ///   names no known project. Nothing is read before it throws.
    static func projectRead(
        in arguments: [String: JSONValue],
        context: MemoryToolContext,
        tool: String
    ) throws -> ProjectRead? {
        guard let argument = projectArgument(in: arguments) else {
            return nil
        }
        guard context.profileRole?.worksAcrossProjects == true else {
            throw ProjectArgumentError.organizerOnly(tool: tool)
        }
        guard let reference = argument.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ProjectArgumentError.notAString(tool: tool)
        }
        guard !reference.isEmpty else {
            throw ProjectArgumentError.blank(tool: tool)
        }
        // Folders with the same name share one memory, so several matches are
        // not an error: any of them addresses the same graph.
        guard let project = KnownProjects.matches(for: reference).first else {
            throw ProjectArgumentError.notKnown(
                tool: tool,
                reason: .notKnown(reference: reference)
            )
        }
        return ProjectRead(reference: reference, project: project)
    }

    /// Refuses `project` on a tool that changes memory, for every role: the
    /// memory of another project is read-only.
    static func rejectProject(
        in arguments: [String: JSONValue],
        tool: String
    ) throws {
        if projectArgument(in: arguments) != nil {
            throw ProjectArgumentError.readOnly(tool: tool)
        }
    }

    /// ``citedPathsRoot(for:detail:)`` of a read: the project's folder when a
    /// project is read, the session's workspace otherwise.
    static func citedPathsRoot(
        for context: MemoryToolContext,
        project: ProjectRead?,
        detail: RenderDetail
    ) -> URL? {
        guard let project else {
            return citedPathsRoot(for: context, detail: detail)
        }
        return detail == .full ? project.workspace : nil
    }

    /// `text` as the result of a read of `project`, if any: its headline comes
    /// first.
    static func text(_ text: String, readingProject project: ProjectRead?) -> String {
        guard let project else { return text }
        return "\(project.headline)\n\(text)"
    }

    /// `result` with the project of a read added to it, if any.
    static func rawResult(
        _ fields: [String: JSONValue],
        readingProject project: ProjectRead?
    ) -> JSONValue {
        var fields = fields
        if let project {
            fields["project"] = project.json
        }
        return .object(fields)
    }
}
