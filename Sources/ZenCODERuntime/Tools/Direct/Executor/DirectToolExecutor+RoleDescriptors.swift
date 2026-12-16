//
//  DirectToolExecutor+RoleDescriptors.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The descriptors a session sees depend on its profile: the catalog describes
//  a tool for every session, and a session whose behavior differs gets its own
//  descriptor of that tool here, in one place.
//

import Foundation
import ToolCore

extension DirectToolExecutor {
    /// `descriptor` as a session sees it; `isAssistantRootSession` is `true`
    /// for a root session whose profile is the Assistant
    /// (``ToolExecutionContext/isAssistant``), never for a delegated sub-agent.
    ///
    /// Every other session gets `descriptor` unchanged. A tool that behaves
    /// differently for a session gets one more case here; its descriptor
    /// keeps the catalog's name and presentation.
    ///
    /// - The Assistant's root session sees `agent.create` as the creation of
    ///   its delegated coordinator, by role
    ///   (`DirectSubAgentRuntime.delegatedCoordinatorCreateDescriptor`): it
    ///   names no profile, model, or task. Every other session, custom
    ///   `generic` profiles and the delegated coordinator included, sees the
    ///   catalog's delegation by name, without `coordinator` or `profileRole`.
    static func descriptor(
        _ descriptor: DirectToolDescriptor,
        isAssistantRootSession: Bool
    ) -> DirectToolDescriptor {
        if isAssistantRootSession, descriptor.name == "agent.create" {
            return DirectSubAgentRuntime.delegatedCoordinatorCreateDescriptor
        }
        return descriptor
    }
}
