//
//  AgentCoreSessionRunner+SharedScreen.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation

extension AgentCoreSessionRunner {
    /// The latest image of the share that the session `sessionID` opened, once
    /// its feature confirmed it. It waits for nothing the runner is doing.
    public nonisolated func sharedScreen(sessionID: String) async -> LiveCallScreen? {
        swiftFeatureRuntime.screenShare.streamingFrame(sessionID: sessionID).map {
            LiveCallScreen(sequence: $0.sequence, jpeg: $0.jpeg)
        }
    }
}
