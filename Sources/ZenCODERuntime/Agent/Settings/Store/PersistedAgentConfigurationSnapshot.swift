//
//  PersistedAgentConfigurationSnapshot.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// A coordinated read of the two manifests that jointly define runtime model
/// and tool grants. Holding the shared manifest lock across both decodes prevents
/// startup from combining settings from one setup transaction with profiles
/// from another.
struct PersistedAgentConfigurationSnapshot {
    let settings: AgentSettingsManifest
    let profiles: [AgentProfile]

    static func loadRequired() throws -> Self {
        let settingsURL = AgentSettingsManifestStore.settingsURL(fileManager: FileManager.default)
        let profilesURL = AgentProfileStore.agentsManifestURL(fileManager: FileManager.default)
        let supportDirectoryURL = settingsURL.deletingLastPathComponent()
        guard profilesURL.deletingLastPathComponent() == supportDirectoryURL else {
            throw AgentSettingsManifestStoreError.unreadableFile(
                settingsURL,
                CocoaError(.fileReadInvalidFileName)
            )
        }
        return try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: supportDirectoryURL,
            fileManager: FileManager.default
        ) {
            Self(
                settings: try AgentSettingsManifestStore.loadRequiredUnlocked(from: settingsURL),
                profiles: try AgentProfileStore.loadRequiredUnlocked(
                    from: profilesURL,
                    fileManager: FileManager.default
                )
            )
        }
    }
}
