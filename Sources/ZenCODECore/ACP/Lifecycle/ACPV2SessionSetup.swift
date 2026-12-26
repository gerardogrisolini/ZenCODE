//
//  ACPV2SessionSetup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import ToolCore

/// What a request that opens a session asks for, read before anything of the
/// session is claimed or created.
struct ACPSessionSetup {
    /// The parameters the creation and the restore read by themselves.
    let params: [String: Any]
    /// The text to append to the system prompt; `nil` when the request has
    /// none (see ``ZenCODEACPBridge/clientSystemPrompt(from:)``).
    let clientSystemPrompt: String?
    let additionalDirectories: [URL]
    /// The values the client gives the session's options as it opens it.
    var initialValues: [ACPConfigValue] = []

    /// Reads a v1 request, whose parameters are tolerant.
    init(v1 params: [String: Any]) throws {
        self.params = params
        clientSystemPrompt = try ZenCODEACPBridge.clientSystemPrompt(from: params)
        additionalDirectories = try ZenCODEACPBridge.additionalDirectories(from: params)
        initialValues = try ACPConfigValue.initialValues(
            from: params["configOptions"].map(JSONValue.init(jsonObject:)), version: .v1
        )
    }

    /// Reads an ACP v2 `method`, whose parameters are strict: anything the
    /// protocol does not admit refuses the request, and any parameter it does
    /// not define is ignored. The MCP servers are always a list, because in v2
    /// a request without one asks for none.
    init(v2 params: [String: Any], method: String) throws {
        let request = JSONValue(jsonObject: params).objectValue ?? [:]
        guard let cwd = request["cwd"]?.stringValue, Self.isAbsolutePath(cwd) else {
            throw ACPError.invalidParams("\(method) requires params.cwd, an absolute path.")
        }
        self.params = [
            "cwd": cwd,
            "mcpServers": try ACPV2MCPServerParser.servers(from: request["mcpServers"]).map(\.jsonObject)
        ]
        clientSystemPrompt = try ZenCODEACPBridge.clientSystemPrompt(from: params)
        additionalDirectories = try ZenCODEACPBridge.additionalDirectories(from: params)
        initialValues = try ACPConfigValue.initialValues(from: request["configOptions"], version: .v2)
    }

    static func isAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0")
    }
}

/// An ACP v2 `session/resume`.
struct ACPV2ResumeRequest {
    let sessionID: String
    let setup: ACPSessionSetup
    let replaysHistory: Bool

    init(_ params: [String: Any]) throws {
        guard let sessionID = ZenCODEACPBridge.sessionIDV2(from: params) else {
            throw ACPError.invalidParams("session/resume requires params.sessionId.")
        }
        self.sessionID = sessionID
        setup = try ACPSessionSetup(v2: params, method: "session/resume")
        switch params["replayFrom"].map(JSONValue.init(jsonObject:)) {
        case nil, .null:
            replaysHistory = false
        case let .object(cursor) where cursor["type"]?.stringValue == "start":
            replaysHistory = true
        default:
            throw ACPError.invalidParams("session/resume supports only params.replayFrom of type \"start\".")
        }
    }
}

/// A value the client gives a config option: with `session/set_config_option` on
/// ACP v2, and as it opens a session on both versions.
struct ACPConfigValue: Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case id(String)
        case boolean(Bool)
    }

    let configID: String
    let value: Value

    init(configID: String, value: Value) {
        self.configID = configID
        self.value = value
    }

    /// Reads an initial value of ACP v1, where only a boolean has a `type`: any
    /// other value is an id, whatever `type` it comes with.
    init(v1 entry: JSONValue) throws {
        guard entry.objectValue?["type"]?.stringValue != "boolean" else {
            try self.init(entry)
            return
        }
        guard let configID = entry.objectValue?["configId"]?.stringValue,
              let id = entry.objectValue?["value"]?.stringValue else {
            throw ACPError.invalidParams("A config option value requires a configId and a value.")
        }
        self.init(configID: configID, value: .id(id))
    }

    /// Reads the fields `session/set_config_option` and an initial value share on
    /// ACP v2.
    init(_ entry: JSONValue) throws {
        guard let fields = entry.objectValue, let configID = fields["configId"]?.stringValue else {
            throw ACPError.invalidParams("A config option value requires a configId.")
        }
        self.configID = configID
        switch (fields["type"]?.stringValue, fields["value"]) {
        case let ("id", .string(id)):
            value = .id(id)
        case let ("boolean", .bool(flag)):
            value = .boolean(flag)
        case ("id", _), ("boolean", _):
            throw ACPError.invalidParams("The value of config option \(configID) does not match its type.")
        case let (type, _):
            throw ACPError.invalidParams(
                "Config option \(configID) requires a value of type \"id\" or \"boolean\", not \(type ?? "none")."
            )
        }
    }

    /// The `configOptions` of a setup request, in order. A malformed entry, a
    /// type the bridge does not support, or an option named twice refuses the
    /// request, also for an option the session does not have.
    static func initialValues(from value: JSONValue?, version: ACPProtocolVersion) throws -> [ACPConfigValue] {
        let entries: [JSONValue]
        switch value {
        case nil, .null:
            return []
        case let .array(array):
            entries = array
        default:
            throw ACPError.invalidParams("params.configOptions must be an array.")
        }
        let values = try entries.map { version == .v1 ? try ACPConfigValue(v1: $0) : try ACPConfigValue($0) }
        guard Set(values.map(\.configID)).count == values.count else {
            throw ACPError.invalidParams("params.configOptions names an option twice.")
        }
        return values
    }
}

/// Reads the `mcpServers` of an ACP v2 setup request, and gives them in the one
/// shape ``ZenCODEACPBridge/mcpServerDefinitions(from:)`` reads exactly. No
/// error names a value of `env` or `headers`: they are credentials.
enum ACPV2MCPServerParser {
    /// The headers the MCP transport sets by itself, lowercased: a client does
    /// not replace them.
    private static let transportHeaders: Set<String> = [
        "accept", "content-type", "mcp-protocol-version", "mcp-session-id"
    ]

    static func servers(from value: JSONValue?) throws -> [JSONValue] {
        let entries: [JSONValue]
        switch value {
        case nil, .null:
            return []
        case let .array(array):
            entries = array
        default:
            throw ACPError.invalidParams("params.mcpServers must be an array.")
        }
        var names = Set<String>()
        return try entries.map { entry in
            guard let fields = entry.objectValue, let name = fields["name"]?.stringValue?.nilIfBlank else {
                throw ACPError.invalidParams("An MCP server requires a name.")
            }
            guard names.insert(name).inserted else {
                throw ACPError.invalidParams("params.mcpServers names \(name) twice.")
            }
            return try server(named: name, fields)
        }
    }

    private static func server(named name: String, _ fields: [String: JSONValue]) throws -> JSONValue {
        func invalid(_ reason: String) -> ACPError {
            ACPError.invalidParams("MCP server \(name) \(reason).")
        }
        /// A list the client may omit.
        func list(_ key: String) throws -> [JSONValue] {
            switch fields[key] {
            case nil, .null:
                return []
            case let .array(array):
                return array
            default:
                throw invalid("requires \(key) to be an array")
            }
        }
        /// A list of names with their values; the last value of a name wins.
        func pairs(_ key: String) throws -> [(name: String, value: String)] {
            try list(key).map { entry in
                guard let name = entry.objectValue?["name"]?.stringValue?.nilIfBlank,
                      let value = entry.objectValue?["value"]?.stringValue else {
                    throw invalid("requires every entry of \(key) to have a name and a value")
                }
                return (name, value)
            }
        }
        func json(_ pairs: [(name: String, value: String)]) -> JSONValue {
            .array(pairs.map { .object(["name": .string($0.name), "value": .string($0.value)]) })
        }

        guard let type = fields["type"]?.stringValue else {
            throw invalid("requires a type")
        }
        switch type {
        case "stdio":
            guard let command = fields["command"]?.stringValue, ACPSessionSetup.isAbsolutePath(command) else {
                throw invalid("requires command, an absolute path")
            }
            let arguments = try list("args")
            guard arguments.allSatisfy({ $0.stringValue != nil }) else {
                throw invalid("requires args to be strings")
            }
            return .object([
                "type": .string(type),
                "name": .string(name),
                "command": .string(command),
                "args": .array(arguments),
                "env": json(try pairs("env"))
            ])
        case "http":
            guard let url = fields["url"]?.stringValue,
                  let components = URLComponents(string: url),
                  ["http", "https"].contains(components.scheme?.lowercased()),
                  components.host?.nilIfBlank != nil else {
                throw invalid("requires url, an HTTP URL")
            }
            return .object([
                "type": .string(type),
                "name": .string(name),
                "url": .string(url),
                "headers": json(try pairs("headers").filter {
                    !transportHeaders.contains($0.name.lowercased())
                })
            ])
        default:
            throw invalid("uses transport \(type), which is not supported")
        }
    }
}
