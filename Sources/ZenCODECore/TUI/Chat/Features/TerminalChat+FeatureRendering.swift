//
//  TerminalChat+FeatureRendering.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension TerminalChat {
    public nonisolated static func renderFeatureCommandUsage() -> String {
        "Usage: /feature [<goal>|list|status|reload|enable <id|name|#>|disable <id|name|#>|edit <id|name|#> [requirements]|delete <id|name|#>|build <id|name|#>|validate <id|name|#>|promote <id|name|#> (--linux|--no-linux) [--repository path] [--overwrite]]\n"
    }

    public nonisolated static func renderFeatureCommandUnavailableForAgent() -> String {
        "ZenCODE: /feature is only available with the Builder agent. Switch with /agents Builder.\n"
    }

    /// The Builder's prompt for `/feature <goal>`: the Builder chooses the
    /// metadata and the template, scaffolds a disabled draft, implements it,
    /// validates and builds it, and enables it only after both succeed.
    public nonisolated static func featureCreationPrompt(goal: String) -> String {
        """
        Create a new Swift feature that satisfies the goal below.

        1. Call `feature.list` first. When an existing feature already provides the capability, do not create a duplicate: tell me which one it is and that I can change it with `/feature edit <id>` or expose it with `/tools`, then stop.
        2. Choose the metadata yourself: a new `id` that starts with a letter or digit and contains only letters, digits, `.`, `_`, and `-`; a `displayName`; a one-line `description`; and a `toolName` in a namespace of its own (for example `<prefix>.<verb>`), which must not start with `feature.` or collide with a core tool or with the tools of another feature.
        3. Pass `template: "mcp-bridge"` to `feature.scaffold` only when the goal asks to bridge an MCP server, and only on macOS: the bridge takes `toolPrefix` in place of `toolName`, plus either an HTTP `endpointURL` or a stdio `executablePath` with optional `arguments`. When the goal does not give the endpoint or the executable, ask me for it before scaffolding. Otherwise scaffold a basic feature.
        4. Call `feature.scaffold` without `build` or `enable`, so the scaffold stays a disabled draft.
        5. Implement the real behavior in the generated package: tool description, input schema, output contract, and presentation metadata. Keep Swift tools 6.4 and the feature id. An MCP bridge is complete as generated: change it only to fix validation or build errors. Never embed credentials, API keys, tokens, passwords, or environment values in generated source or endpoint URLs; stdio bridges inherit the ZenCODE process environment.
        6. Run `feature.validate` and fix every error, then `feature.build` and fix every failure. Do not enable placeholder, incomplete, invalid, or unbuilt code. A successful `feature.build` reloads the feature runtime; do not call `feature.reload` unless files changed outside the build flow.
        7. Only after both validation and build succeed, enable the feature with `feature.enable`. Then report the feature id and, for each tool, its name and arguments, and tell me to use `/tools` to expose it in this session. If you cannot finish, leave the feature disabled and report the blocker.

        Goal / requirements:
        \(goal)
        """
    }

    public nonisolated static func featureModificationPrompt(
        report: SwiftFeatureEditReport,
        requirements: String?
    ) -> String {
        let sourceList = report.sourcePaths.isEmpty
            ? "- Source files: inspect the package under \(report.directoryPath)"
            : report.sourcePaths.map { "- \($0)" }.joined(separator: "\n")
        let packageLine = report.packagePath.map { "- Package: \($0)" } ?? "- Package: not found; inspect the feature directory"
        let adoptedLine = report.adoptedFrom.map {
            "\nThis is a local editable copy of bundled feature `\($0)`. Do not edit bundled sources directly."
        } ?? ""

        var sections = [
            """
            Modify the Swift feature `\(report.id)`.

            Feature directory:
            \(report.directoryPath)

            Main files:
            - Manifest: \(report.manifestPath)
            \(packageLine)
            - Executable: \(report.executablePath)

            Source files:
            \(sourceList)
            \(adoptedLine)

            Work on the existing package using the available file/text tools. Preserve the feature id and existing tool names unless I explicitly ask to rename them. After edits, run `feature.validate` and `feature.build` for `\(report.id)`. A successful `feature.build` reloads the runtime; use `feature.reload` only after external file changes or when runtime discovery must be refreshed.
            """
        ]

        if let requirements {
            sections.append(
                """

                Goal / requirements:
                \(requirements)
                """
            )
        } else {
            sections.append(
                """

                Goal / requirements:
                """
            )
        }
        return sections.joined()
    }

    public nonisolated static func renderFeatureStatusList(
        _ statuses: [SwiftFeatureStatus]
    ) -> String {
        guard !statuses.isEmpty else {
            return "Features: none\n"
        }

        var lines = ["Features:\n"]
        for (offset, status) in statuses.sorted(by: featureStatusSortOrder).enumerated() {
            let availability = status.available ? "" : ", unavailable"
            let state = status.enabled ? "enabled" : "disabled"
            let source = featureSourceSummary(status)
            let tools = featureStatusToolsSummary(status)
            lines.append(
                "  \(offset + 1). \(featureDisplayName(status)) [\(status.id)] - \(state)\(availability), \(source)\(tools)\n"
            )
        }
        lines.append("\nRun /feature list to open the enable/disable menu.\n")
        return lines.joined()
    }

    nonisolated static func featureCheckboxItem(_ status: SwiftFeatureStatus) -> TerminalCheckboxMenuItem<String> {
        TerminalCheckboxMenuItem(
            value: status.id,
            title: "\(featureDisplayName(status)) [\(status.id)]",
            detail: featureMenuDetail(status),
            groupTitle: nil
        )
    }

    public nonisolated static func resolvedFeatureID(
        _ rawValue: String,
        statuses: [SwiftFeatureStatus]
    ) throws -> String {
        let token = normalizedFeatureLookupKey(rawValue)
        guard !token.isEmpty else {
            throw TerminalFeatureCommandError.unknownFeature(rawValue)
        }
        if let index = Int(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
           statuses.indices.contains(index - 1) {
            return statuses.sorted(by: featureStatusSortOrder)[index - 1].id
        }

        if let status = statuses.first(where: { status in
            featureLookupKeys(status).contains(token)
        }) {
            return status.id
        }
        throw TerminalFeatureCommandError.unknownFeature(rawValue)
    }

    nonisolated static func featureDisplayName(fromID id: String) -> String {
        id.replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { word in word.prefix(1).uppercased() + word.dropFirst() }
            .joined(separator: " ")
    }

    nonisolated static func featureDisplayName(_ status: SwiftFeatureStatus) -> String {
        guard let displayName = status.displayName?.nilIfBlank else {
            return featureDisplayName(fromID: status.id)
        }
        return displayName
    }

    nonisolated static func featureMenuDetail(_ status: SwiftFeatureStatus) -> String {
        TerminalToolSelectionCatalog.featureDetail(status)
    }

    nonisolated static func featureSourceSummary(_ status: SwiftFeatureStatus) -> String {
        if status.adoptedFrom != nil {
            return "local copy"
        }
        if status.source == .bundled {
            return "bundled"
        }
        return status.editable ? "generated, editable" : "generated"
    }

    nonisolated static func featureLookupKeys(_ status: SwiftFeatureStatus) -> Set<String> {
        let keys: Set<String> = [
            normalizedFeatureLookupKey(status.id),
            normalizedFeatureLookupKey(featureDisplayName(status))
        ]
        return keys.filter { !$0.isEmpty }
    }

    nonisolated static func normalizedFeatureLookupKey(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        .unicodeScalars
        .map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : "-"
        }
        .reduce(into: "") { $0.append($1) }
        .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
        .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    nonisolated static func featureStatusSortOrder(
        lhs: SwiftFeatureStatus,
        rhs: SwiftFeatureStatus
    ) -> Bool {
        return featureDisplayName(lhs).localizedStandardCompare(featureDisplayName(rhs)) == .orderedAscending
    }

    nonisolated static func featureStatusToolsSummary(_ status: SwiftFeatureStatus) -> String {
        if !status.tools.isEmpty {
            let sample = status.tools.prefix(3).joined(separator: ", ")
            let suffix = status.tools.count > 3 ? ", ..." : ""
            let toolLabel = status.tools.count == 1 ? "tool" : "tools"
            return ", \(status.tools.count) \(toolLabel): \(sample)\(suffix)"
        }
        if status.discoversToolsAtRuntime {
            return ", discovers tools at runtime"
        }
        return ""
    }
}
