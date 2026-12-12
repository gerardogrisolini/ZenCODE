//
//  AgentCoreBackendError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Errors reported by the agent core backend when the selected remote
//  provider or its API key is no longer configured.
//

import Foundation
import ToolCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum AgentCoreBackendError: LocalizedError {
    case missingRemoteProvider
    case missingRemoteAPIKey(String)
    case realtimeDelegationUnsupported

    var errorDescription: String? {
        switch self {
        case .missingRemoteProvider:
            return "The selected remote provider is no longer configured in ZenCODE."
        case let .missingRemoteAPIKey(providerName):
            return "No API key is stored for \(providerName). Run zen --setup to configure that provider."
        case .realtimeDelegationUnsupported:
            return "Live models run only the main conversation. Bind a text model to the delegated profile with zen --setup."
        }
    }
}
