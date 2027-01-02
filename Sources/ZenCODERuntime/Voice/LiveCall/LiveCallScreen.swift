//
//  LiveCallScreen.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//

import Foundation

/// The latest image of the screen a session shares, as a live call shows it
/// (see ``ChatSessionManagementRuntime/sharedScreen(sessionID:)``).
public struct LiveCallScreen: Sendable, Equatable {
    /// The number of the image, which grows while the screen is shared.
    public let sequence: UInt64
    public let jpeg: Data

    public init(sequence: UInt64, jpeg: Data) {
        self.sequence = sequence
        self.jpeg = jpeg
    }
}
