//
//  MemoryTurnCoordinator+Budget.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension MemoryTurnCoordinator {
    /// The pointer line `- [id: <UUID>] <title>` for one omitted unit, or
    /// `nil` when the unit is not a bullet with a readable id (it stays in the
    /// count only). The id is the one of the `- [id: …]` prefix of the first
    /// line. The title is the line ``MemoryEntryMetadata/titleLine(of:)`` picks
    /// from the rest of the first line and the continuation lines (their
    /// `Summary:`, otherwise the first line that is not a `Timestamp:` or
    /// `Updated:` annotation), on one line, with the runs of whitespace
    /// reduced to one space and cut to ``maximumPointerTitleCharacters`` with a
    /// closing `…`. An entry without such a line is listed by its id alone.
    ///
    /// The unit comes from text that ``containerSafe(_:)`` already went
    /// through, and the title is only a reduced and cut part of it (a run of
    /// whitespace becomes one space, never nothing), so it cannot form a
    /// delimiter the escaping had removed.
    static func omittedEntryPointer(for unit: String) -> String? {
        let lines = unit.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, first.hasPrefix(bulletIDPrefix) else {
            return nil
        }
        let afterPrefix = first.dropFirst(bulletIDPrefix.count)
        guard let close = afterPrefix.firstIndex(of: "]") else {
            return nil
        }
        let id = afterPrefix[..<close].trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, !id.contains(where: \.isWhitespace) else {
            return nil
        }

        var contentLines = [afterPrefix[afterPrefix.index(after: close)...]]
        contentLines.append(contentsOf: lines.dropFirst())
        guard let line = MemoryEntryMetadata.titleLine(of: contentLines.joined(separator: "\n")) else {
            return "- [id: \(id)]"
        }
        let title = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard title.count > maximumPointerTitleCharacters else {
            return title.isEmpty ? "- [id: \(id)]" : "- [id: \(id)] \(title)"
        }
        let cut = String(title.prefix(maximumPointerTitleCharacters - 1))
            .trimmingCharacters(in: .whitespaces)
        return "- [id: \(id)] \(cut)…"
    }

    /// Neutralizes only project-memory delimiters inside recalled content. Code
    /// and ordinary angle brackets remain untouched.
    static func containerSafe(_ text: String) -> String {
        text
            .replacingOccurrences(
                of: "</project-memory",
                with: "&lt;/project-memory",
                options: [.caseInsensitive]
            )
            .replacingOccurrences(
                of: "<project-memory",
                with: "&lt;project-memory",
                options: [.caseInsensitive]
            )
    }

    /// Truncates `text` to `characters`, keeping whole entries in ranking
    /// order. An entry is a bullet (a line starting with `- `) together with
    /// its continuation lines, so a multi-line journal entry is never cut
    /// between its `Summary`, `State` and `Next`; lines outside bullets, such
    /// as the heading, are units of their own. Entries that do not fit are
    /// counted in the notice. When not even the first entry fits, it is
    /// clipped rather than dropped so a nonempty relevant result is still
    /// useful.
    ///
    /// When at least one whole entry fits, the notice is followed by one
    /// pointer line (id and title, see ``omittedEntryPointer(for:)``) for each
    /// of the first ``maximumOmittedEntryPointers`` omitted entries whose id is
    /// readable, so the model can load them with `memory.get`. The pointers are
    /// constant overhead, like the notice: they never take room from the whole
    /// entries kept.
    static func budgeted(_ text: String, characters: Int) -> String {
        budgetedDelivery(text, characters: characters).text
    }

    /// ``budgeted(_:characters:)`` with the number of entries whose own text is
    /// in the result, always the first ones of `text`: the whole entries kept,
    /// or the clipped first one when some of its content is left. The entries
    /// the notice only points to are not among them.
    static func budgetedDelivery(
        _ text: String,
        characters: Int
    ) -> (text: String, deliveredEntryCount: Int) {
        let budget = max(characters, 0)
        let units = entryUnits(of: text)
        guard text.count > budget else {
            return (text, units.count(where: isEntryUnit))
        }
        var kept: [String] = []
        var used = 0
        var omittedUnits: ArraySlice<String> = []
        for (index, unit) in units.enumerated() {
            let cost = unit.count + (kept.isEmpty ? 0 : 1)
            guard used + cost <= budget else {
                omittedUnits = units[index...]
                break
            }
            kept.append(unit)
            used += cost
        }

        let keptEntryCount = kept.count(where: isEntryUnit)
        if keptEntryCount > 0 {
            // At least one whole entry fits; the rest are reported by count,
            // and the first ones by a pointer.
            var pointers: [String] = []
            for unit in omittedUnits {
                guard pointers.count < maximumOmittedEntryPointers else {
                    break
                }
                if let pointer = omittedEntryPointer(for: unit) {
                    pointers.append(pointer)
                }
            }
            let notice = omittedEntriesNotice(count: omittedUnits.count, pointers: pointers)
            return ("\(kept.joined(separator: "\n"))\n\(notice)", keptEntryCount)
        }
        // Nothing but non-entry lines fit (or nothing at all): clip the text
        // itself to the budget so the strongest match is still delivered.
        let head = String(text.prefix(budget))
        guard let head = head.nilIfBlank else {
            return ("", 0)
        }
        // The cut falls inside the first entry at the latest.
        let carriesEntryText = entryUnits(of: head).last.map(hasEntryContent) ?? false
        return ("\(head)\n\(truncationNotice)", carriesEntryText ? 1 : 0)
    }

    private static func isEntryUnit(_ unit: String) -> Bool {
        unit.hasPrefix("- ")
    }

    /// Whether a unit, possibly cut short, is an entry with some of its content
    /// after the `[id: …]` label.
    private static func hasEntryContent(_ unit: String) -> Bool {
        guard isEntryUnit(unit) else {
            return false
        }
        var content = unit.dropFirst(2)
        if content.hasPrefix("[") {
            guard let close = content.firstIndex(of: "]") else {
                return false
            }
            content = content[content.index(after: close)...]
        }
        return content.contains { !$0.isWhitespace }
    }

    /// Splits formatted recall text into budget units: each bullet with its
    /// continuation lines, and every other line on its own.
    static func entryUnits(of text: String) -> [String] {
        var units: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("- ") || units.isEmpty || !(units.last?.hasPrefix("- ") ?? false) {
                units.append(String(line))
            } else {
                units[units.count - 1] += "\n" + line
            }
        }
        return units
    }
}
