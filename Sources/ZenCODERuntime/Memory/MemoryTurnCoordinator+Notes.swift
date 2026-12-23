//
//  MemoryTurnCoordinator+Notes.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 23/12/26.
//
//  The staleness notes added to the recalled entries before the budget.
//

import Foundation
import ToolCore

extension MemoryTurnCoordinator {
    /// Adds, to every recalled bullet that cites repository paths no longer in
    /// the checkout, an indented continuation line with the neutral note from
    /// ``MemoryCitedPaths/note(forMissing:limit:)``. The note is part of its
    /// bullet, so the budget keeps or drops them together. The paths are
    /// checked against the checkout of the workspace graph's root; the
    /// Assistant's global graph is tied to no checkout and is never annotated.
    /// The heading and every other line are returned as they were.
    static func annotatingMissingPaths(_ raw: String, graphTarget: MemoryGraphTarget) -> String {
        guard case let .workspace(root) = graphTarget else {
            return raw
        }
        return entryUnits(of: raw).map { unit in
            guard unit.hasPrefix("- "),
                  let note = MemoryCitedPaths.note(
                      forMissing: MemoryCitedPaths.missing(
                          in: unit,
                          workspaceRoot: root
                      )
                  ) else {
                return unit
            }
            return appendingContinuation(note, to: unit)
        }
        .joined(separator: "\n")
    }

    /// Adds, to every recalled bullet that describes its work as uncommitted
    /// while Git shows the cited paths clean and committed since the entry was
    /// last changed, an indented continuation line with the neutral note of
    /// ``MemoryWorkState``, after the missing-paths note when the bullet has
    /// one. Git is asked only for the bullets with an explicit marker and an
    /// existing cited path, one after the other, and `budget` bounds all of them:
    /// the bullets left when it ends are returned as they were, and so is every
    /// bullet whose date, taken from its `Updated:` or `Timestamp:` line, cannot
    /// be read. Like the missing-paths note, it is tied to the workspace
    /// graph's checkout; the Assistant's global graph is never annotated.
    static func annotatingWorkState(
        _ raw: String,
        graphTarget: MemoryGraphTarget,
        budget: Duration = MemoryWorkState.recallBudget
    ) async -> String {
        guard case let .workspace(root) = graphTarget,
              MemoryWorkState.describesUncommittedWork(raw) else {
            return raw
        }
        let deadline = ContinuousClock.now.advanced(by: budget)
        var units: [String] = []
        for unit in entryUnits(of: raw) {
            guard unit.hasPrefix("- "),
                  MemoryWorkState.describesUncommittedWork(unit),
                  ContinuousClock.now < deadline,
                  !Task.isCancelled,
                  let lastModified = MemoryWorkState.lastModified(inBullet: unit),
                  let note = await MemoryWorkState.note(
                      forText: unit,
                      lastModified: lastModified,
                      workspaceRoot: root,
                      deadline: deadline
                  ) else {
                units.append(unit)
                continue
            }
            units.append(appendingContinuation(note, to: unit))
        }
        return units.joined(separator: "\n")
    }

    /// Both notes of a recalled block, the missing-paths note first.
    static func annotatingRecalledEntries(
        _ raw: String,
        graphTarget: MemoryGraphTarget
    ) async -> String {
        await annotatingWorkState(
            annotatingMissingPaths(raw, graphTarget: graphTarget),
            graphTarget: graphTarget
        )
    }

    /// `unit` with `note` as one more indented line, after the last non-blank
    /// line, so trailing blank continuation lines (a content ending in a
    /// newline) stay last.
    private static func appendingContinuation(_ note: String, to unit: String) -> String {
        var lines = unit.components(separatedBy: "\n")
        let insertionIndex = (lines.lastIndex { $0.nilIfBlank != nil } ?? lines.count - 1) + 1
        lines.insert("  \(note)", at: insertionIndex)
        return lines.joined(separator: "\n")
    }

    /// The notes of `annotated`, the annotated form of `raw`, on `current`, the
    /// text of the same selection read again later. An entry that did not change
    /// keeps its notes; a changed one goes without, because its notes were about
    /// the text it had. Pure: nothing is checked again.
    static func applyingNotes(of annotated: String, from raw: String, to current: String) -> String {
        guard current != raw else {
            return annotated
        }
        // A note only adds lines to its bullet, so the units correspond.
        let annotatedUnits = Dictionary(
            zip(entryUnits(of: raw), entryUnits(of: annotated)),
            uniquingKeysWith: { first, _ in first }
        )
        return entryUnits(of: current)
            .map { annotatedUnits[$0] ?? $0 }
            .joined(separator: "\n")
    }
}
