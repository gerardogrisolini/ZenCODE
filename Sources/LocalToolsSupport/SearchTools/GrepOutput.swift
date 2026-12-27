//
//  GrepOutput.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import FeatureKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The output of `grep --null`, where a zero byte ends the path of every line,
/// written as grep writes it without the option and without the lines of the
/// protected files met by a recursive search.
///
/// grep can exclude a file by name only, which would also skip the `settings.json`
/// of a project. Nothing of what is left tells that a protected file matched:
/// neither a `--` between groups nor the exit status.
///
/// The files whose name does not match `fileNameGlob` are hidden the same way: the
/// `--include` of BSD grep also compares the whole path, where `*Tests*.swift`
/// matches every Swift file under a `Tests` folder.
struct GrepOutput {
    let result: FeatureProcessResult
    let lineCount: Int
    let hidesLines: Bool

    /// `listsFilesOnly` is for the output of `-l`: a path per line, and no zero byte.
    init(
        _ result: FeatureProcessResult,
        listsFilesOnly: Bool,
        protectedFiles: LocalProtectedFiles?,
        fileNameGlob: String? = nil
    ) {
        func isExcluded(_ path: String) -> Bool {
            if let fileNameGlob, fnmatch(fileNameGlob, URL(fileURLWithPath: path).lastPathComponent, 0) != 0 {
                return true
            }
            return protectedFiles?.covers(path) == true
        }
        var lines = result.stdoutData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }
        var isHidden: [Data: Bool] = [:]
        var output = Data()
        var lineCount = 0
        var hidesLines = false
        var separatorIsPending = false
        for line in lines {
            if line.elementsEqual("--".utf8), !listsFilesOnly {
                separatorIsPending = true
                continue
            }
            let pathEnd = listsFilesOnly ? line.endIndex : line.firstIndex(of: 0)
            if let pathEnd {
                let path = Data(line[..<pathEnd])
                let hides = isHidden[path] ?? isExcluded(String(decoding: path, as: UTF8.self))
                isHidden[path] = hides
                if hides {
                    hidesLines = true
                    continue
                }
            }
            if separatorIsPending, !output.isEmpty {
                output.append(contentsOf: "--\n".utf8)
                lineCount += 1
            }
            separatorIsPending = false
            if let pathEnd, pathEnd < line.endIndex {
                // `path\0` + `12:match`, or `12-context`: the byte after the number
                // is also the one that follows the path.
                let rest = line[line.index(after: pathEnd)...]
                output.append(line[..<pathEnd])
                output.append(rest.first { !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } ?? UInt8(ascii: ":"))
                output.append(rest)
            } else {
                output.append(line)
            }
            output.append(UInt8(ascii: "\n"))
            lineCount += 1
        }
        self.lineCount = lineCount
        self.hidesLines = hidesLines
        // Only hidden files matched: the status is the one of no match.
        let exitCode = hidesLines && output.isEmpty && result.exitCode == 0
            ? (result.stderrData.isEmpty ? 1 : 2)
            : result.exitCode
        self.result = FeatureProcessResult(
            exitCode: exitCode,
            stdoutData: output,
            stderrData: result.stderrData,
            timedOut: result.timedOut,
            stdoutWasTruncated: result.stdoutWasTruncated,
            stderrWasTruncated: result.stderrWasTruncated
        )
    }
}
