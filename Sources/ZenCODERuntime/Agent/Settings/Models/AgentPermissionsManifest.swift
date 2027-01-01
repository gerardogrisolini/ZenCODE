//
//  AgentPermissionsManifest.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 07/06/26.
//

import Foundation

/// What the operator approved with "Always", in every session and folder.
public struct AgentPermissionsManifest: Codable, Equatable, Sendable, SensitiveVersionedManifest {
    /// One operation of a tool: the same tool with the same command text.
    public struct AllowedOperation: Codable, Hashable, Sendable {
        public let tool: String
        public let command: String

        public init(tool: String, command: String) {
            self.tool = tool
            self.command = command
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case localExecAllowedCommands
        case allowedOperations
    }

    public static let currentVersion = 1
    public static let minimumSupportedVersion = 1

    public let version: Int
    /// The executables `local.exec` may run, with any arguments. An entry can
    /// also fix the environment and the options of its executable, as in
    /// `GIT_PAGER=cat git` or `git -c key=value`.
    public let localExecAllowedCommands: [String]
    /// The approved operations of the other tools, and the `local.exec`
    /// commands whose executables could not all be told or that write a file
    /// with a redirection.
    public let allowedOperations: [AllowedOperation]

    public init(
        version: Int = Self.currentVersion,
        localExecAllowedCommands: [String] = [],
        allowedOperations: [AllowedOperation] = []
    ) {
        self.init(
            version: version,
            normalizedLocalExecAllowedCommandIdentities: localExecAllowedCommands.flatMap {
                LocalExecCommandParser.identities(ofSavedEntry: $0)
            },
            allowedOperations: allowedOperations
        )
    }

    private init(
        version: Int,
        normalizedLocalExecAllowedCommandIdentities: [String],
        allowedOperations: [AllowedOperation]
    ) {
        self.version = version
        self.localExecAllowedCommands = Self.deduplicatedCommandIdentities(
            normalizedLocalExecAllowedCommandIdentities
        )
        var seen = Set<AllowedOperation>()
        self.allowedOperations = allowedOperations.filter { seen.insert($0).inserted }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        localExecAllowedCommands = try container.decode([String].self, forKey: .localExecAllowedCommands)
        allowedOperations = try container.decodeIfPresent([AllowedOperation].self, forKey: .allowedOperations) ?? []
    }

    /// The operations are written only when there are some, so a file without
    /// them stays as earlier versions wrote it.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(localExecAllowedCommands, forKey: .localExecAllowedCommands)
        if !allowedOperations.isEmpty {
            try container.encode(allowedOperations, forKey: .allowedOperations)
        }
    }

    public func containsLocalExecAllowedCommand(_ commandIdentity: String) -> Bool {
        localExecAllowedCommands.contains {
            LocalExecCommandParser.identity(commandIdentity, isCoveredBy: $0)
        }
    }

    func appendingLocalExecAllowedCommandIdentities(
        _ commandIdentities: [String]
    ) -> AgentPermissionsManifest {
        AgentPermissionsManifest(
            version: version,
            normalizedLocalExecAllowedCommandIdentities: localExecAllowedCommands + commandIdentities,
            allowedOperations: allowedOperations
        )
    }

    func appendingAllowedOperation(_ operation: AllowedOperation) -> AgentPermissionsManifest {
        AgentPermissionsManifest(
            version: version,
            normalizedLocalExecAllowedCommandIdentities: localExecAllowedCommands,
            allowedOperations: allowedOperations + [operation]
        )
    }

    private static func deduplicatedCommandIdentities(_ identities: [String]) -> [String] {
        var seen = Set<String>()
        return identities.compactMap { identity in
            let normalized = identity.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty,
                  !LocalExecCommandParser.isNonPersistableIdentity(normalized) else {
                return nil
            }
            let isPlainName = LocalExecCommandParser.isPlainExecutableName(normalized)
            let key = isPlainName ? normalized.lowercased() : normalized
            guard seen.insert(key).inserted else {
                return nil
            }
            return normalized
        }
    }
}

public enum AgentPermissionsManifestStore {
    public static let permissionsFilename = "permissions.json"

    public static func load() -> AgentPermissionsManifest? {
        try? loadRequired()
    }

    public static func loadRequired() throws -> AgentPermissionsManifest {
        try loadRequired(from: permissionsURL())
    }

    public static func loadRequired(
        from url: URL
    ) throws -> AgentPermissionsManifest {
        try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: url.deletingLastPathComponent()
        ) {
            try loadRequiredUnlocked(from: url)
        }
    }

    static func loadRequiredUnlocked(
        from url: URL
    ) throws -> AgentPermissionsManifest {
        try SensitiveManifestFile.loadUnlocked(
            AgentPermissionsManifest.self,
            from: url,
            failure: AgentPermissionsManifestStoreError.self
        )
    }

    static func appendingLocalExecAllowedCommandIdentities(
        _ identities: [String]
    ) throws -> AgentPermissionsManifest {
        try update { $0.appendingLocalExecAllowedCommandIdentities(identities) }
    }

    /// Replaces the saved manifest with what `transform` makes of it, under the
    /// manifest lock; a missing file counts as an empty manifest, and an
    /// unchanged one is not written.
    @discardableResult
    static func update(
        _ transform: (AgentPermissionsManifest) -> AgentPermissionsManifest
    ) throws -> AgentPermissionsManifest {
        let url = permissionsURL()
        return try SensitiveManifestCoordination.withExclusiveLock(
            supportDirectoryURL: url.deletingLastPathComponent()
        ) {
            let current: AgentPermissionsManifest
            do {
                current = try loadRequiredUnlocked(from: url)
            } catch AgentPermissionsManifestStoreError.missingFile(_) {
                current = AgentPermissionsManifest()
            }
            let updated = transform(current)
            if updated != current {
                try SensitiveFilePermissions.write(
                    SensitiveManifestFile.encodedData(updated),
                    to: url
                )
            }
            return updated
        }
    }

    public static func permissionsURL(fileManager: FileManager = .default) -> URL {
        AppStorageDirectory.appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent(permissionsFilename)
            .standardizedFileURL
    }
}

public enum AgentPermissionsManifestStoreError: LocalizedError, SensitiveManifestStoreError {
    case missingFile(URL)
    case unreadableFile(URL, Error)
    case invalidFile(URL, Error)
    case unsupportedVersion(URL, Int, Int)

    public var errorDescription: String? {
        switch self {
        case let .missingFile(url):
            return "Missing ZenCODE permissions file: \(url.path)"
        case let .unreadableFile(url, error):
            return "Unable to read ZenCODE permissions file \(url.path): \(error.localizedDescription)"
        case let .invalidFile(url, error):
            return "Invalid ZenCODE permissions file \(url.path): \(error.localizedDescription)"
        case let .unsupportedVersion(url, found, expected):
            return "Unsupported ZenCODE permissions file \(url.path): version \(found), expected \(expected)"
        }
    }
}
