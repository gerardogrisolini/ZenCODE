//
//  ZenWindowSidebar.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  What the sidebar on the right of a window shows.
//

import Foundation

/// The content of a window's sidebar on the right, its inspector: one at a
/// time (``ZenWindowSession/sidebarContent``).
public enum ZenWindowSidebar: Sendable, Equatable {
    /// The file artifacts of the session (`/artifacts`).
    case artifacts
    /// The project memory of the session's agent (`/memory`).
    case memory
    /// The task graph of the session (`/tasks`).
    case tasks
}
