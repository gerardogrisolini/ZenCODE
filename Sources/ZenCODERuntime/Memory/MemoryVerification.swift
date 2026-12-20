//
//  MemoryVerification.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/12/26.
//
//  The on-demand, read-only check behind `/memory verify [id]`.
//

import Foundation

/// The check behind `/memory verify [id]`: the active entries one profile owns
/// in a workspace graph (``MemoryAuthorScope``), against the checkout and
/// against each other. Never the Assistant's global graph. Everything it
/// reports is a hint to inspect, never a verdict:
///
/// - **Sources.** The paths an entry cites (``MemoryCitedPaths``) are looked up
///   under the workspace root, one component at a time with `attributesOfItem`
///   (metadata only, no file is opened). A path is missing only when its
///   directory can be listed and lacks the name; a regular file is reported
///   when its modification time is later than the last change of the entry
///   (``MemoryWorkState/lastModified(of:)``), which only says it was written
///   since. No symbolic link is followed, inside the workspace or out: a path
///   through one, or through a directory that cannot be read, is excluded.
/// - **Kind.** Decision or observation by an explicit tag only
///   (``kind(ofTags:)``).
/// - **Consolidation.** An explicit `supersedes` edge or the same significant
///   title; the detail of one entry adds the lexical rule of `memory.write`,
///   without vectors.
/// - **Possible conflicts.** An explicit `contradicts` edge, or lines of two
///   entries identical but for one opposite boolean value
///   (``valueAssertions(in:maximumEvidenceLength:)``). Such a pair is never
///   proposed for consolidation.
///
/// Pairs join visible active entries only. Nothing is written, embedded or
/// sent, and every list is bounded by ``Limits``.
package enum MemoryVerification {
    /// The bounds of one verification.
    package struct Limits: Sendable, Equatable {
        /// Cited paths looked up per entry; the others are only counted.
        package var maximumPathsPerEntry: Int
        /// Flagged entries the summary lists; the others are only counted.
        package var maximumListedEntries: Int
        /// Pairs of each list; the others are only counted.
        package var maximumPairs: Int
        /// Characters of an evidence line, past which it is cut with `…`.
        package var maximumEvidenceLength: Int
        /// Time the lookups of one verification share: the entries left when
        /// it runs out are reported as not checked.
        package var fileSystemBudget: Duration

        package static let `default` = Limits()

        package init(
            maximumPathsPerEntry: Int = 30,
            maximumListedEntries: Int = 50,
            maximumPairs: Int = 20,
            maximumEvidenceLength: Int = 200,
            fileSystemBudget: Duration = .seconds(5)
        ) {
            self.maximumPathsPerEntry = max(maximumPathsPerEntry, 0)
            self.maximumListedEntries = max(maximumListedEntries, 0)
            self.maximumPairs = max(maximumPairs, 0)
            self.maximumEvidenceLength = max(maximumEvidenceLength, 1)
            self.fileSystemBudget = max(fileSystemBudget, .zero)
        }
    }

    package enum Outcome: Sendable, Equatable {
        /// `/memory verify`.
        case summary(Summary)
        /// `/memory verify <id>`.
        case entry(Entry)
        /// No visible active entry has the id: unknown, archived and another
        /// profile's entries are not told apart.
        case notFound
        /// The Assistant's global graph, tied to no checkout, is not opened.
        case globalGraphNotVerified
    }

    package enum Kind: String, Sendable, Equatable {
        case decision, observation, ordinary
    }

    package struct Reference: Sendable, Equatable {
        package let id: UUID
        /// ``MemoryEntry/title``, the entry's own text: a view makes it safe.
        package let title: String
    }

    /// A line of an entry given as evidence: 1-based, whitespace collapsed,
    /// without a leading list marker, cut at ``Limits/maximumEvidenceLength``.
    package struct Line: Sendable, Equatable {
        package let number: Int
        package let text: String
    }

    package struct ChangedFile: Sendable, Equatable {
        /// Relative to the workspace root.
        package let path: String
        package let modifiedAt: Date
    }

    /// The cited paths of one entry, relative to the workspace root.
    package struct Sources: Sendable, Equatable {
        package enum Status: Sendable, Equatable {
            /// The budget ran out or the call was cancelled first: nothing was
            /// looked up and nothing is claimed.
            case notChecked
            /// Nothing cited could be looked up.
            case noCheckableSource
            /// Everything looked up is there and no regular file changed since.
            case noSignal
            /// Something is missing or a regular file changed since.
            case signals
        }

        package let status: Status
        /// The last change of the entry, which the files are compared with.
        package let comparedWith: Date
        package let missing: [String]
        /// Regular files modified after ``comparedWith``.
        package let changed: [ChangedFile]
        /// Regular files not modified after ``comparedWith``.
        package let unchanged: [String]
        /// There, but not regular files (directories): not compared.
        package let otherItems: [String]
        /// Not looked up: a symbolic link on the way (never followed) or a
        /// directory that cannot be read.
        package let excluded: [String]
        /// Cited beyond ``Limits/maximumPathsPerEntry``.
        package let uncheckedPathCount: Int

        init(
            comparedWith: Date,
            missing: [String] = [],
            changed: [ChangedFile] = [],
            unchanged: [String] = [],
            otherItems: [String] = [],
            excluded: [String] = [],
            uncheckedPathCount: Int = 0,
            checked: Bool = true
        ) {
            self.comparedWith = comparedWith
            self.missing = missing
            self.changed = changed
            self.unchanged = unchanged
            self.otherItems = otherItems
            self.excluded = excluded
            self.uncheckedPathCount = uncheckedPathCount
            if !checked {
                status = .notChecked
            } else if !missing.isEmpty || !changed.isEmpty {
                status = .signals
            } else if !unchanged.isEmpty || !otherItems.isEmpty {
                status = .noSignal
            } else {
                status = .noCheckableSource
            }
        }
    }

    package struct Entry: Sendable, Equatable {
        package let reference: Reference
        package let kind: Kind
        /// ``MemoryWorkState/lastModified(of:)``.
        package let lastModified: Date
        package let sources: Sources
        /// Detail only: entries to consolidate with this one (always `first`).
        package let consolidation: [Pair]
        /// Detail only: entries in possible conflict with this one (`first`).
        package let conflicts: [Pair]
        /// Pairs beyond ``Limits/maximumPairs`` in either list.
        package let omittedPairCount: Int
    }

    package struct Pair: Sendable, Equatable {
        package let first: Reference
        package let second: Reference
        package let reason: Reason
    }

    package enum Reason: Sendable, Equatable {
        /// An explicit `supersedes` edge; `superseding` replaces the other.
        case supersedes(superseding: UUID)
        /// The same title of three words or more, ignoring case and punctuation.
        case sameTitle
        /// The lexical rule of `memory.write`: the second entry reaches this
        /// share of the first entry's own BM25 score for its content.
        case lexicalOverlap(Double)
        /// An explicit `contradicts` edge.
        case contradicts
        /// A line of each entry, identical but for one opposite boolean value.
        case oppositeValues(first: Line, second: Line)
    }

    package struct Summary: Sendable, Equatable {
        /// Visible active entries: the four status counts add up to it.
        package let entryCount: Int
        package let decisionCount: Int
        package let observationCount: Int
        package let signalEntryCount: Int
        /// Entries with a missing path (among the signals).
        package let missingSourceEntryCount: Int
        /// Entries with a changed regular file (among the signals).
        package let changedSourceEntryCount: Int
        package let noSignalEntryCount: Int
        package let noCheckableSourceEntryCount: Int
        package let notCheckedEntryCount: Int
        /// Entries with signals, newest first, at most
        /// ``Limits/maximumListedEntries``.
        package let flaggedEntries: [Entry]
        /// Newer entry first.
        package let consolidation: [Pair]
        package let omittedConsolidationCount: Int
        /// Newer entry first.
        package let conflicts: [Pair]
        package let omittedConflictCount: Int
        package let limits: Limits
    }
}

// MARK: - Summary and detail

extension MemoryVerification {
    /// `/memory verify` on `graph`, a snapshot restricted to the caller's
    /// entries (``MemoryGraph/restricted(to:)``) of the graph of
    /// `workspaceRoot`. Linear in the entries, their lines and their edges.
    static func summary(
        of graph: MemoryGraph,
        workspaceRoot: URL,
        limits: Limits = .default,
        fileManager: FileManager = .default
    ) -> Summary {
        let subjects = subjects(of: graph)
        let positions = positions(of: subjects)
        let root = MemoryCitedPaths.Root(workspaceRoot, fileManager: fileManager)
        let deadline = ContinuousClock.now.advanced(by: limits.fileSystemBudget)
        var statusCounts: [Sources.Status: Int] = [:]
        var missingCount = 0
        var changedCount = 0
        var flagged: [Entry] = []
        for subject in subjects {
            let sources = sources(of: subject, root: root, deadline: deadline, limits: limits, fileManager: fileManager)
            statusCounts[sources.status, default: 0] += 1
            guard sources.status == .signals else { continue }
            missingCount += sources.missing.isEmpty ? 0 : 1
            changedCount += sources.changed.isEmpty ? 0 : 1
            if flagged.count < limits.maximumListedEntries {
                flagged.append(subject.entry(sources: sources))
            }
        }

        // Possible conflicts: explicit edges, then opposite values.
        var conflictKeys = Set<PairKey>()
        var conflicts: [Pair] = []
        func addConflict(_ first: Int, _ second: Int, _ reason: Reason) {
            guard first != second, conflictKeys.insert(PairKey(subjects[first].id, subjects[second].id)).inserted else { return }
            conflicts.append(pair(subjects, first, second, reason))
        }
        for (position, subject) in subjects.enumerated() {
            for other in linked(from: subject.id, .contradicts, in: graph, positions: positions) {
                addConflict(position, other, .contradicts)
            }
        }
        // Per key, the newest holder of each value is paired with every holder
        // of the other: linear in the assertions. Keys in order of appearance.
        let assertions = subjects.map {
            valueAssertions(in: $0.entry.content, maximumEvidenceLength: limits.maximumEvidenceLength)
        }
        var keys: [String] = []
        var holders: [String: [(position: Int, assertion: ValueAssertion)]] = [:]
        for (position, own) in assertions.enumerated() {
            for assertion in own {
                if holders[assertion.key] == nil { keys.append(assertion.key) }
                holders[assertion.key, default: []].append((position, assertion))
            }
        }
        for key in keys {
            let members = holders[key] ?? []
            guard let positive = members.first(where: { $0.assertion.positive }),
                  let negative = members.first(where: { !$0.assertion.positive }) else { continue }
            for member in members {
                let partner = member.assertion.positive ? negative : positive
                addConflict(
                    member.position,
                    partner.position,
                    .oppositeValues(first: member.assertion.line, second: partner.assertion.line)
                )
            }
        }

        // Consolidation on explicit evidence, never for two entries in
        // possible conflict, listed or not (the pairing above lists one
        // partner per holder).
        var consolidationKeys = Set<PairKey>()
        var consolidation: [Pair] = []
        func addConsolidation(_ first: Int, _ second: Int, _ reason: Reason) {
            let key = PairKey(subjects[first].id, subjects[second].id)
            guard first != second, !conflictKeys.contains(key),
                  !assertions[first].contains(where: { mine in
                      assertions[second].contains { $0.key == mine.key && $0.positive != mine.positive }
                  }),
                  consolidationKeys.insert(key).inserted else { return }
            consolidation.append(pair(subjects, first, second, reason))
        }
        var newestByTitle: [String: Int] = [:]
        for (position, subject) in subjects.enumerated() {
            for other in linked(from: subject.id, .supersedes, in: graph, positions: positions) {
                addConsolidation(position, other, .supersedes(superseding: subject.reference.id))
            }
            if let title = titleKey(of: subject.entry) {
                if let newest = newestByTitle[title] {
                    addConsolidation(newest, position, .sameTitle)
                } else {
                    newestByTitle[title] = position
                }
            }
        }

        return Summary(
            entryCount: subjects.count,
            decisionCount: subjects.count(where: { $0.kind == .decision }),
            observationCount: subjects.count(where: { $0.kind == .observation }),
            signalEntryCount: statusCounts[.signals, default: 0],
            missingSourceEntryCount: missingCount,
            changedSourceEntryCount: changedCount,
            noSignalEntryCount: statusCounts[.noSignal, default: 0],
            noCheckableSourceEntryCount: statusCounts[.noCheckableSource, default: 0],
            notCheckedEntryCount: statusCounts[.notChecked, default: 0],
            flaggedEntries: flagged,
            consolidation: Array(consolidation.prefix(limits.maximumPairs)),
            omittedConsolidationCount: max(consolidation.count - limits.maximumPairs, 0),
            conflicts: Array(conflicts.prefix(limits.maximumPairs)),
            omittedConflictCount: max(conflicts.count - limits.maximumPairs, 0),
            limits: limits
        )
    }

    /// `/memory verify <id>` on `graph` (as ``summary(of:workspaceRoot:limits:fileManager:)``);
    /// `nil` when no visible active entry has `id`, a validated identifier.
    static func entry(
        id: String,
        in graph: MemoryGraph,
        workspaceRoot: URL,
        limits: Limits = .default,
        fileManager: FileManager = .default
    ) -> Entry? {
        let subjects = subjects(of: graph)
        guard let position = subjects.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let subject = subjects[position]
        let positions = positions(of: subjects)
        let sources = sources(
            of: subject,
            root: MemoryCitedPaths.Root(workspaceRoot, fileManager: fileManager),
            deadline: ContinuousClock.now.advanced(by: limits.fileSystemBudget),
            limits: limits,
            fileManager: fileManager
        )

        // One pair per other entry: conflicts first, then consolidation.
        var partners: Set<Int> = [position]
        var conflicts: [Pair] = []
        var consolidation: [Pair] = []
        func add(_ other: Int, _ reason: Reason, to list: inout [Pair]) {
            guard partners.insert(other).inserted else { return }
            list.append(Pair(first: subject.reference, second: subjects[other].reference, reason: reason))
        }
        for other in linked(from: id, .contradicts, in: graph, positions: positions)
            + linked(to: id, .contradicts, in: graph, positions: positions) {
            add(other, .contradicts, to: &conflicts)
        }
        let own = Dictionary(
            grouping: valueAssertions(in: subject.entry.content, maximumEvidenceLength: limits.maximumEvidenceLength),
            by: \.key
        )
        if !own.isEmpty {
            for (other, candidate) in subjects.enumerated() where !partners.contains(other) {
                for assertion in valueAssertions(in: candidate.entry.content, maximumEvidenceLength: limits.maximumEvidenceLength) {
                    if let match = own[assertion.key]?.first(where: { $0.positive != assertion.positive }) {
                        add(other, .oppositeValues(first: match.line, second: assertion.line), to: &conflicts)
                        break
                    }
                }
            }
        }
        for other in linked(from: id, .supersedes, in: graph, positions: positions) {
            add(other, .supersedes(superseding: subject.reference.id), to: &consolidation)
        }
        for other in linked(to: id, .supersedes, in: graph, positions: positions) {
            add(other, .supersedes(superseding: subjects[other].reference.id), to: &consolidation)
        }
        if let title = titleKey(of: subject.entry) {
            for (other, candidate) in subjects.enumerated() where titleKey(of: candidate.entry) == title {
                add(other, .sameTitle, to: &consolidation)
            }
        }
        for similar in MemoryGraphStore.lexicallySimilarActiveEntries(
            to: subject.graphEntry,
            in: graph,
            threshold: MemoryGraphStore.similarityThreshold,
            limit: MemoryGraphStore.similarityLimit
        ) {
            if let other = positions[similar.entry.id] {
                add(other, .lexicalOverlap(Double(similar.similarity)), to: &consolidation)
            }
        }

        return subject.entry(
            sources: sources,
            consolidation: Array(consolidation.prefix(limits.maximumPairs)),
            conflicts: Array(conflicts.prefix(limits.maximumPairs)),
            omittedPairCount: max(conflicts.count - limits.maximumPairs, 0)
                + max(consolidation.count - limits.maximumPairs, 0)
        )
    }

    /// `decision`/`decisione` make a decision, `observation`/`osservazione` an
    /// observation (whole tags, ignoring case and surrounding whitespace); with
    /// both or neither the entry is ordinary. The content is never read.
    static func kind(ofTags tags: [String]) -> Kind {
        let names = Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        switch (!names.isDisjoint(with: ["decision", "decisione"]), !names.isDisjoint(with: ["observation", "osservazione"])) {
        case (true, false): return .decision
        case (false, true): return .observation
        default: return .ordinary
        }
    }

    /// The title of `entry` as compared: its words, lowercased; `nil` under
    /// three words.
    static func titleKey(of entry: MemoryEntry) -> String? {
        let words = (MemoryEntryMetadata.titleLine(of: entry.content) ?? "")
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
        return words.count >= 3 ? words.joined(separator: " ") : nil
    }
}

// MARK: - Entries and pairs

extension MemoryVerification {
    /// A visible active entry.
    private struct Subject {
        let graphEntry: GraphEntry
        let entry: MemoryEntry
        let reference: Reference
        let kind: Kind
        let lastModified: Date

        var id: String { graphEntry.id }

        init(_ graphEntry: GraphEntry) {
            self.graphEntry = graphEntry
            entry = MemoryEntry(graphEntry)
            reference = Reference(id: entry.id, title: entry.title)
            kind = MemoryVerification.kind(ofTags: graphEntry.tags)
            lastModified = MemoryWorkState.lastModified(of: entry)
        }

        func entry(sources: Sources, consolidation: [Pair] = [], conflicts: [Pair] = [], omittedPairCount: Int = 0) -> Entry {
            Entry(
                reference: reference,
                kind: kind,
                lastModified: lastModified,
                sources: sources,
                consolidation: consolidation,
                conflicts: conflicts,
                omittedPairCount: omittedPairCount
            )
        }
    }

    /// The active entries of `graph`, newest first (journal order).
    private static func subjects(of graph: MemoryGraph) -> [Subject] {
        MemoryGraphStore.ordered(graph.memories.values.filter(\.active)).map(Subject.init)
    }

    private static func positions(of subjects: [Subject]) -> [String: Int] {
        Dictionary(subjects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// An unordered pair of entry ids.
    private struct PairKey: Hashable {
        let low: String
        let high: String

        init(_ first: String, _ second: String) {
            (low, high) = first < second ? (first, second) : (second, first)
        }
    }

    /// The pair of two subjects, the newer first; the lines of
    /// `oppositeValues` follow the entries.
    private static func pair(_ subjects: [Subject], _ first: Int, _ second: Int, _ reason: Reason) -> Pair {
        guard first > second else {
            return Pair(first: subjects[first].reference, second: subjects[second].reference, reason: reason)
        }
        var reason = reason
        if case .oppositeValues(let firstLine, let secondLine) = reason {
            reason = .oppositeValues(first: secondLine, second: firstLine)
        }
        return Pair(first: subjects[second].reference, second: subjects[first].reference, reason: reason)
    }

    /// Subjects an edge of `kind` from `id` reaches.
    private static func linked(from id: String, _ kind: EdgeKind, in graph: MemoryGraph, positions: [String: Int]) -> [Int] {
        (graph.edges[id] ?? []).compactMap { $0.kind == kind ? positions[$0.target] : nil }
    }

    /// Subjects with an edge of `kind` to `id`; an entry outside the snapshot's
    /// scope is no subject, so its edges never count.
    private static func linked(to id: String, _ kind: EdgeKind, in graph: MemoryGraph, positions: [String: Int]) -> [Int] {
        (graph.reverseEdges[id] ?? []).compactMap { source in
            graph.edges[source]?.contains { $0.target == id && $0.kind == kind } == true ? positions[source] : nil
        }
    }
}

// MARK: - Opposite values

extension MemoryVerification {
    /// A line that asserts one boolean value.
    struct ValueAssertion: Equatable {
        /// The lowercased line with the value replaced by its family.
        let key: String
        let positive: Bool
        let line: Line
    }

    /// Families of opposite values; `yes`/`no` are answers more often than
    /// values and are left out.
    private static let booleanValues: [String: (family: Int, positive: Bool)] = [
        "true": (0, true), "false": (0, false),
        "enabled": (1, true), "disabled": (1, false),
        "on": (2, true), "off": (2, false),
    ]

    /// One assertion per recognized value on a line, compared with whitespace
    /// collapsed, without a leading `-`, `*` or `+` marker and ignoring case,
    /// when the rest of the line is significant: twelve letters at least, or a
    /// code-like key (``hasCodeLikeKey(before:)``). `Enabled: true` asserts
    /// nothing; `cache.enabled=true` and `publishesState: false` do.
    static func valueAssertions(in content: String, maximumEvidenceLength: Int) -> [ValueAssertion] {
        var assertions: [ValueAssertion] = []
        for (offset, rawLine) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let marker = line.first, "-*+".contains(marker), line.dropFirst().first == " " {
                line.removeFirst(2)
            }
            var index = line.startIndex
            while index < line.endIndex {
                guard isWordCharacter(line[index]) else {
                    index = line.index(after: index)
                    continue
                }
                let start = index
                while index < line.endIndex, isWordCharacter(line[index]) {
                    index = line.index(after: index)
                }
                guard let value = booleanValues[line[start..<index].lowercased()] else { continue }
                let prefix = line[..<start]
                let suffix = line[index...]
                guard prefix.count(where: \.isLetter) + suffix.count(where: \.isLetter) >= 12
                    || hasCodeLikeKey(before: prefix) else { continue }
                let text = line.count > maximumEvidenceLength
                    ? String(line.prefix(maximumEvidenceLength - 1)) + "…"
                    : line
                assertions.append(ValueAssertion(
                    key: "\(prefix)\u{1}\(value.family)\u{1}\(suffix)".lowercased(),
                    positive: value.positive,
                    line: Line(number: offset + 1, text: text)
                ))
            }
        }
        return assertions
    }

    /// Whether the text before a value ends with `key=`, `key:` or `key = `
    /// (a backtick may open the value) and the key has a `.`, `_`, `-`, a
    /// digit or a camel-case hump.
    static func hasCodeLikeKey(before prefix: Substring) -> Bool {
        var text = prefix
        while let last = text.last, last.isWhitespace || last == "`" {
            text.removeLast()
        }
        guard let separator = text.popLast(), separator == ":" || separator == "=" else {
            return false
        }
        while text.last?.isWhitespace == true {
            text.removeLast()
        }
        let key = Array(text.reversed().prefix { $0.isLetter || $0.isNumber || "_.-".contains($0) }.reversed())
        let hasHump = zip(key, key.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        return key.contains(where: \.isLetter) && (hasHump || key.contains { $0.isNumber || "_.-".contains($0) })
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

// MARK: - Sources

extension MemoryVerification {
    /// What a cited path is, looked up without following any link.
    enum Location: Equatable {
        /// Not there: its directory lists, without the name. `siblings` are
        /// the names of that directory when it holds the last component, so
        /// the prose rule of ``MemoryCitedPaths`` can be applied.
        case missing(siblings: [String])
        case regularFile(modifiedAt: Date)
        /// There, but not a regular file, or without a date.
        case otherItem
        /// A symbolic link on the way, or a directory that cannot be read.
        case excluded
    }

    /// Where `relativePath` leads under `rootPath`: each component is asked
    /// with `attributesOfItem`, which does not follow a link, and the walk
    /// stops at the first link. When a component cannot be asked, the path is
    /// missing only if its directory lists without the name; otherwise
    /// (permissions) it is excluded, never reported missing.
    static func location(
        ofRelativePath relativePath: String,
        rootPath: String,
        fileManager: FileManager = .default
    ) -> Location {
        let components = relativePath.split(separator: "/").map(String.init)
        var path = rootPath
        for (index, name) in components.enumerated() {
            let directory = path
            path = (directory.hasSuffix("/") ? directory : directory + "/") + name
            let isLast = index == components.count - 1
            guard let attributes = try? fileManager.attributesOfItem(atPath: path) else {
                guard let names = try? fileManager.contentsOfDirectory(atPath: directory), !names.contains(name) else {
                    return .excluded
                }
                return .missing(siblings: isLast ? names : [])
            }
            switch attributes[.type] as? FileAttributeType {
            case .typeSymbolicLink?:
                return .excluded
            case .typeDirectory?:
                continue
            case .typeRegular? where isLast:
                return (attributes[.modificationDate] as? Date).map { .regularFile(modifiedAt: $0) } ?? .otherItem
            default:
                // A file cannot hold the rest of a path.
                return isLast ? .otherItem : .missing(siblings: [])
            }
        }
        return .otherItem
    }

    /// The sources of `subject`, or not checked once `deadline` has passed.
    private static func sources(
        of subject: Subject,
        root: MemoryCitedPaths.Root,
        deadline: ContinuousClock.Instant,
        limits: Limits,
        fileManager: FileManager
    ) -> Sources {
        guard ContinuousClock.now < deadline, !Task.isCancelled else {
            return Sources(comparedWith: subject.lastModified, checked: false)
        }
        let cited = MemoryCitedPaths.cited(in: subject.entry.content, root: root)
        var missing: [String] = []
        var changed: [ChangedFile] = []
        var unchanged: [String] = []
        var otherItems: [String] = []
        var excluded: [String] = []
        for path in cited.prefix(limits.maximumPathsPerEntry) {
            switch location(ofRelativePath: path, rootPath: root.path, fileManager: fileManager) {
            case .missing(let siblings):
                let name = String(path.split(separator: "/").last ?? "")
                if !MemoryCitedPaths.isNamedLike(name, oneOf: root.entries)
                    && !MemoryCitedPaths.isNamedLike(name, oneOf: siblings) {
                    missing.append(path)
                }
            case .regularFile(let modifiedAt) where modifiedAt > subject.lastModified:
                changed.append(ChangedFile(path: path, modifiedAt: modifiedAt))
            case .regularFile:
                unchanged.append(path)
            case .otherItem:
                otherItems.append(path)
            case .excluded:
                excluded.append(path)
            }
        }
        return Sources(
            comparedWith: subject.lastModified,
            missing: missing,
            changed: changed,
            unchanged: unchanged,
            otherItems: otherItems,
            excluded: excluded,
            uncheckedPathCount: max(cited.count - limits.maximumPathsPerEntry, 0)
        )
    }
}

extension MemoryGraphStore {
    /// One coherent read-only snapshot restricted to `visibility`, as
    /// `memory.read` takes it: nothing persisted, no recall maintenance.
    func verificationSnapshot(visibility: MemoryAuthorScope) async throws -> MemoryGraph {
        try await engine.freshSnapshotForReadOnly().restricted(to: visibility)
    }
}
