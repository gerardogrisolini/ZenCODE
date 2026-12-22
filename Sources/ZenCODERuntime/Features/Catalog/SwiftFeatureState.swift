//
//  SwiftFeatureState.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import Foundation
import ToolCore

public struct SwiftFeatureState: Codable, Sendable {
    public static let currentVersion = 1
    /// Catalog features that stay disabled until the user opts in explicitly.
    ///
    /// Empty since optional features are installed from source on demand:
    /// anything the user has not installed is already absent from the feature
    /// root, so there is nothing left to opt out of by default. Both persisted
    /// lists keep their meaning, so existing `feature-state.json` files (which
    /// may still pin `jira-tools` in either list) migrate unchanged.
    public static let defaultDisabledBundledFeatureIDs: Set<String> = []

    public var version: Int
    public var disabledBundledFeatureIDs: [String]
    public var enabledBundledFeatureIDs: [String]

    private enum CodingKeys: String, CodingKey {
        case version
        case disabledBundledFeatureIDs
        case enabledBundledFeatureIDs
    }

    public init(
        version: Int = Self.currentVersion,
        disabledBundledFeatureIDs: [String] = [],
        enabledBundledFeatureIDs: [String] = []
    ) {
        self.version = version
        self.disabledBundledFeatureIDs = Array(
            Set(disabledBundledFeatureIDs.compactMap { $0.nilIfBlank })
        ).sorted()
        self.enabledBundledFeatureIDs = Array(
            Set(enabledBundledFeatureIDs.compactMap { $0.nilIfBlank })
        ).sorted()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion,
            disabledBundledFeatureIDs: try container.decodeIfPresent(
                [String].self,
                forKey: .disabledBundledFeatureIDs
            ) ?? [],
            enabledBundledFeatureIDs: try container.decodeIfPresent(
                [String].self,
                forKey: .enabledBundledFeatureIDs
            ) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(disabledBundledFeatureIDs, forKey: .disabledBundledFeatureIDs)
        try container.encode(enabledBundledFeatureIDs, forKey: .enabledBundledFeatureIDs)
    }

    public func bundledFeatureIsEnabled(id: String) -> Bool {
        guard !disabledBundledFeatureIDs.contains(id) else {
            return false
        }
        if Self.defaultDisabledBundledFeatureIDs.contains(id) {
            return enabledBundledFeatureIDs.contains(id)
        }
        return true
    }
}
