//
//  AgentBindingRanking+Names.swift
//  ZenCODE
//

import Foundation
import ToolCore
import ZenCODERuntime

extension AgentBindingRanking {
    // MARK: - Names

    /// One leaderboard row with its name taken apart.
    struct Row {
        let entry: ArenaLeaderboardEntry
        /// The Arena name without the final parenthesis.
        let name: String
        let level: AgentThinkingSelection?
    }

    /// The rows of one Arena name, whatever their thinking level.
    struct Group {
        let key: String
        /// `key` without its date token.
        let baseKey: String
        let dateToken: String?
        let rows: [Row]
    }

    /// The Arena name of a row, and its thinking level when the name ends with
    /// a parenthesis that holds one of `max`, `xhigh`, `high`, `medium`, `low`,
    /// or `minimal`, in any case. Another label gives no level; the final
    /// parenthesis is removed all the same.
    static func parse(
        arenaModelName rawName: String
    ) -> (name: String, level: AgentThinkingSelection?) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else {
            return (trimmed, nil)
        }
        let label = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let name = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
        let level: AgentThinkingSelection?
        switch label {
        case "max": level = .max
        case "xhigh": level = .xhigh
        case "high": level = .high
        case "medium": level = .medium
        case "low": level = .low
        case "minimal": level = .minimal
        default: level = nil
        }
        return (name, level)
    }

    /// Lowercase, without diacritics, with every run of letters and digits
    /// separated from the next by one space: `Claude-Opus 4.5` becomes
    /// `claude opus 4 5`.
    static func normalizedKey(_ value: String) -> String {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased()
        var tokens: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens.joined(separator: " ")
    }

    /// `key` without its final token when that is a date of 4 or 8 digits
    /// (`0805`, `20250805`), and the token. A key that is only that token keeps it.
    static func splitDateToken(_ key: String) -> (base: String, dateToken: String?) {
        let tokens = key.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count > 1, let last = tokens.last,
              last.count == 4 || last.count == 8,
              last.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else {
            return (key, nil)
        }
        return (tokens.dropLast().joined(separator: " "), String(last))
    }

    /// `key` with its version taken out, and the version: the first run of
    /// numbers of one or two digits, with or without a `v` (`claude opus 5 6` is
    /// `claude opus #` and 5, 6; `deepseek v4 1 flash` is `deepseek # flash` and
    /// 4, 1). `nil` for a key without such a number, or with nothing else.
    static func splitVersion(_ key: String) -> (family: String, version: [Int])? {
        func number(_ token: Substring) -> Int? {
            let digits = token.hasPrefix("v") ? token.dropFirst() : token
            guard (1...2).contains(digits.count),
                  digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            return Int(digits)
        }
        let tokens = key.split(separator: " ")
        guard let start = tokens.firstIndex(where: { number($0) != nil }) else { return nil }
        let version = tokens[start...].prefix { number($0) != nil }
        guard version.count < tokens.count else { return nil }
        return (
            (tokens[..<start] + [versionMark] + tokens[version.endIndex...]).joined(separator: " "),
            version.compactMap(number)
        )
    }

    /// What stands for the version in the family of ``splitVersion(_:)``.
    private static let versionMark: Substring = "#"

    /// The keys a catalog model is looked up by, most specific first: the name
    /// in its `modelID` (see ``modelName(inModelID:)``), and its title when it
    /// has one.
    static func catalogKeys(for model: AgentSettingsModelManifest) -> [String] {
        let name = modelName(inModelID: model.modelID)
        var keys: [String] = []
        for key in [name, model.title ?? ""].map(normalizedKey) where !key.isEmpty && !keys.contains(key) {
            keys.append(key)
        }
        return keys
    }

    /// The model name in `modelID`, without the provider and the tag.
    ///
    /// The provider is what comes before the last `/`, or before the `:` of an
    /// ID with no `/` (`claude:claude-opus-4-5`). Any other `:` starts a tag,
    /// which is not part of the name (`deepseek/deepseek-r1:free`), unless it is
    /// a size: `qwen3:32b` is `qwen3 32b`, because another size is another model.
    private static func modelName(inModelID modelID: String) -> String {
        let slash = modelID.lastIndex(of: "/")
        let segment = slash.map { modelID[modelID.index(after: $0)...] } ?? modelID[...]
        let parts = segment.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 1, let last = parts.last else { return String(segment) }
        let name = parts[parts.count - 2]
        if last.range(
            of: #"^[0-9]+(\.[0-9]+)?[bm]\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return "\(name) \(last)"
        }
        return String(slash != nil || parts.count > 2 ? name : last)
    }

    /// The rows grouped by normalized name, in the order the names appear.
    static func groups(of leaderboard: [ArenaLeaderboardEntry]) -> [Group] {
        var order: [String] = []
        var rowsByKey: [String: [Row]] = [:]
        for entry in leaderboard {
            let parsed = parse(arenaModelName: entry.modelName)
            let key = normalizedKey(parsed.name)
            guard !key.isEmpty else { continue }
            if rowsByKey[key] == nil {
                order.append(key)
            }
            rowsByKey[key, default: []].append(
                Row(entry: entry, name: parsed.name, level: parsed.level)
            )
        }
        return order.map { key in
            let split = splitDateToken(key)
            return Group(
                key: key,
                baseKey: split.base,
                dateToken: split.dateToken,
                rows: rowsByKey[key] ?? []
            )
        }
    }

    /// The Arena name of `model`: the first of its keys that a name equals; or,
    /// with the date token (4 or 8 digits at the end) taken off both sides, the
    /// first key that some name equals. Of several such names the one whose
    /// date token ends with the catalog's wins, then the greater date token.
    ///
    /// Without such a name, another version can stand for the model:
    ///
    /// - a model newer than the leaderboard uses the latest earlier version with
    ///   the same major number (`claude-opus-5-6` uses `claude-opus-5-5`), never
    ///   a later one;
    /// - a model that names no version uses the latest one (`deepseek-flash`
    ///   uses `deepseek-v4.1-flash`).
    static func match(
        for model: AgentSettingsModelManifest,
        in groups: [Group]
    ) -> (group: Group, version: MatchedVersion)? {
        let keys = catalogKeys(for: model)
        for key in keys {
            if let group = groups.first(where: { $0.key == key }) {
                return (group, .same)
            }
        }
        for key in keys {
            let split = splitDateToken(key)
            let candidates = groups.filter { $0.baseKey == split.base }
            if let group = preferred(among: candidates, catalogDateToken: split.dateToken) {
                return (group, .same)
            }
        }
        let versioned = groups.compactMap { group in
            splitVersion(group.baseKey).map { (group: group, family: $0.family, version: $0.version) }
        }
        for key in keys {
            let split = splitDateToken(key)
            let own = splitVersion(split.base)
            let candidates = versioned.filter { other in
                guard let own else {
                    return other.family.split(separator: " ").filter { $0 != versionMark }
                        .joined(separator: " ") == split.base
                }
                return other.family == own.family
                    && other.version.first == own.version.first
                    && other.version.lexicographicallyPrecedes(own.version)
            }
            guard let latest = candidates.map(\.version).max(by: { $0.lexicographicallyPrecedes($1) }),
                  let group = preferred(
                      among: candidates.filter { $0.version == latest }.map(\.group),
                      catalogDateToken: own == nil ? split.dateToken : nil
                  ) else { continue }
            return (group, own == nil ? .latest : .earlier)
        }
        return nil
    }

    private static func preferred(among groups: [Group], catalogDateToken: String?) -> Group? {
        guard var preferred = groups.first else { return nil }
        for group in groups.dropFirst()
        where isPreferred(group, over: preferred, catalogDateToken: catalogDateToken) {
            preferred = group
        }
        return preferred
    }

    private static func isPreferred(
        _ group: Group,
        over other: Group,
        catalogDateToken: String?
    ) -> Bool {
        func endsWithCatalogDate(_ group: Group) -> Bool {
            guard let catalogDateToken, let token = group.dateToken else { return false }
            return token.hasSuffix(catalogDateToken)
        }
        let groupMatches = endsWithCatalogDate(group)
        let otherMatches = endsWithCatalogDate(other)
        if groupMatches != otherMatches {
            return groupMatches
        }
        return (group.dateToken.flatMap { Int($0) } ?? -1) > (other.dateToken.flatMap { Int($0) } ?? -1)
    }
}
