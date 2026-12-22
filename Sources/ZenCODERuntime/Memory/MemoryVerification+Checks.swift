//
//  MemoryVerification+Checks.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 20/12/26.
//

import Foundation

// MARK: - Entries and pairs

extension MemoryVerification {
    /// A visible active entry.
    struct Subject {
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
    static func subjects(of graph: MemoryGraph) -> [Subject] {
        MemoryGraphStore.ordered(graph.memories.values.filter(\.active)).map(Subject.init)
    }

    static func positions(of subjects: [Subject]) -> [String: Int] {
        Dictionary(subjects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// An unordered pair of entry ids.
    struct PairKey: Hashable {
        let low: String
        let high: String

        init(_ first: String, _ second: String) {
            (low, high) = first < second ? (first, second) : (second, first)
        }
    }

    /// The pair of two subjects, the newer first; the lines of
    /// `oppositeValues` follow the entries.
    static func pair(_ subjects: [Subject], _ first: Int, _ second: Int, _ reason: Reason) -> Pair {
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
    static func linked(from id: String, _ kind: EdgeKind, in graph: MemoryGraph, positions: [String: Int]) -> [Int] {
        (graph.edges[id] ?? []).compactMap { $0.kind == kind ? positions[$0.target] : nil }
    }

    /// Subjects with an edge of `kind` to `id`; an entry outside the snapshot's
    /// scope is no subject, so its edges never count.
    static func linked(to id: String, _ kind: EdgeKind, in graph: MemoryGraph, positions: [String: Int]) -> [Int] {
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

    static func isWordCharacter(_ character: Character) -> Bool {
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
    static func sources(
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
