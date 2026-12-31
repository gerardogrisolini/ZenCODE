//
//  SetupManifestBaseline.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 14/06/26.
//

import Foundation
import ToolCore

/// Read-only compare-and-swap baseline for the two manifests setup may replace.
/// Unlike the removed rollback snapshot, it is never written back: a mismatch at
/// finalization aborts before mutation instead of overwriting a concurrent edit.
package struct SetupManifestBaseline: Sendable {
    package let settingsData: Data?
    package let agentsData: Data?
    /// The settings with their secrets, which are what is compared: a token that
    /// another process renews changes the secret store and not the file, and
    /// moving the secrets there changes the file and not the settings. `nil` when
    /// they could not be loaded.
    let settings: [String: JSONValue]?

    package static func capture() throws -> SetupManifestBaseline {
        try SensitiveManifestCoordination.withExclusiveLock(
            fileManager: FileManager.default
        ) {
            func dataIfPresent(at url: URL) throws -> Data? {
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return try Data(contentsOf: url)
            }
            let settingsURL = AgentSettingsManifestStore.settingsURL(fileManager: FileManager.default)
            return try SetupManifestBaseline(
                settingsData: dataIfPresent(at: settingsURL),
                agentsData: dataIfPresent(
                    at: AgentProfileStore.agentsManifestURL(fileManager: FileManager.default)
                ),
                settings: try? AgentSettingsSecretsStore(settingsURL: settingsURL).contents().settings
            )
        }
    }
}
