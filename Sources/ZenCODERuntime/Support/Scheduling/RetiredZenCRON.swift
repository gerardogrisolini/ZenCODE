//
//  RetiredZenCRON.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

import Foundation

/// ZenCRON, the program cron started for scheduled prompts before it started
/// `zen` itself. `zen --setup` built it and installed it in the support
/// directory. This version neither builds nor needs it: it only has the crontab
/// lines that run it run `zen`, and offers to delete what it left.
package enum RetiredZenCRON {
    static let binDirectoryName = "bin"
    static let workingDirectoryName = "zencron"

    /// The program, and the directory it was built in.
    package static func files(supportDirectory: URL) -> [URL] {
        [
            supportDirectory
                .appendingPathComponent(binDirectoryName, isDirectory: true)
                .appendingPathComponent("ZenCRON", isDirectory: false),
            supportDirectory.appendingPathComponent(workingDirectoryName, isDirectory: true)
        ]
    }

    /// Whether a job of `/cron add` runs ZenCRON, in whatever support directory.
    static func isExecutable(_ path: String) -> Bool {
        path.hasPrefix("/") && path.hasSuffix("/\(binDirectoryName)/ZenCRON")
    }

    /// Why its files must stay, or `nil` when no line of the crontab runs it. In
    /// doubt they stay: a line of the user that only names ZenCRON is enough.
    package static func reasonToKeepFiles(crontab client: any CrontabClient) -> String? {
        let text: String
        do {
            text = try client.readCrontab()
        } catch ZenCrontabError.crontabUnavailable {
            return nil
        } catch {
            return "a line of your crontab may still run it: \(error.localizedDescription)"
        }
        let isNamed = commands(in: text).contains { command in
            !command.drop(while: \.isWhitespace).hasPrefix("#")
                && command.range(of: "zencron", options: .caseInsensitive) != nil
        }
        return isNamed
            ? "a line of your crontab still names it; `/cron` converts the scheduled prompts, "
                + "the lines you wrote are yours to change with `crontab -e`."
            : nil
    }

    /// The lines of a crontab, without the prompts of ZenCODE jobs, which may
    /// name anything.
    private static func commands(in text: String) -> [String] {
        guard let document = try? ZenCrontabDocument.parse(text) else {
            return text.components(separatedBy: "\n")
        }
        return document.foreignLines + (document.block?.items ?? []).map { item in
            switch item {
            case let .entry(entry): entry.job?.executable ?? entry.cronLine
            case let .unrecognized(line): line
            }
        }
    }
}

extension ZenCrontabDocument {
    /// The crontab of the user, whose scheduled prompts no longer run ZenCRON:
    /// the lines that did are converted, and saved, first. `notice` tells the
    /// user about it, and is `nil` when there was none.
    ///
    /// When the crontab cannot be written the document is the one it holds: its
    /// lines keep working for as long as ZenCRON is there.
    package static func readConvertingZenCRON(
        from client: any CrontabClient
    ) throws -> (document: ZenCrontabDocument, notice: String?) {
        let text = try client.readCrontab()
        let document = try parse(text)
        let conversion = try replacingZenCRON(in: text)
        let count = conversion.count
        guard count > 0 else { return (document, nil) }
        let prompts = count == 1 ? "1 scheduled prompt" : "\(count) scheduled prompts"
        do {
            try client.writeCrontab(conversion.text)
        } catch {
            let run = count == 1 ? "runs" : "run"
            return (document, "\(prompts) still \(run) ZenCRON, because the crontab could not be changed: \(error.localizedDescription)")
        }
        var notice = "Converted \(prompts): cron now starts zen itself, and ZenCRON is no longer needed."
        #if os(macOS)
        notice += " macOS asks for the privacy permissions once more, for zen."
        #endif
        return (try parse(conversion.text), notice)
    }

    /// `text` whose entries that ran ZenCRON run the `zen` of the `PATH` of the
    /// block, which is the one ZenCRON started, and how many they were.
    ///
    /// The lines change where they are, and only in their executable: every
    /// other byte stays. A ``render()`` would move the block after the lines
    /// that follow it, which would lose its `PATH` and `MAILTO`. An entry in a
    /// shape that `/cron add` does not write is left alone, and so is everything
    /// outside the block.
    private static func replacingZenCRON(in text: String) throws -> (text: String, count: Int) {
        let entries = (try parse(text).block?.items ?? []).compactMap { item -> ZenCronEntry? in
            guard case let .entry(entry) = item else { return nil }
            return entry
        }
        // On scalars, like the parser: "\r\n" is a single `Character`.
        var lines = text.unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
        var count = 0
        if let begin = lines.firstIndex(of: beginMarker),
           let end = lines[begin...].firstIndex(of: endMarker) {
            // An entry is a marker line and the cron line under it.
            for index in stride(from: begin + 2, to: end, by: 1) {
                let entry = entries.first { $0.markerLine == lines[index - 1] && $0.cronLine == lines[index] }
                guard let line = entry?.cronLineRunningZen() else { continue }
                lines[index] = line
                count += 1
            }
        }
        return (lines.joined(separator: "\n"), count)
    }
}

private extension ZenCronEntry {
    /// The cron line with `zen` in place of ZenCRON, or `nil` when the entry
    /// does not run it.
    func cronLineRunningZen() -> String? {
        guard var job, RetiredZenCRON.isExecutable(job.executable),
              // What is written back is the line as it was, but for the
              // executable: the schedule and the spaces around it are not touched.
              ZenCronJobCommand.cronEscape(job.encode()) == cronCommand,
              let range = cronLine.range(of: cronCommand, options: [.backwards, .literal]) else {
            return nil
        }
        job.executable = ZenCronJobCommand.zenExecutable
        return cronLine.replacingCharacters(in: range, with: ZenCronJobCommand.cronEscape(job.encode()))
    }
}
