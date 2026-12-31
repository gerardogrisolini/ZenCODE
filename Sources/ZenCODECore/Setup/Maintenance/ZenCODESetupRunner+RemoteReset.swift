//
//  ZenCODESetupRunner+RemoteReset.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ZenCODERuntime

struct RemoteConfigurationResetResult: Equatable {
    let removedURLs: [URL]
    let missingURLs: [URL]
}

/// A reset that failed after it had deleted secrets nobody could read: unlike
/// the files, those cannot be put back.
struct UnreadableSecretsAlreadyDeletedError: LocalizedError {
    let cause: any Error

    var errorDescription: String? {
        "\(cause.localizedDescription) The reset is not complete, and the API keys and sign-ins that could not "
            + "be read any more are already deleted and cannot be put back. Run `zen --setup` again."
    }
}

extension ZenCODESetupRunner {
    /// Removes the persisted configuration used by remote providers and the
    /// ZenCODE state that depends on it, with the API keys and sign-ins in the
    /// secret store of the system. This intentionally has no dependency on an
    /// inference runtime.
    ///
    /// The store goes last, inside the transaction: when it refuses, the files
    /// come back and nothing was reset. Secrets the store has lost, or cannot
    /// decrypt, are deleted too: a later failure brings back the files only, and
    /// says so.
    @discardableResult
    static func resetRemoteConfiguration() throws -> RemoteConfigurationResetResult {
        let fileURLs = uniqueRemoteConfigurationURLs(remoteConfigurationURLs())
        let supportDirectoryURL = fileURLs.first?.deletingLastPathComponent()
        let result = try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: supportDirectoryURL
        ) {
            var originalData: [String: Data] = [:]
            var missingURLs: [URL] = []
            for url in fileURLs {
                if FileManager.default.fileExists(atPath: url.path) {
                    originalData[url.path] = try Data(contentsOf: url)
                } else {
                    missingURLs.append(url)
                }
            }
            // The copy of an invalid settings.json may have secrets in plain
            // text, which must not enter the journal: it goes after the commit.
            let copyURL = AgentSettingsManifestStore.invalidManifestCopyURL().standardizedFileURL
            let changes = fileURLs.filter { $0 != copyURL }.compactMap { url in
                originalData[url.path].map {
                    SensitiveManifestCoordination.Change(
                        url: url,
                        originalData: $0,
                        intendedData: nil
                    )
                }
            }
            let rollbackChanges = changes.map { change in
                SensitiveManifestCoordination.Change(
                    url: change.url,
                    originalData: nil,
                    intendedData: change.originalData
                )
            }
            if let supportDirectoryURL {
                try SensitiveManifestCoordination.beginTransaction(
                    rollbackChanges,
                    supportDirectoryURL: supportDirectoryURL,
                    fileManager: FileManager.default
                )
            }

            var removedURLs: [URL] = []
            var restoreSecrets: (() throws -> Void)? = {}
            do {
                for url in changes.map(\.url) {
                    try FileManager.default.removeItem(at: url)
                    removedURLs.append(url)
                }
                if let supportDirectoryURL {
                    #if canImport(Darwin) || canImport(Glibc)
                    try SensitiveFilePermissions.synchronizeDirectory(
                        at: supportDirectoryURL
                    )
                    #endif
                    restoreSecrets = try AgentSettingsManifestStore.removeSecrets()
                    try SensitiveManifestCoordination.clearTransaction(
                        supportDirectoryURL: supportDirectoryURL,
                        fileManager: FileManager.default
                    )
                }
            } catch {
                let removalError: any Error = restoreSecrets == nil
                    ? UnreadableSecretsAlreadyDeletedError(cause: error)
                    : error
                var rollbackFailures: [String] = []
                if let supportDirectoryURL {
                    do {
                        try SensitiveManifestCoordination.ensureTransaction(
                            rollbackChanges,
                            supportDirectoryURL: supportDirectoryURL,
                            fileManager: FileManager.default
                        )
                    } catch {
                        rollbackFailures.append(
                            "could not persist rollback intent: \(error.localizedDescription)"
                        )
                    }
                }
                do {
                    try restoreSecrets?()
                } catch {
                    rollbackFailures.append(error.localizedDescription)
                }
                for url in changes.map(\.url).reversed() {
                    do {
                        let data = originalData[url.path]
                        let currentData = FileManager.default.fileExists(atPath: url.path)
                            ? try Data(contentsOf: url)
                            : nil
                        if currentData == data { continue }
                        guard currentData == nil, let data else {
                            throw ZenCODESupportFileServiceError.manifestRollbackConflict(url)
                        }
                        try SensitiveFilePermissions.writeDurably(
                            data,
                            to: url,
                            fileManager: FileManager.default
                        )
                    } catch {
                        rollbackFailures.append(error.localizedDescription)
                    }
                }
                guard rollbackFailures.isEmpty else {
                    throw ZenCODESupportFileServiceError.manifestCommitRollbackFailed(
                        commit: removalError.localizedDescription,
                        rollback: rollbackFailures.joined(separator: "; ")
                    )
                }
                if let supportDirectoryURL {
                    try SensitiveManifestCoordination.clearTransaction(
                        supportDirectoryURL: supportDirectoryURL,
                        fileManager: FileManager.default
                    )
                }
                throw removalError
            }
            if originalData[copyURL.path] != nil {
                try FileManager.default.removeItem(at: copyURL)
                removedURLs.append(copyURL)
            }
            return RemoteConfigurationResetResult(
                removedURLs: removedURLs,
                missingURLs: missingURLs
            )
        }
        printRemoteConfigurationResetResult(result)
        return result
    }

    static func remoteConfigurationURLs() -> [URL] {
        [
            AgentsContextService(fileManager: .default).globalAgentsFileURL(),
            SavedSessionsStore(fileManager: .default).sessionsFileURL(),
            AgentProfileStore.agentsManifestURL(fileManager: .default),
            AgentProfileStore.invalidManifestCopyURL(fileManager: .default),
            AgentSettingsManifestStore.settingsURL(fileManager: .default),
            AgentSettingsManifestStore.invalidManifestCopyURL(fileManager: .default),
            AgentPermissionsManifestStore.permissionsURL(fileManager: .default)
        ]
    }

    private static func uniqueRemoteConfigurationURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        return urls.map(\.standardizedFileURL).filter { url in
            seen.insert(url.path).inserted
        }
    }

    private static func printRemoteConfigurationResetResult(
        _ result: RemoteConfigurationResetResult
    ) {
        AgentOutput.standardError.writeString("Configuration reset completed.\n")
        printRemoteConfigurationURLs(title: "Removed", urls: result.removedURLs)
        if result.removedURLs.isEmpty {
            printRemoteConfigurationURLs(title: "Missing", urls: result.missingURLs)
        }
    }

    private static func printRemoteConfigurationURLs(title: String, urls: [URL]) {
        guard !urls.isEmpty else {
            return
        }
        AgentOutput.standardError.writeString("\(title):\n")
        for url in urls {
            AgentOutput.standardError.writeString("- \(url.path)\n")
        }
    }
}
