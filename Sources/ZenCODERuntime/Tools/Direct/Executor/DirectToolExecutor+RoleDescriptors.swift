//
//  DirectToolExecutor+RoleDescriptors.swift
//  ZenCODE
//
//  The descriptors a session sees depend on the role of its profile: the
//  catalog describes a tool for every role, and a role whose behavior differs
//  has the text the model reads rewritten here, in one place, and at most an
//  optional property added to its arguments.
//

import Foundation
import ToolCore

extension DirectToolExecutor {
    /// `descriptor` as a session whose profile has `role` sees it, and, with
    /// `isDelegatedCoordinator`, as the delegated coordinator of its root session
    /// (``ToolExecutionContext/isDelegatedCoordinator``) sees it.
    ///
    /// A session with no role, and any role the catalog already describes,
    /// gets `descriptor` unchanged. A rewrite changes the text addressed to the
    /// model, and at most adds an optional property to the arguments: names,
    /// the properties the catalog has, their types, and `required` stay those
    /// of the catalog, so the tool runs the same way and its schema stays
    /// comparable across roles. A tool that behaves differently for a role
    /// gets one more case here.
    ///
    /// - The delegated coordinator, whatever its role, is told in the
    ///   description of `agent.create` and of its `profile`, `model`, and
    ///   `coordinator` properties that they are not available to it: it
    ///   delegates by `profileRole` and `complexity`, the runtime selects the
    ///   binding, and its sub-agents work in its own directory. It never gets
    ///   the known projects of the next case, even with a role that works
    ///   across projects.
    /// - A role that works across projects
    ///   (``AgentProfileRole/worksAcrossProjects``) names the folder of an
    ///   `agent.create` item by a known project, and reads the memory of a
    ///   known project with the optional `project` property of `memory.read`,
    ///   `memory.search`, and `memory.get` (the only addition to a schema, and
    ///   never a required one).
    static func descriptor(
        _ descriptor: DirectToolDescriptor,
        forRole role: AgentProfileRole?,
        isDelegatedCoordinator: Bool
    ) -> DirectToolDescriptor {
        if isDelegatedCoordinator, descriptor.name == "agent.create" {
            return delegatedCoordinatorCreateDescriptor(descriptor)
        }
        guard let role else {
            return descriptor
        }
        switch descriptor.name {
        case "agent.create" where role.worksAcrossProjects:
            return descriptor.replacing(inputSchema: DirectSubAgentRuntime.knownProjectsCreateSchema)
        case "memory.read", "memory.search", "memory.get":
            guard role.worksAcrossProjects,
                  let schema = MemoryTool.addingProjectProperty(to: descriptor.inputSchema) else {
                return descriptor
            }
            return descriptor.replacing(
                description: "\(descriptor.description) \(MemoryTool.projectDescriptionSentence)",
                inputSchema: schema
            )
        default:
            return descriptor
        }
    }

    // MARK: - The delegated coordinator's agent.create

    /// The sentence the delegated coordinator reads after the description of
    /// `agent.create`. It is plain text, with no quote or backslash, like the
    /// descriptions below, which are embedded in the JSON schema as they are.
    static let delegatedCoordinatorCreateDescriptionSentence = "As the delegated coordinator, delegate with profileRole and complexity only: profile, model, and coordinator are not available to you, and the runtime selects the profile and binding."

    /// Description of the `profile` property for the delegated coordinator.
    static let delegatedCoordinatorProfileDescription = "Not available to the delegated coordinator: delegate with profileRole and complexity, and the runtime selects the profile and binding. Omit."

    /// Description of the `model` property for the delegated coordinator.
    static let delegatedCoordinatorModelDescription = "Not available to the delegated coordinator: delegate with profileRole and complexity, and the runtime selects the binding. Omit."

    /// Description of the `coordinator` property for the delegated coordinator.
    static let delegatedCoordinatorCoordinatorDescription = "Not available to the delegated coordinator: only the root coordinator may make a sub-agent the delegated coordinator. Omit."

    /// The `agent.create` descriptor the delegated coordinator sees: the one of
    /// the catalog with the same properties, types, and `required`, in which the
    /// description of the tool and of `profile`, `model`, and `coordinator` say
    /// they are not available to it, and which names no known project, because
    /// the runtime confines its sub-agents to its own directory.
    ///
    /// Each description is replaced in place, so everything else of the schema
    /// stays as it is, key order included. A property the schema lacks is left
    /// untouched.
    private static func delegatedCoordinatorCreateDescriptor(
        _ descriptor: DirectToolDescriptor
    ) -> DirectToolDescriptor {
        let rewrites: [(property: String, description: String)] = [
            ("profile", delegatedCoordinatorProfileDescription),
            ("model", delegatedCoordinatorModelDescription),
            ("coordinator", delegatedCoordinatorCoordinatorDescription),
        ]
        let schema = rewrites.reduce(descriptor.inputSchema) { schema, rewrite in
            replacingDescription(
                ofProperty: rewrite.property,
                in: schema,
                with: rewrite.description
            )
        }
        return descriptor.replacing(
            description: "\(descriptor.description) \(delegatedCoordinatorCreateDescriptionSentence)",
            inputSchema: schema
        )
    }

    /// `schema` with the description of the property `property` replaced by
    /// `text`, which must hold no quote or backslash. The property is the
    /// one whose key is followed by its `type` and then its `description`, as
    /// the catalog writes it; `schema` itself is returned when it has none.
    private static func replacingDescription(
        ofProperty property: String,
        in schema: String,
        with text: String
    ) -> String {
        guard let key = schema.range(of: "\"\(property)\":{\"type\":\""),
              let opening = schema.range(
                  of: "\"description\":\"",
                  range: key.upperBound..<schema.endIndex
              ),
              let closing = schema.range(
                  of: "\"",
                  range: opening.upperBound..<schema.endIndex
              ) else {
            return schema
        }
        var replaced = schema
        replaced.replaceSubrange(opening.upperBound..<closing.lowerBound, with: text)
        return replaced
    }
}

extension DirectToolDescriptor {
    /// A copy with the given description and input schema; the name, title,
    /// output schema, and presentation are kept.
    func replacing(
        description: String? = nil,
        inputSchema: String? = nil
    ) -> DirectToolDescriptor {
        DirectToolDescriptor(
            name: name,
            description: description ?? self.description,
            inputSchema: inputSchema ?? self.inputSchema,
            title: title,
            outputSchema: outputSchema,
            presentation: presentation
        )
    }
}
