//
//  ZenCODESetupRunner+MemoryDirectory.swift
//  ZenCODE
//
//  The "Memory directory" section of `zen --setup`: the folder shared by every
//  installation that must see the same memory graph, and the identifier of this
//  installation inside it. Both are staged in the settings manifest (`memory`)
//  and saved when setup finishes.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// The choices of the "Memory directory" menu.
    enum MemoryDirectorySetupChoice: Hashable {
        /// Choose (or change) the shared directory, creating it when missing.
        case setDirectory
        /// Replace the device id stored next to the shared directory.
        case changeDeviceId
        /// Stop using a shared directory.
        case disable
    }

    /// Replaces ``promptString(_:defaultValue:allowEmpty:help:)`` in tests:
    /// `(label, defaultValue, allowEmpty, help)`.
    typealias MemoryDirectoryStringPrompter =
        (String, String?, Bool, String?) throws -> String

    /// Replaces the single-select menu of the section in tests.
    typealias MemoryDirectoryChoiceSelector = (
        String,
        [TerminalCheckboxMenuItem<MemoryDirectorySetupChoice>],
        MemoryDirectorySetupChoice
    ) -> MemoryDirectorySetupChoice?

    /// Configures the shared memory directory.
    ///
    /// "Set shared directory" asks for the path, expands a leading `~`, refuses
    /// a folder that overlaps the local memory graphs, creates the folder
    /// owner-only when missing and checks that it is writable with a probe file;
    /// when it is not, the reason is printed and the path is asked again instead
    /// of aborting. No default is proposed, so the local graphs in the support
    /// directory are never synchronized by accident. A missing device id is
    /// generated, shown and sanitized. Esc on the menu, like on the path and
    /// device-id prompts, cancels the section (`ZenCODESetupError.cancelled`)
    /// and stages nothing.
    ///
    /// Nothing is written to disk here: the returned manifest carries the new
    /// `memory` value and setup saves it only when it completes.
    static func configureMemoryDirectory(
        in manifest: AgentSettingsManifest?,
        selectChoice: MemoryDirectoryChoiceSelector = {
            TerminalCheckboxMenu.selectOne(title: $0, items: $1, selected: $2)
        }
    ) throws -> AgentSettingsManifest {
        let existingSettings = manifest?.memory
        guard let choice = selectChoice(
            "Memory directory",
            memoryDirectorySetupMenuItems(existingSettings: existingSettings),
            .setDirectory
        ) else {
            throw ZenCODESetupError.cancelled
        }

        switch choice {
        case .setDirectory:
            let directory = try promptValidatedMemoryDirectory(
                defaultValue: existingSettings?.directory
            )
            let deviceId: String
            if let savedDeviceId = existingSettings?.deviceId {
                // A device id already assigned survives a directory change: it
                // names the only log this installation writes, in the new
                // folder too.
                deviceId = savedDeviceId
            } else {
                deviceId = try promptMemoryDeviceId(defaultValue: nil)
            }
            return manifestByUpdatingMemoryDirectory(
                manifest,
                directory: directory,
                deviceId: deviceId
            )
        case .changeDeviceId:
            let deviceId = try promptMemoryDeviceId(
                defaultValue: existingSettings?.deviceId
            )
            return manifestByUpdatingMemoryDirectory(
                manifest,
                directory: existingSettings?.directory,
                deviceId: deviceId
            )
        case .disable:
            return manifestByUpdatingMemoryDirectory(
                manifest,
                directory: nil,
                deviceId: nil
            )
        }
    }

    /// Pure menu construction used by the interactive prompt and by tests.
    /// "Set shared directory" is always offered; the device id and the way back
    /// to a local-only memory appear only once a directory is configured.
    static func memoryDirectorySetupMenuItems(
        existingSettings: AgentMemoryDirectorySettingsManifest?
    ) -> [TerminalCheckboxMenuItem<MemoryDirectorySetupChoice>] {
        var items: [TerminalCheckboxMenuItem<MemoryDirectorySetupChoice>] = [
            TerminalCheckboxMenuItem(
                value: .setDirectory,
                title: "Set shared directory",
                detail: existingSettings?.directory
                    ?? "share the memory graph through a synchronized folder"
            )
        ]
        if let existingSettings {
            items.append(
                TerminalCheckboxMenuItem(
                    value: .changeDeviceId,
                    title: "Change device id",
                    detail: existingSettings.deviceId ?? "no device id assigned"
                )
            )
            items.append(
                TerminalCheckboxMenuItem(
                    value: .disable,
                    title: "Disable shared directory",
                    detail: "stop using \(existingSettings.directory); the files already there are kept"
                )
            )
        }
        return items
    }

    /// Asks for the shared directory until it is usable, returning its
    /// normalized path with `~` expanded and without a trailing slash.
    ///
    /// No default is proposed, because the local memory graphs already live in
    /// the support directory: `defaultValue` is the directory configured before,
    /// and the answer is required when there is none.
    ///
    /// A folder that cannot be created or written, or that overlaps the local
    /// memory graphs, prints the reason and the prompt opens again; Esc cancels
    /// the section. `prompt` and `write` replace the line editor and the output
    /// in tests; `supportMemoryDirectory` replaces the local memory graphs,
    /// which are `<support>/memory`, in tests.
    static func promptValidatedMemoryDirectory(
        defaultValue: String?,
        supportMemoryDirectory: URL? = nil,
        prompt: MemoryDirectoryStringPrompter = {
            try promptString($0, defaultValue: $1, allowEmpty: $2, help: $3)
        },
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) }
    ) throws -> String {
        while true {
            let directory = try prompt(
                "Memory directory",
                defaultValue,
                false,
                "Enter the folder shared by every installation that must see the same memory, for example one synchronized by Syncthing, iCloud Drive or a network share. It must be outside ZenCODE's support directory (~/.zencode by default), whose local memory graphs are never synchronized. A leading ~ is expanded, the folder is created when missing with owner-only permissions, and only plain JSONL files are written there."
            )
            do {
                return try validatedMemoryDirectoryURL(
                    directory,
                    supportMemoryDirectory: supportMemoryDirectory
                ).path
            } catch {
                write(
                    "\(error.localizedDescription)\nFix that path, or enter another memory directory.\n\n"
                )
            }
        }
    }

    /// Expands `~`, refuses a folder that overlaps the local memory graphs,
    /// creates the folder when missing and proves it is writable by writing and
    /// removing a `.zencode-write-test-<uuid>` probe file. Returns the directory
    /// URL to save.
    ///
    /// `supportMemoryDirectory` is the folder holding the local graphs, which is
    /// `<support>/memory` when it is not injected. A path equal to it, inside it
    /// or above it is refused before anything is created, because synchronizing
    /// it would merge the `memory.graph.json` file of every machine; paths are
    /// compared component by component, with the symlinks of the nearest
    /// existing ancestor resolved for a folder that does not exist yet.
    ///
    /// Only a folder created here is made owner-only (`0700`): an existing one,
    /// such as a user's own synchronized folder, keeps its permissions. Throws
    /// ``ZenCODESetupError/invalidMemoryDirectory(path:reason:)`` with a message
    /// that says why the folder cannot hold the memory files.
    static func validatedMemoryDirectoryURL(
        _ rawDirectory: String,
        fileManager: FileManager = .default,
        supportMemoryDirectory: URL? = nil
    ) throws -> URL {
        guard let normalized = MemoryDirectoryConfig.normalizedDirectory(rawDirectory) else {
            throw ZenCODESetupError.invalidMemoryDirectory(
                path: rawDirectory,
                reason: "the path is empty."
            )
        }
        let directoryURL = URL(fileURLWithPath: normalized, isDirectory: true)
        let localMemoryGraphs = supportMemoryDirectory
            ?? localMemoryGraphsDirectory(fileManager: fileManager)
        if overlapsLocalMemoryGraphs(
            directoryURL,
            localMemoryGraphs: localMemoryGraphs,
            fileManager: fileManager
        ) {
            throw ZenCODESetupError.invalidMemoryDirectory(
                path: directoryURL.path,
                reason: "it overlaps the local memory graphs in \(localMemoryGraphs.standardizedFileURL.path), which must never be synchronized; choose a folder outside it."
            )
        }

        let existedBefore = fileManager.fileExists(atPath: directoryURL.path)
        do {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        } catch {
            throw ZenCODESetupError.invalidMemoryDirectory(
                path: directoryURL.path,
                reason: "the folder cannot be created (\(error.localizedDescription))."
            )
        }
        if !existedBefore {
            // The attributes above are applied to the folder just created, but a
            // process umask can mask them: ask for owner-only again. An existing
            // folder is never touched, so the permissions the user chose for it,
            // for example on a Syncthing folder, survive.
            try? fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: 0o700)],
                ofItemAtPath: directoryURL.path
            )
        }

        let probeURL = directoryURL.appendingPathComponent(
            ".zencode-write-test-\(UUID().uuidString)"
        )
        do {
            try Data().write(to: probeURL)
        } catch {
            throw ZenCODESetupError.invalidMemoryDirectory(
                path: directoryURL.path,
                reason: "the folder is not writable (\(error.localizedDescription))."
            )
        }
        do {
            try fileManager.removeItem(at: probeURL)
        } catch {
            // Never leave the probe behind: the reminder is best effort, the
            // error message carries the reason.
            try? fileManager.removeItem(at: probeURL)
            throw ZenCODESetupError.invalidMemoryDirectory(
                path: directoryURL.path,
                reason: "the test file cannot be removed (\(error.localizedDescription))."
            )
        }
        return directoryURL
    }

    /// The local memory graphs, `<support>/memory`: the per-workspace and global
    /// `memory.graph.json` files of this installation, which must never be
    /// synchronized.
    private static func localMemoryGraphsDirectory(fileManager: FileManager) -> URL {
        AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(MemoryGraphLocation.directoryName, isDirectory: true)
    }

    /// Whether `directoryURL` is the local memory graphs, lives inside them, or
    /// contains them.
    ///
    /// The comparison is component by component, so `/a/memory2` is not inside
    /// `/a/memory`. Both the standardized path and its symlink-resolved form are
    /// compared, because the chosen folder usually does not exist yet and only
    /// its nearest existing ancestor can be resolved.
    private static func overlapsLocalMemoryGraphs(
        _ directoryURL: URL,
        localMemoryGraphs: URL,
        fileManager: FileManager
    ) -> Bool {
        let candidates = [
            standardizedFileURL(directoryURL, fileManager: fileManager),
            resolvedFileURL(directoryURL, fileManager: fileManager)
        ]
        let localGraphs = [
            standardizedFileURL(localMemoryGraphs, fileManager: fileManager),
            resolvedFileURL(localMemoryGraphs, fileManager: fileManager)
        ]
        return candidates.contains { candidate in
            localGraphs.contains { localGraph in
                isSameOrContains(candidate, localGraph) || isSameOrContains(localGraph, candidate)
            }
        }
    }

    /// Standardizes `.` and `..` away, resolving a relative path against the
    /// current directory exactly like the folder creation that follows.
    private static func standardizedFileURL(_ url: URL, fileManager: FileManager) -> URL {
        guard !url.path.hasPrefix("/") else {
            return url.standardizedFileURL
        }
        return URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(url.path)
            .standardizedFileURL
    }

    /// Resolves every symlink of `url`: when the folder does not exist yet, the
    /// nearest existing ancestor is resolved and the missing components are
    /// appended back.
    private static func resolvedFileURL(_ url: URL, fileManager: FileManager) -> URL {
        var existing = standardizedFileURL(url, fileManager: fileManager)
        var missingComponents: [String] = []
        while !fileManager.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent()
            guard parent.path != existing.path else { break }
            missingComponents.append(existing.lastPathComponent)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath()
        for component in missingComponents.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL
    }

    /// Component-wise containment: `container` is `candidate` or one of its
    /// ancestors. A shared prefix that is not a whole component
    /// (`/a/memory` and `/a/memory2`) never matches.
    private static func isSameOrContains(_ container: URL, _ candidate: URL) -> Bool {
        let containerComponents = container.standardizedFileURL.pathComponents
        let candidateComponents = candidate.standardizedFileURL.pathComponents
        guard containerComponents.count <= candidateComponents.count else { return false }
        return candidateComponents
            .prefix(containerComponents.count)
            .elementsEqual(containerComponents)
    }

    /// Asks for the device id, proposing the saved one or a generated value,
    /// and returns the sanitized identifier (letters, digits, `-`, `_`). An
    /// input with no usable character prints a message and asks again.
    /// `prompt`, `write` and `generate` replace the line editor, the output and
    /// the generator in tests.
    static func promptMemoryDeviceId(
        defaultValue: String?,
        prompt: MemoryDirectoryStringPrompter = {
            try promptString($0, defaultValue: $1, allowEmpty: $2, help: $3)
        },
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        generate: () -> String = MemoryDirectoryConfig.generateDeviceId
    ) throws -> String {
        let proposed: String
        if let defaultValue,
           let sanitizedDefault = MemoryDirectoryConfig.sanitizedDeviceId(defaultValue) {
            proposed = sanitizedDefault
        } else {
            proposed = generate()
            write("Generated device id: \(proposed)\n")
        }
        while true {
            let deviceId = try prompt(
                "Memory device id",
                proposed,
                false,
                "Enter this installation's name inside the shared directory: it is reduced to letters, digits, '-' and '_', and names the only log file this installation writes."
            )
            if let sanitized = MemoryDirectoryConfig.sanitizedDeviceId(deviceId) {
                return sanitized
            }
            write("Device id must contain at least one letter, digit, '-' or '_'.\n")
        }
    }

    /// Pure manifest transition used by setup and tests: it rebuilds every
    /// existing field, sets `memory` to `directory`/`deviceId`, and clears the
    /// field when `directory` is `nil`. No I/O.
    static func manifestByUpdatingMemoryDirectory(
        _ manifest: AgentSettingsManifest?,
        directory: String?,
        deviceId: String?
    ) -> AgentSettingsManifest {
        AgentSettingsManifest(
            version: manifest?.version ?? AgentSettingsManifest.currentVersion,
            providers: manifest?.providers ?? [],
            models: manifest?.models ?? [],
            selectedModelID: manifest?.selectedModelID,
            selectedThinkingSelection: manifest?.selectedThinkingSelection,
            telegram: manifest?.telegram,
            voice: manifest?.voice,
            remoteAPIKeysByProviderID: manifest?.remoteAPIKeysByProviderID ?? [:],
            localExecAllowedCommands: manifest?.localExecAllowedCommands ?? [],
            chatGPTSubscriptionCredentials: manifest?.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest?.anthropicSubscriptionCredentials,
            responseLanguage: manifest?.responseLanguage,
            memoryEmbedding: manifest?.memoryEmbedding,
            memory: directory.map {
                AgentMemoryDirectorySettingsManifest(directory: $0, deviceId: deviceId)
            }
        )
    }

    /// The configured directory, with its device id when one is assigned, or
    /// "not configured".
    static func memoryDirectorySetupDetail(
        _ manifest: AgentSettingsManifest?
    ) -> String {
        guard let memory = manifest?.memory, memory.isConfigured else {
            return "not configured"
        }
        guard let deviceId = memory.deviceId else {
            return memory.directory
        }
        return "\(memory.directory) · \(deviceId)"
    }
}
