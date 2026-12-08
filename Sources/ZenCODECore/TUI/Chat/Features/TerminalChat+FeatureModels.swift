//
//  TerminalChat+FeatureModels.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

struct TerminalFeatureListPayload: Decodable {
    let features: [SwiftFeatureStatus]
}

public enum TerminalFeatureCommandError: LocalizedError {
    case unknownFeature(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownFeature(value):
            return "Unknown feature '\(value)'. Use /feature list to see available feature ids."
        }
    }
}
