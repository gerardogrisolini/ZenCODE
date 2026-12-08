import FeatureKit
import Foundation
import SwiftIndexReader

enum SwiftIndexQuery {
    case definition, references
    // indexstore_symbol_role_t: declaration, definition, reference.
    var roles: UInt64 { self == .definition ? 0b011 : 0b100 }
}

enum SwiftCompilerIndex {
    private typealias Failure = SwiftToolsFeatureError
    static let buildHint = "Build the relevant targets with `swift build --enable-index-store` (or `swift test --enable-index-store` for tests)."

    static func store(for file: URL, override: URL?) throws -> URL {
        var root = file.deletingLastPathComponent()
        if override == nil {
            while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
                let parent = root.deletingLastPathComponent()
                guard root.path != "/", parent.path != root.path else {
                    throw Failure.invalidArgument("No enclosing Swift package. Supply indexStorePath for a custom index store.")
                }
                root = parent
            }
        }
        let store = override ?? root.appendingPathComponent(".build/debug/index/store")
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: store.path, isDirectory: &directory), directory.boolValue else {
            throw Failure.invalidArgument("No compiler index at \(store.path). \(buildHint)")
        }
        return store
    }

    static func library(context: FeatureContext) async throws -> URL {
        struct TargetInfo: Decodable {
            struct Paths: Decodable { let runtimeResourcePath: String }
            let paths: Paths
        }
        let result = try await FeatureProcessRunner.run(executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swiftc", "-print-target-info"], workingDirectory: context.workingDirectory,
            environment: context.environment, timeout: 15)
        guard result.exitCode == 0, let info = try? JSONDecoder().decode(TargetInfo.self, from: result.stdoutData) else {
            throw Failure.invalidArgument("Cannot locate the active Swift toolchain using swiftc -print-target-info. \(result.stderr.prefix(512))")
        }
        #if os(macOS)
        let filename = "libIndexStore.dylib"
        #else
        let filename = "libIndexStore.so"
        #endif
        return URL(fileURLWithPath: info.paths.runtimeResourcePath).deletingLastPathComponent().appendingPathComponent(filename)
    }

    private struct Record {
        let name: String
        let time: Double

        func checkCurrent(_ file: URL) throws {
            guard let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date.timeIntervalSince1970 <= time else {
                throw Failure.invalidArgument("Stale index for \(file.path). \(buildHint)")
            }
        }
    }

    /// Accept an interior byte only if the indexed base name actually spans the cursor.
    static func contains(column: UInt32, start: UInt32, name: String, sourceLine: [UInt8]) -> Bool {
        guard start > 0, column >= start, Int(column) <= sourceLine.count else { return false }
        if column == start { return true }
        let base = name.prefix { $0 != "(" }.utf8
        return Int(column - start) < base.count && sourceLine.dropFirst(Int(start) - 1).starts(with: base)
    }

    static func lookup(_ query: SwiftIndexQuery, file: URL, line: UInt32, column: UInt32,
                       sourceLine: [UInt8], store: URL, library: URL) throws -> String {
        guard let index = zen_index_open(library.path, store.path) else {
            throw Failure.invalidArgument("Cannot read \(store.path) with \(library.path). Verify the Swift toolchain and rebuild the index.")
        }
        defer { zen_index_close(index) }
        var records: [URL: Record] = [:]
        guard zen_index_records(index, { path, name, time in
            let url = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
            if records[url].map({ $0.time >= time }) != true {
                records[url] = Record(name: String(cString: name), time: time)
            }
        }) else { throw Failure.invalidArgument("Unreadable compiler index units. \(buildHint)") }
        guard let source = records[file] else { throw Failure.invalidArgument("File not indexed: \(file.path). \(buildHint)") }
        try source.checkCurrent(file)
        var ids = Set<String>()
        guard zen_index_occurrences(index, source.name, line, nil, 0b111, { usr, name, row, start in
            if row == line, contains(column: column, start: start, name: String(cString: name), sourceLine: sourceLine) {
                ids.insert(String(cString: usr))
            }
        }) else { throw Failure.invalidArgument("Unreadable compiler index record for \(file.path). \(buildHint)") }
        guard ids.count == 1, let usr = ids.first else {
            throw Failure.invalidArgument(ids.isEmpty ? "No indexed symbol at this position." : "More than one indexed symbol at this position; try another occurrence.")
        }

        var locations: [String] = []
        for (url, record) in records.sorted(by: { $0.key.path < $1.key.path }) {
            try Task.checkCancellation()
            var positions = Set<UInt64>()
            guard zen_index_occurrences(index, record.name, 0, usr, query.roles, { _, _, row, col in
                positions.insert(UInt64(row) << 32 | UInt64(col))
            }) else { throw Failure.invalidArgument("Unreadable compiler index record for \(url.path). \(buildHint)") }
            if !positions.isEmpty {
                try record.checkCurrent(url)
                locations += positions.sorted().map { "\(url.path):\($0 >> 32):\(UInt32(truncatingIfNeeded: $0))" }
            }
        }
        if locations.isEmpty { return query == .definition ? "No indexed declaration." : "No indexed references." }
        return locations.joined(separator: "\n")
    }
}
