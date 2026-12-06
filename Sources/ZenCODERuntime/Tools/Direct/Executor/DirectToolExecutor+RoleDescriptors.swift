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
    /// `descriptor` as a session whose profile has `role` sees it.
    ///
    /// A session with no role, and any role the catalog already describes,
    /// gets `descriptor` unchanged. A rewrite changes the text addressed to the
    /// model, and at most adds an optional property to the arguments: names,
    /// the properties the catalog has, their types, and `required` stay those
    /// of the catalog, so the tool runs the same way and its schema stays
    /// comparable across roles. A tool that behaves differently for a role
    /// gets one more case here.
    ///
    /// - A role that works across projects
    ///   (``AgentProfileRole/worksAcrossProjects``) names the folder of an
    ///   `agent.create` item by a known project, and reads the memory of a
    ///   known project with the optional `project` property of `memory.read`,
    ///   `memory.search`, and `memory.get` (the only addition to a schema, and
    ///   never a required one).
    static func descriptor(
        _ descriptor: DirectToolDescriptor,
        forRole role: AgentProfileRole?
    ) -> DirectToolDescriptor {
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
