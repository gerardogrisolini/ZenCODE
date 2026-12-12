//
//  MemoryTool+Project.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The removed `project` argument of the memory tools: every tool refuses it.
//

import Foundation
import ToolCore

extension MemoryTool {
    /// The name of the argument that once pointed a memory tool at another
    /// project's memory. No tool accepts it any longer.
    static let projectArgumentName = "project"

    /// Why a `project` argument is not accepted. The description is written
    /// for the model that passed it.
    enum ProjectArgumentError: LocalizedError, Equatable {
        /// A memory tool was given `project`: reading another project's memory
        /// was removed, for every role and every tool.
        case removed(tool: String)

        var errorDescription: String? {
            switch self {
            case let .removed(tool):
                return "\(tool) does not accept project: reading another project's memory was removed. "
                    + "Omit project to use the memory of your working directory."
            }
        }
    }

    /// Refuses `project` on every memory tool, for every role, before anything
    /// is read or written. An absent or `null` `project` is how a client spells
    /// an optional it leaves out, so it is accepted.
    static func rejectProject(
        in arguments: [String: JSONValue],
        tool: String
    ) throws {
        switch arguments[projectArgumentName] {
        case nil, .null?:
            return
        case .some:
            throw ProjectArgumentError.removed(tool: tool)
        }
    }
}
