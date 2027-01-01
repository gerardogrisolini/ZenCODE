//
//  SessionToolHost.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  Who runs the `sessions.*` tools: the host of the sessions they work on.
//

/// One call of a ``SessionTool``.
public struct SessionToolCall: Sendable {
    public let tool: SessionTool
    public let arguments: SessionToolArguments

    public init(tool: SessionTool, arguments: SessionToolArguments) {
        self.tool = tool
        self.arguments = arguments
    }
}

/// The host of the sessions the `sessions.*` tools work on. A session offers
/// and runs those tools only when its runner was built with one; its delegated
/// agents never do. They ask the user's consent only under a read-only grant,
/// for a call that sends to another session.
public struct SessionToolHost: Sendable {
    /// Runs one call and returns what the model reads.
    let run: @Sendable (SessionToolCall) async throws -> String
    /// Where the sessions are for their user: the words of ``descriptors``.
    private let surface: SessionToolSurface
    /// What the system prompt says of the tools, in a section of its own,
    /// for a session that may call one of them; `nil` adds no section.
    let instructions: String?

    /// - Parameters:
    ///   - surface: Where the sessions are for their user.
    ///   - instructions: A section of the system prompt, for a session whose
    ///     tool selection allows one of the tools; `nil`, the default, adds
    ///     none.
    ///   - run: Runs one call and returns what the model reads. The text of an
    ///     error it throws (``SessionToolError``) is what the model reads.
    public init(
        surface: SessionToolSurface = .app,
        instructions: String? = nil,
        run: @escaping @Sendable (SessionToolCall) async throws -> String
    ) {
        self.surface = surface
        self.instructions = instructions
        self.run = run
    }

    /// The descriptors of every ``SessionTool``.
    public var descriptors: [DirectToolDescriptor] {
        Self.descriptors(for: surface)
    }

    /// The descriptors of a host on `surface`, for what lists the tools
    /// without hosting any session.
    package static func descriptors(for surface: SessionToolSurface) -> [DirectToolDescriptor] {
        SessionTool.allCases.map { DirectToolDescriptor(toolDescriptor: $0.descriptor(for: surface)) }
    }
}
