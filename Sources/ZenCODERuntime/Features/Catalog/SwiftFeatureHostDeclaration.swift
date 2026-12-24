//
//  SwiftFeatureHostDeclaration.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `host` block of a feature: what the feature asks of the application
//  that hosts it, declared as data so that the core never names a feature.
//

import Foundation
import ToolCore

/// What a feature asks of its host.
///
/// A bundled feature declares it in its `feature-distribution.json`, which the
/// generated catalog carries. An installed `feature.json` may declare one too.
/// `SwiftBundledFeatureCatalog.host(forFeatureID:manifestHost:)` is the single
/// rule that combines the two: it takes the catalog-only fields from the
/// catalog whatever a manifest says.
///
/// Every field is optional and an empty one is not encoded. Unknown keys are
/// ignored, so a newer declaration stays readable; a known key with a value of
/// the wrong type makes the declaration invalid.
public struct SwiftFeatureHostDeclaration: Codable, Hashable, Sendable {
    /// Further names that select the feature in `/tools`.
    public let selectionAliases: [String]
    /// Earlier IDs of the feature. A saved selection may still hold them.
    public let legacyIDs: [String]
    /// Tools that need the user's consent at every call when they do not
    /// declare a preflight of their own.
    public let consentRequiredTools: [String]
    /// Tools that share live frames with the model. A tool says so in its own
    /// contract, which is what the host follows: this list only lets it answer
    /// clearly when the installed feature is too old to have one.
    public let liveFrameTools: [String]
    /// Calls the host makes on its own. Catalog only.
    public let services: [Service]
    /// Contributions to the recommended agent profiles. Catalog only.
    public let profiles: [Profile]
    /// `Info.plist` usage descriptions, by key, of the permissions the feature
    /// asks for through the application. Catalog only.
    public let applicationUsageDescriptions: [String: String]
    /// Directories the feature keeps in the support directory. Catalog only.
    public let supportDirectories: [SupportDirectory]
    /// The files each tool touches, by tool name, as its contract declares
    /// them. The host uses it only to present a call that carries no contract,
    /// never to decide about consent or memory. Catalog only.
    public let toolFileAccess: [String: ToolFileAccess]

    public init(
        selectionAliases: [String] = [],
        legacyIDs: [String] = [],
        consentRequiredTools: [String] = [],
        liveFrameTools: [String] = [],
        services: [Service] = [],
        profiles: [Profile] = [],
        applicationUsageDescriptions: [String: String] = [:],
        supportDirectories: [SupportDirectory] = [],
        toolFileAccess: [String: ToolFileAccess] = [:]
    ) {
        self.selectionAliases = selectionAliases.compactMap(\.nilIfBlank)
        self.legacyIDs = legacyIDs.compactMap(\.nilIfBlank)
        self.consentRequiredTools = consentRequiredTools.compactMap(\.nilIfBlank)
        self.liveFrameTools = liveFrameTools.compactMap(\.nilIfBlank)
        self.services = services
        self.profiles = profiles
        self.applicationUsageDescriptions = applicationUsageDescriptions
        self.supportDirectories = supportDirectories
        self.toolFileAccess = toolFileAccess
    }

    private enum CodingKeys: String, CodingKey {
        case selectionAliases
        case legacyIDs
        case consentRequiredTools
        case liveFrameTools
        case services
        case profiles
        case applicationUsageDescriptions
        case supportDirectories
        case toolFileAccess
    }

    /// The keys that count only in the catalog, so in a
    /// `feature-distribution.json`: in a `feature.json` they declare nothing.
    package static let catalogOnlyKeys = Set([
        CodingKeys.services, .profiles, .applicationUsageDescriptions, .supportDirectories, .toolFileAccess
    ].map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            selectionAliases: try container.decodeIfPresent([String].self, forKey: .selectionAliases) ?? [],
            legacyIDs: try container.decodeIfPresent([String].self, forKey: .legacyIDs) ?? [],
            consentRequiredTools: try container.decodeIfPresent([String].self, forKey: .consentRequiredTools) ?? [],
            liveFrameTools: try container.decodeIfPresent([String].self, forKey: .liveFrameTools) ?? [],
            services: try container.decodeIfPresent([Service].self, forKey: .services) ?? [],
            profiles: try container.decodeIfPresent([Profile].self, forKey: .profiles) ?? [],
            applicationUsageDescriptions: try container.decodeIfPresent(
                [String: String].self,
                forKey: .applicationUsageDescriptions
            ) ?? [:],
            supportDirectories: try container.decodeIfPresent(
                [SupportDirectory].self,
                forKey: .supportDirectories
            ) ?? [],
            toolFileAccess: try container.decodeIfPresent(
                [String: ToolFileAccess].self,
                forKey: .toolFileAccess
            ) ?? [:]
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfNotEmpty(selectionAliases, forKey: .selectionAliases)
        try container.encodeIfNotEmpty(legacyIDs, forKey: .legacyIDs)
        try container.encodeIfNotEmpty(consentRequiredTools, forKey: .consentRequiredTools)
        try container.encodeIfNotEmpty(liveFrameTools, forKey: .liveFrameTools)
        try container.encodeIfNotEmpty(services, forKey: .services)
        try container.encodeIfNotEmpty(profiles, forKey: .profiles)
        try container.encodeIfNotEmpty(applicationUsageDescriptions, forKey: .applicationUsageDescriptions)
        try container.encodeIfNotEmpty(supportDirectories, forKey: .supportDirectories)
        try container.encodeIfNotEmpty(toolFileAccess, forKey: .toolFileAccess)
    }

    /// The names that select the feature exactly: its aliases and, for each
    /// earlier ID, both the bare ID and its package key (`feature:<id>`).
    package var selectionReferences: Set<String> {
        Set(selectionAliases).union(
            legacyIDs.flatMap { [$0, TerminalToolSelectionCatalog.featurePackageKey(id: $0)] }
        )
    }
}

extension SwiftFeatureHostDeclaration {
    /// Something the host can ask an enabled feature to do on its own, without
    /// a model turn.
    public struct Service: Codable, Hashable, Sendable {
        /// What the service does, for example `mail.send`. The host defines the
        /// kinds it uses and the arguments it adds to a call.
        public let kind: String
        /// The tool that provides the service.
        public let tool: String
        /// The fixed arguments of every call.
        public let arguments: [String: JSONValue]

        public init(kind: String, tool: String, arguments: [String: JSONValue] = [:]) {
            self.kind = kind
            self.tool = tool
            self.arguments = arguments
        }

        private enum CodingKeys: String, CodingKey {
            case kind
            case tool
            case arguments
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                kind: try container.decode(String.self, forKey: .kind),
                tool: try container.decode(String.self, forKey: .tool),
                arguments: try container.decodeIfPresent([String: JSONValue].self, forKey: .arguments) ?? [:]
            )
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(kind, forKey: .kind)
            try container.encode(tool, forKey: .tool)
            try container.encodeIfNotEmpty(arguments, forKey: .arguments)
        }
    }

    /// The feature belongs to the default tools of the recommended profile of
    /// `role`, and may add instructions to it.
    public struct Profile: Codable, Hashable, Sendable {
        /// An `AgentProfileRole` raw value. It stays a string so that a role
        /// this version does not know is skipped instead of failing to decode.
        public let role: String
        /// Title, without the colon, of the section of the instructions that
        /// `instructions` belongs to. A section the profile already has gets
        /// them before its own lines; any other one is a section of its own.
        public let section: String?
        /// The lines to add, as they appear in the profile.
        public let instructions: String?

        public init(role: String, section: String? = nil, instructions: String? = nil) {
            self.role = role
            self.section = section
            self.instructions = instructions
        }
    }

    /// A directory the feature keeps in the support directory.
    public struct SupportDirectory: Codable, Hashable, Sendable {
        /// Path relative to the support directory.
        public let path: String
        /// Names, directly inside the directory, of the run-time entries that
        /// never enter a backup, whatever their file type.
        public let archiveExcludedEntries: [String]
        /// Marks the directory as in use: while its owner is alive, no cleanup
        /// group is deleted.
        public let processLock: ProcessLock?
        /// What the support directory cleanup offers to delete, in menu order.
        public let cleanupGroups: [CleanupGroup]

        public init(
            path: String,
            archiveExcludedEntries: [String] = [],
            processLock: ProcessLock? = nil,
            cleanupGroups: [CleanupGroup] = []
        ) {
            self.path = path
            self.archiveExcludedEntries = archiveExcludedEntries
            self.processLock = processLock
            self.cleanupGroups = cleanupGroups
        }

        private enum CodingKeys: String, CodingKey {
            case path
            case archiveExcludedEntries
            case processLock
            case cleanupGroups
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                path: try container.decode(String.self, forKey: .path),
                archiveExcludedEntries: try container.decodeIfPresent(
                    [String].self,
                    forKey: .archiveExcludedEntries
                ) ?? [],
                processLock: try container.decodeIfPresent(ProcessLock.self, forKey: .processLock),
                cleanupGroups: try container.decodeIfPresent([CleanupGroup].self, forKey: .cleanupGroups) ?? []
            )
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(path, forKey: .path)
            try container.encodeIfNotEmpty(archiveExcludedEntries, forKey: .archiveExcludedEntries)
            try container.encodeIfPresent(processLock, forKey: .processLock)
            try container.encodeIfNotEmpty(cleanupGroups, forKey: .cleanupGroups)
        }
    }

    /// A lock held by a symbolic link whose target ends in `-<pid>`, the pid of
    /// the process that uses the directory.
    public struct ProcessLock: Codable, Hashable, Sendable {
        /// Name of the link, directly inside the directory.
        public let entry: String
        /// Name of the owning process, for messages.
        public let processName: String
        /// What the process is using, for messages.
        public let resourceName: String

        public init(entry: String, processName: String, resourceName: String) {
            self.entry = entry
            self.processName = processName
            self.resourceName = resourceName
        }
    }

    /// Data the feature creates again when it needs it.
    public struct CleanupGroup: Codable, Hashable, Sendable {
        public let title: String
        public let detail: String
        /// Paths relative to the support directory entry that declares them.
        public let paths: [String]

        public init(title: String, detail: String, paths: [String]) {
            self.title = title
            self.detail = detail
            self.paths = paths
        }
    }
}

private extension KeyedEncodingContainer {
    mutating func encodeIfNotEmpty<Value: Encodable & Collection>(_ value: Value, forKey key: Key) throws {
        guard !value.isEmpty else { return }
        try encode(value, forKey: key)
    }
}
