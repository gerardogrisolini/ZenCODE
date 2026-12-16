//
//  TerminalStyle+StatusRole.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

extension TerminalStyle.Status {
    /// The color the terminal gives a status role.
    package static func color(for role: StatusRole) -> String {
        switch role {
        case .queued: queued
        case .active: active
        case .success: success
        case .failure: failure
        case .inactive: inactive
        }
    }
}
