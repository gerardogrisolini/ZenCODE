//
//  AgentRetiredRoleMigration.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation

/// Retirement of the `organizer` role: the profiles of `agents.json` and the
/// per-project agent selections that name the former system Organizer are
/// rewritten once, at composition start (`zen` main, `zen --setup`, the app)
/// and after a backup import, right after ``AgentProviderKeyMigration``.
///
/// `agents.json` is rewritten at JSON level under the shared manifest lock
/// (`SensitiveManifestCoordination`, `ZenFileService.commitManifests`), so
/// keys this release does not decode are preserved:
/// - the system Organizer (ID and role `organizer`) becomes the recommended
///   Assistant: `id`, `name`, `instructions`, `symbolName`, `readOnly`, `role`
///   and `tools` take the Assistant's recommended values, every other key
///   (skills, model bindings and default, legacy model keys, unknown keys) is
///   kept. When another profile already has the Assistant's ID (`generic`) or
///   name (`Assistant`) as its ID or name, replacing it would make the manifest
///   ambiguous, so the Organizer is removed instead;
/// - a custom profile with the `organizer` role only gets the `generic` role.
///
/// When no profile keeps the `organizer` ID, the project selections
/// (`<support>/projects/*/agents.json`) that name it are rewritten to
/// `generic` first; a failure there fails the migration before `agents.json`
/// is committed, so it is retried at the next start. Saved sessions are never
/// rewritten (see ``AgentProfileStore/retiredProfileReplacement(forSavedAgentID:in:)``).
///
/// Idempotent: a manifest with no `organizer` role is never touched.
/// Legacy path (Migration Rule 7).
public enum AgentRetiredRoleMigration {
    /// What a migration run changed.
    public struct Report: Equatable, Sendable {
        /// Support-directory manifests rewritten (`agents.json`).
        public let migratedFilenames: [String]
        /// Project selections rewritten from `organizer` to `generic`.
        public let migratedProjectSelectionURLs: [URL]
        /// Human-readable warnings, delivered once, after the commit.
        public let warnings: [String]

        static let unchanged = Report(
            migratedFilenames: [],
            migratedProjectSelectionURLs: [],
            warnings: []
        )
    }

    /// What happened to the system Organizer.
    enum SystemProfileOutcome: Equatable {
        case replaced
        case removed
    }

    /// The pure result of migrating `agents.json`.
    struct Result: Equatable {
        let agentsData: Data
        /// `nil` when the manifest had no system Organizer.
        let systemProfileOutcome: SystemProfileOutcome?
        /// Names of the custom profiles whose role became `generic`, in
        /// manifest order.
        let retypedProfileNames: [String]
        /// Whether a profile still has the `organizer` ID (with another
        /// role), so the project selections that name it must stay.
        let keepsRetiredProfileID: Bool
    }

    private static let retiredKey = AgentProfileRole.retiredOrganizerRawValue
    private static let genericKey = AgentProfileRole.generic.rawValue

    /// Composition-start entry point. It never throws: a failure is reported
    /// on standard error and `agents.json` stays as it was (the retired role
    /// still decodes as `generic`), so the migration is retried at the next
    /// start.
    public static func migrateIfNeededReportingFailures(
        fileManager: FileManager = .default
    ) {
        let warningSink: (String) -> Void = {
            AgentOutput.standardError.writeString("ZenCODE: \($0)\n")
        }
        do {
            try migrateIfNeeded(
                supportDirectoryURL: AppStorageDirectory
                    .appSupportDirectoryURL(fileManager: fileManager)
                    .standardizedFileURL,
                fileManager: fileManager,
                warningSink: warningSink
            )
        } catch {
            warningSink(
                "could not migrate the retired Organizer agent in agents.json: \(error.localizedDescription) "
                    + "agents.json was left unchanged; the migration is retried at the next start."
            )
        }
    }

    /// Migrates `agents.json` and the project selections in
    /// `supportDirectoryURL`. Warnings are delivered to `warningSink` only
    /// after a successful commit.
    @discardableResult
    static func migrateIfNeeded(
        supportDirectoryURL: URL,
        fileManager: FileManager = .default,
        warningSink: (String) -> Void = { _ in }
    ) throws -> Report {
        let directory = supportDirectoryURL.standardizedFileURL
        let agentsURL = directory.appendingPathComponent(AgentProfileStore.manifestFilename)
        // No profiles, nothing to migrate: never create the support directory
        // or the lock file just to find that out.
        guard fileManager.fileExists(atPath: agentsURL.path) else {
            return .unchanged
        }
        let report = try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: directory,
            fileManager: fileManager
        ) { () throws -> Report in
            guard fileManager.fileExists(atPath: agentsURL.path) else {
                return .unchanged
            }
            try SensitiveFilePermissions.hardenExistingFile(at: agentsURL, fileManager: fileManager)
            guard let result = migratedAgentsData(try Data(contentsOf: agentsURL)) else {
                return .unchanged
            }
            let selectionURLs = result.keepsRetiredProfileID
                ? []
                : try ProjectAgentSelectionStore.replacingAgentReference(
                    retiredKey,
                    with: genericKey,
                    supportDirectoryURL: directory,
                    fileManager: fileManager
                )
            try ZenFileService.commitManifests(
                [ZenFileService.CoordinatedManifestWrite(url: agentsURL, data: result.agentsData)],
                fileManager: fileManager,
                checkpoint: nil,
                transactionCleanup: nil
            )
            return Report(
                migratedFilenames: [agentsURL.lastPathComponent],
                migratedProjectSelectionURLs: selectionURLs,
                warnings: [warning(for: result, supportDirectoryURL: directory)]
            )
        }
        report.warnings.forEach(warningSink)
        return report
    }

    /// Pure migration of `agents.json`. Returns `nil` when the data is not a
    /// version 1 object with an `agents` array, or when no profile has the
    /// `organizer` role.
    static func migratedAgentsData(_ data: Data) -> Result? {
        guard var manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              manifest["version"] as? Int == AgentProfileManifest.currentVersion,
              var agents = manifest["agents"] as? [Any],
              agents.contains(where: { isRetiredRole($0) }),
              let generic = AgentProfileStore.recommendedProfile(withID: genericKey) else {
            return nil
        }

        // The migrated profile has the recommended ID and name: another
        // profile whose ID or name matches either of them would make a
        // reference to the new profile ambiguous.
        let genericReferenceKeys = Set([generic.id, generic.name].map(AgentProfileStore.profileReferenceKey))
        var systemProfileOutcome: SystemProfileOutcome?
        var retypedProfileNames: [String] = []
        var index = agents.startIndex
        while index < agents.endIndex {
            guard isRetiredRole(agents[index]),
                  var agent = agents[index] as? [String: Any] else {
                index += 1
                continue
            }
            guard referenceKey(agent["id"]) == retiredKey else {
                agent["role"] = genericKey
                retypedProfileNames.append(
                    (agent["name"] as? String) ?? (agent["id"] as? String) ?? ""
                )
                agents[index] = agent
                index += 1
                continue
            }
            let genericExists = agents.indices.contains { otherIndex in
                guard otherIndex != index,
                      let other = agents[otherIndex] as? [String: Any] else {
                    return false
                }
                return [referenceKey(other["id"]), referenceKey(other["name"])]
                    .contains { $0.map(genericReferenceKeys.contains) ?? false }
            }
            if genericExists {
                agents.remove(at: index)
                systemProfileOutcome = .removed
                continue
            }
            agent["id"] = generic.id
            agent["name"] = generic.name
            agent["instructions"] = generic.instructions.map { $0 as Any }
            agent["symbolName"] = generic.symbolName.map { $0 as Any }
            agent["readOnly"] = generic.readOnly
            agent["role"] = generic.role.rawValue
            agent["tools"] = generic.tools
            agents[index] = agent
            systemProfileOutcome = .replaced
            index += 1
        }

        manifest["agents"] = agents
        guard let encoded = try? JSONSerialization.data(
            withJSONObject: manifest,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            return nil
        }
        return Result(
            agentsData: encoded,
            systemProfileOutcome: systemProfileOutcome,
            retypedProfileNames: retypedProfileNames,
            keepsRetiredProfileID: agents.contains { referenceKey(($0 as? [String: Any])?["id"]) == retiredKey }
        )
    }

    /// The single warning of a committed migration.
    static func warning(for result: Result, supportDirectoryURL: URL) -> String {
        var sentences: [String] = []
        switch result.systemProfileOutcome {
        case .replaced:
            sentences.append(
                "The Organizer agent was replaced by the new Assistant agent (id 'generic'): "
                    + "its model bindings and skills were kept, its instructions and tools are now the recommended ones."
            )
        case .removed:
            sentences.append(
                "The Organizer agent was removed: a profile whose ID or name is 'generic' or 'Assistant' already exists and was kept."
            )
        case nil:
            break
        }
        if !result.retypedProfileNames.isEmpty {
            sentences.append(
                "Custom profiles with the retired 'organizer' role now have the 'generic' role: "
                    + result.retypedProfileNames.joined(separator: ", ") + "."
            )
        }
        let globalMemoryPath = supportDirectoryURL
            .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
            .appendingPathComponent(MemoryGraphLocation.globalDirectoryName, isDirectory: true)
            .appendingPathComponent(MemoryGraphLocation.graphFilename, isDirectory: false)
            .standardizedFileURL
            .path
        sentences.append(
            "These agents now use the memory of the folder they are started in instead of the global memory, "
                + "no longer list known projects, and delegate by profile. "
                + "The global memory at \(globalMemoryPath) is no longer read; "
                + "delete it from zen --setup > Data management > Clean memory when you no longer need it. "
                + "Update any --agent Organizer reference (crontab, scripts) to --agent Assistant."
        )
        return sentences.joined(separator: " ")
    }

    private static func isRetiredRole(_ value: Any) -> Bool {
        ((value as? [String: Any])?["role"] as? String) == retiredKey
    }

    private static func referenceKey(_ value: Any?) -> String? {
        (value as? String).map(AgentProfileStore.profileReferenceKey)
    }
}

extension AgentProfileStore {
    /// The profile a saved session of the retired Organizer resumes with:
    /// saved sessions are never rewritten, so one saved with the `organizer`
    /// agent ID resolves to the profile with the `generic` ID once no profile
    /// has the `organizer` ID any more (see ``AgentRetiredRoleMigration``).
    /// `nil` for any other saved ID, while an `organizer` profile still
    /// exists, or when no `generic` profile does. The caller discards the
    /// saved prompt, which was composed for the Organizer. Legacy path
    /// (Migration Rule 7).
    package static func retiredProfileReplacement(
        forSavedAgentID agentID: String?,
        in agents: [AgentProfile]
    ) -> AgentProfile? {
        let retiredKey = AgentProfileRole.retiredOrganizerRawValue
        guard let agentID,
              profileReferenceKey(agentID) == retiredKey,
              !agents.contains(where: { profileReferenceKey($0.id) == retiredKey }) else {
            return nil
        }
        let genericKey = AgentProfileRole.generic.rawValue
        return agents.first { profileReferenceKey($0.id) == genericKey }
    }
}
