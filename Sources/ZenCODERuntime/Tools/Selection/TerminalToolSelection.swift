//
//  TerminalToolSelection.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(Darwin)

import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Foundation
import ToolCore

public struct TerminalToolSelectionItem: Hashable, Sendable {
    public let key: String
    public let title: String
    public let detail: String?
    public let groupTitle: String?
    public let allowedToolNames: Set<String>
    public let aliases: Set<String>
    public let requiresWorkspaceAccess: Bool
    public let externalDiscoveryPrefixes: Set<String>

    public init(
        key: String,
        title: String,
        detail: String?,
        groupTitle: String?,
        allowedToolNames: Set<String>,
        aliases: Set<String> = [],
        requiresWorkspaceAccess: Bool = false,
        externalDiscoveryPrefixes: Set<String> = []
    ) {
        self.key = key
        self.title = title
        self.detail = detail
        self.groupTitle = groupTitle
        self.allowedToolNames = allowedToolNames
        self.aliases = aliases
        self.requiresWorkspaceAccess = requiresWorkspaceAccess
        self.externalDiscoveryPrefixes = externalDiscoveryPrefixes
    }

    public func allows(toolName: String) -> Bool {
        DirectToolExecutor.isAllowed(
            toolName,
            allowedToolNames: allowedToolNames
        )
    }
}

public enum TerminalToolSelectionCatalog {
    public struct AmbiguousSelectionError: LocalizedError, Equatable {
        public let token: String
        public let matches: [String]

        public var errorDescription: String? {
            "Tool selection '\(token)' is ambiguous. Choose one exact key: "
                + matches.joined(separator: ", ") + "."
        }
    }

    public static let featureBuilderKey = "feature.builder"
    public static let featurePackageKeyPrefix = "feature:"
    /// The key of the core group of the `sessions.*` tools.
    public static let sessionsKey = "sessions"
    /// The other names of that group.
    private static let sessionsAliases: Set<String> = ["session"]

    /// Whether `reference` names the group of the `sessions.*` tools, by key
    /// or alias, even where the group does not exist.
    static func isSessionsReference(_ reference: String) -> Bool {
        let token = TerminalSelection.lookupKey(reference)
        return token == sessionsKey || sessionsAliases.contains(token)
    }

    public static func featurePackageKey(id: String) -> String {
        "\(featurePackageKeyPrefix)\(id)"
    }

    /// The selectable groups. The "Sessions" core group exists only where the
    /// sessions are hosted: it holds `sessionToolDescriptors`, the descriptors
    /// of that host (``SessionToolHost/descriptors``).
    public static func items(
        featureStatuses: [SwiftFeatureStatus],
        additionalDescriptors: [DirectToolDescriptor] = [],
        sessionToolDescriptors: [DirectToolDescriptor] = []
    ) -> [TerminalToolSelectionItem] {
        let featureStatuses = mergedFeatureStatuses(
            featureStatuses,
            preconfiguredStatuses: preconfiguredFeatureSelectionStatuses(
                additionalDescriptors: additionalDescriptors
            )
        )
        return coreItems(
            additionalDescriptors: additionalDescriptors,
            sessionToolDescriptors: sessionToolDescriptors
        ) + featurePackageItems(featureStatuses: featureStatuses)
    }

    public static func allowedToolNames(
        for selectedKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        let selectedKeys = normalizedSelectionKeys(selectedKeys, items: items)
        guard !selectedKeys.isEmpty else {
            return []
        }
        return Set(
            items
                .filter { selectedKeys.contains($0.key) }
                .flatMap(\.allowedToolNames)
        )
    }

    public static func externalDiscoveryPrefixes(
        for selectedKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        let selectedKeys = normalizedSelectionKeys(selectedKeys, items: items)
        return Set(
            items
                .filter { selectedKeys.contains($0.key) }
                .flatMap(\.externalDiscoveryPrefixes)
        )
    }

    public static func workspaceAccessSelectionKeys(
        for selectedKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        let selectedKeys = normalizedSelectionKeys(selectedKeys, items: items)
        return Set(
            items
                .filter { selectedKeys.contains($0.key) && $0.requiresWorkspaceAccess }
                .map(\.key)
        )
    }

    public static func parseSelection(
        _ rawSelection: String,
        items: [TerminalToolSelectionItem]
    ) throws -> Set<String> {
        try TerminalSelection.parse(rawSelection, keys: items.map(\.key)) { token in
            let matchedKeys = selectionKeys(for: token, items: items)
            guard let matchedKey = matchedKeys.first else {
                throw TerminalToolSelectionError.unknownToken(token)
            }
            guard matchedKeys.count == 1 else {
                throw AmbiguousSelectionError(
                    token: token,
                    matches: matchedKeys.sorted()
                )
            }
            return matchedKey
        }
    }

    public static func normalizedSelectionKeys(
        _ rawKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        var normalizedKeys = Set<String>()
        for rawKey in rawKeys {
            let matchedKeys = selectionKeys(for: rawKey, items: items)
            if matchedKeys.isEmpty {
                normalizedKeys.insert(rawKey)
            } else {
                normalizedKeys.formUnion(matchedKeys)
            }
        }
        return normalizedKeys
    }

    public static func selectedKeyNames(
        _ selectedKeys: Set<String>,
        items: [TerminalToolSelectionItem]
    ) -> [String] {
        let normalizedKeys = normalizedSelectionKeys(selectedKeys, items: items)
        return items
            .filter { normalizedKeys.contains($0.key) }
            .map(\.key)
    }

    public static func selectionKeys(
        for rawToken: String,
        items: [TerminalToolSelectionItem]
    ) -> Set<String> {
        let trimmedToken = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            return []
        }
        if items.contains(where: { $0.key == trimmedToken }) {
            return [trimmedToken]
        }

        let token = TerminalSelection.lookupKey(trimmedToken)
        guard !token.isEmpty else {
            return []
        }

        let namedKeys = items.filter { item in
            ([item.key, item.title] + Array(item.aliases))
                .contains { TerminalSelection.lookupKey($0) == token }
        }.map(\.key)
        // A key prefix counts only when the token is the exact key, title or
        // alias of no group.
        guard namedKeys.isEmpty else {
            return Set(namedKeys)
        }
        let prefix = trimmedToken.lowercased()
        return Set(items.map(\.key).filter { $0.lowercased().hasPrefix(prefix) })
    }

    private static func coreItems(
        additionalDescriptors: [DirectToolDescriptor],
        sessionToolDescriptors: [DirectToolDescriptor]
    ) -> [TerminalToolSelectionItem] {
        let descriptors = AgentToolSelection.selectableDescriptors(
            additionalDescriptors: additionalDescriptors
        )
        let descriptorNames = Set(descriptors.map(\.name))
        let coreGroup = "Core"

        let items = [
            TerminalToolSelectionItem(
                key: "shell",
                title: "Shell",
                detail: "Run shell commands and manage background jobs in the workspace.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter {
                    $0 == "local.exec" || $0 == "exec.job"
                },
                aliases: ["bash", "sh", "zsh", "exec", "jobs"],
                requiresWorkspaceAccess: true
            ),
            TerminalToolSelectionItem(
                key: "files",
                title: "Files",
                detail: "Read, write, edit, and move local files.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter {
                    $0.hasPrefix("local.") && $0 != "local.exec"
                },
                aliases: ["file", "local", "filesystem", "fs"],
                requiresWorkspaceAccess: true
            ),
            TerminalToolSelectionItem(
                key: "search",
                title: "Search",
                detail: "Find files by glob and search file contents.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter { $0.hasPrefix("search.") },
                aliases: Set(["grep", "glob"]).union(retiredFeatureAliases(forCoreKey: "search")),
                requiresWorkspaceAccess: true
            ),
            TerminalToolSelectionItem(
                key: "text",
                title: "Text",
                detail: "Inspect and transform local text files.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter { $0.hasPrefix("text.") },
                aliases: ["txt"],
                requiresWorkspaceAccess: true
            ),
            TerminalToolSelectionItem(
                key: "memory",
                title: "Memory",
                detail: "Manage memory notes and the session todo list.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter {
                    $0.hasPrefix("memory.") || $0.hasPrefix("todo.")
                },
                aliases: ["mem", "remember", "todo", "todos"],
                requiresWorkspaceAccess: true
            ),
            TerminalToolSelectionItem(
                key: "sub-agents",
                title: "Sub-Agents",
                detail: "Delegate work to sub-agents and coordinate session tasks.",
                groupTitle: coreGroup,
                allowedToolNames: descriptorNames.filter {
                    $0.hasPrefix("agent.") || $0.hasPrefix("tasks.")
                },
                aliases: ["agents", "agent", "subagents", "sub-agents", "tasks"]
            ),
            TerminalToolSelectionItem(
                key: sessionsKey,
                title: "Sessions",
                detail: "Open, prompt, and follow other sessions.",
                groupTitle: coreGroup,
                allowedToolNames: Set(sessionToolDescriptors.map(\.name)),
                aliases: sessionsAliases
            )
        ]

        return items.filter { !$0.allowedToolNames.isEmpty }
    }

    /// Selection references that named a retired optional feature package
    /// replaced by the core group `key`: the package key (`feature:<id>`) and
    /// the bare feature id, both still accepted as aliases of that group.
    private static func retiredFeatureAliases(forCoreKey key: String) -> Set<String> {
        Set(
            SwiftBundledFeatureCatalog.retiredFeatureCoreGroupKeys
                .filter { $0.value == key }
                .flatMap { [$0.key, featurePackageKey(id: $0.key)] }
        )
    }

    private static func featurePackageItems(
        featureStatuses: [SwiftFeatureStatus]
    ) -> [TerminalToolSelectionItem] {
        featureStatuses
            .filter { $0.enabled && $0.available && !offersOnlyServices($0) }
            .sorted { lhs, rhs in
                featureTitle(lhs).localizedStandardCompare(featureTitle(rhs)) == .orderedAscending
            }
            .map { status in
                let allowedNames = featurePackageAllowedNames(from: [status])
                return TerminalToolSelectionItem(
                    key: featurePackageKey(id: status.id),
                    title: featureTitle(status),
                    detail: featureDetail(status),
                    groupTitle: "Feature Packages",
                    allowedToolNames: allowedNames,
                    aliases: featureAliases(status),
                    // A feature runs its own code on the workspace.
                    requiresWorkspaceAccess: true,
                    externalDiscoveryPrefixes: externalDiscoveryPrefixes(from: [status])
                )
            }
    }

    private static func preconfiguredFeatureSelectionStatuses(
        additionalDescriptors: [DirectToolDescriptor]
    ) -> [SwiftFeatureStatus] {
        let descriptors = AgentToolSelection.selectableDescriptors(
            additionalDescriptors: additionalDescriptors
        )
        return SwiftBundledFeatureCatalog.definitions().map { feature in
            let tools = descriptors.filter { descriptor in
                feature.tools.contains(where: { $0.name == descriptor.name })
                    || feature.toolNamePrefixes.contains(where: descriptor.name.hasPrefix)
                    || feature.toolNameAliases.contains(descriptor.name)
            }.map(\.name)
            return bundledFeatureSelectionStatus(
                id: feature.id,
                tools: tools,
                toolNamePrefixes: feature.toolNamePrefixes
            )
        }.filter { !$0.tools.isEmpty || !$0.toolNamePrefixes.isEmpty }
    }

    private static func bundledFeatureDescription(id: String) -> String? {
        SwiftFeatureRuntime.bundledFeatureDefinitions()
            .first { $0.id == id }?
            .description?
            .nilIfBlank
    }

    private static func bundledFeatureSelectionStatus(
        id: String,
        tools: [String],
        toolNamePrefixes: [String] = []
    ) -> SwiftFeatureStatus {
        SwiftFeatureStatus(
            id: id,
            displayName: nil,
            description: bundledFeatureDescription(id: id),
            source: .bundled,
            enabled: true,
            available: true,
            executablePath: "",
            manifestPath: nil,
            tools: tools,
            toolNamePrefixes: toolNamePrefixes,
            toolNameAliases: [],
            discoversToolsAtRuntime: !toolNamePrefixes.isEmpty,
            build: nil,
            generated: nil,
            issue: nil
        )
    }

    private static func mergedFeatureStatuses(
        _ statuses: [SwiftFeatureStatus],
        preconfiguredStatuses: [SwiftFeatureStatus]
    ) -> [SwiftFeatureStatus] {
        var statusesByID = Dictionary(uniqueKeysWithValues: preconfiguredStatuses.map { ($0.id, $0) })
        for status in statuses {
            if let preconfiguredStatus = statusesByID[status.id] {
                statusesByID[status.id] = mergedFeatureStatus(
                    status,
                    with: preconfiguredStatus
                )
            } else {
                statusesByID[status.id] = status
            }
        }
        return Array(statusesByID.values)
    }

    private static func mergedFeatureStatus(
        _ status: SwiftFeatureStatus,
        with preconfiguredStatus: SwiftFeatureStatus
    ) -> SwiftFeatureStatus {
        var merged = SwiftFeatureStatus(
            id: status.id,
            displayName: status.displayName ?? preconfiguredStatus.displayName,
            description: status.description ?? preconfiguredStatus.description,
            source: status.source,
            isCore: status.isCore || preconfiguredStatus.isCore,
            adoptedFrom: status.adoptedFrom ?? preconfiguredStatus.adoptedFrom,
            editable: status.editable || preconfiguredStatus.editable,
            adoptable: status.adoptable || preconfiguredStatus.adoptable,
            enabled: status.enabled,
            available: status.available,
            executablePath: status.executablePath,
            manifestPath: status.manifestPath,
            tools: sortedUnique(status.tools + preconfiguredStatus.tools),
            toolNamePrefixes: sortedUnique(status.toolNamePrefixes + preconfiguredStatus.toolNamePrefixes),
            toolNameAliases: sortedUnique(status.toolNameAliases + preconfiguredStatus.toolNameAliases),
            discoversToolsAtRuntime: status.discoversToolsAtRuntime || preconfiguredStatus.discoversToolsAtRuntime,
            build: status.build ?? preconfiguredStatus.build,
            generated: status.generated ?? preconfiguredStatus.generated,
            issue: status.issue ?? preconfiguredStatus.issue
        )
        merged.hostDeclaration = status.hostDeclaration ?? preconfiguredStatus.hostDeclaration
        return merged
    }

    private static func sortedUnique(_ values: [String]) -> [String] {
        Set(values.compactMap(\.nilIfBlank)).sorted()
    }

    private static func featurePackageAllowedNames(
        from statuses: [SwiftFeatureStatus]
    ) -> Set<String> {
        Set(
            statuses.flatMap { status in
                status.tools + status.toolNamePrefixes
            }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        )
    }

    private static func externalDiscoveryPrefixes(
        from statuses: [SwiftFeatureStatus]
    ) -> Set<String> {
        Set(statuses.flatMap(\.toolNamePrefixes))
    }

    private static func featureTitle(_ status: SwiftFeatureStatus) -> String {
        if let displayName = status.displayName?.nilIfBlank {
            return displayName
        }
        return SwiftFeatureRuntime.adoptedDisplayName(for: status.id)
    }

    public static func featureDetail(_ status: SwiftFeatureStatus) -> String {
        if let description = status.description?.nilIfBlank {
            return description
        }
        return status.source == .bundled ? "bundled Swift feature package" : "generated Swift feature package"
    }

    private static func featureAliases(_ status: SwiftFeatureStatus) -> Set<String> {
        var aliases = Set<String>()
        aliases.insert(status.id)
        aliases.insert(featureTitle(status))
        aliases.formUnion(status.tools)
        aliases.formUnion(status.toolNamePrefixes)
        aliases.formUnion(status.toolNameAliases)
        aliases.formUnion(hostDeclaration(of: status)?.selectionReferences ?? [])
        return aliases
    }

    /// Whether the feature works for the host alone: it offers a service and
    /// names no tool, so there is nothing to select.
    private static func offersOnlyServices(_ status: SwiftFeatureStatus) -> Bool {
        status.tools.isEmpty
            && status.toolNamePrefixes.isEmpty
            && status.toolNameAliases.isEmpty
            && hostDeclaration(of: status)?.services.isEmpty == false
    }

    /// The `host` block of the status, or else, for one not made from a record
    /// or a bundle, that of the catalog.
    private static func hostDeclaration(of status: SwiftFeatureStatus) -> SwiftFeatureHostDeclaration? {
        status.hostDeclaration ?? SwiftBundledFeatureCatalog.host(forFeatureID: status.id)
    }
}
