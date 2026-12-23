//
//  SessionTaskGraphCheckpoint.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

public struct SessionTaskGraphCheckpoint: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let sessionID: String
    public var currentGraphID: String?
    public var graphs: [TaskGraphSnapshot]
    public var savedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        sessionID: String,
        currentGraphID: String?,
        graphs: [TaskGraphSnapshot],
        savedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.currentGraphID = currentGraphID
        self.graphs = graphs
        self.savedAt = savedAt
    }
}

public struct TaskGraphEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case restored
        case created
        case updated
        case activated
        case archived
        case cleared
    }

    public let sessionID: String
    public let graphID: String?
    public let revision: Int?
    public let kind: Kind
    public let emittedAt: Date
}
