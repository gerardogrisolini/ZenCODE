import Foundation
import ToolCore

/// Resolves the ZenCODE support directory, honoring `ZENCODE_SUPPORT_DIRECTORY`.
enum GitLabFeatureStorageDirectory {
    private static let supportDirectoryEnvironmentKey = "ZENCODE_SUPPORT_DIRECTORY"
    private static let supportDirectoryName = ".zencode"

    static func supportDirectoryURL(fileManager: FileManager = .default) -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let configuredPath = environment[supportDirectoryEnvironmentKey]?.nilIfBlank {
            return URL(fileURLWithPath: configuredPath, isDirectory: true).standardizedFileURL
        }
        let home = environment["HOME"]?.nilIfBlank.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? fileManager.homeDirectoryForCurrentUser
        return home.appendingPathComponent(supportDirectoryName, isDirectory: true).standardizedFileURL
    }
}

/// Byte-bounded text helpers shared by every renderer.
enum GitLabText {
    enum Keep: Sendable { case head, tail }

    /// Cuts `text` to at most `maxBytes` UTF-8 bytes on a scalar boundary and
    /// appends (or prepends, for `.tail`) a truncation notice.
    static func clip(_ text: String, maxBytes: Int, keep: Keep = .head) -> String {
        let limit = max(maxBytes, 0)
        let bytes = Array(text.utf8)
        guard bytes.count > limit else { return text }
        func isContinuation(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }
        switch keep {
        case .head:
            var end = limit
            while end > 0, isContinuation(bytes[end]) { end -= 1 }
            let kept = String(decoding: bytes[..<end], as: UTF8.self)
            return kept + "\n[truncated: first \(end) of \(bytes.count) bytes shown]"
        case .tail:
            var start = bytes.count - limit
            while start < bytes.count, isContinuation(bytes[start]) { start += 1 }
            let kept = String(decoding: bytes[start...], as: UTF8.self)
            return "[truncated: last \(bytes.count - start) of \(bytes.count) bytes shown]\n" + kept
        }
    }

    static func oneLine(_ text: String?, max: Int = 140) -> String {
        let flattened = (text ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard flattened.count > max else { return flattened }
        return String(flattened.prefix(max - 1)) + "…"
    }

    static func clamp(_ value: Int?, default defaultValue: Int, in range: ClosedRange<Int>) -> Int {
        min(max(value ?? defaultValue, range.lowerBound), range.upperBound)
    }

    /// Percent-encodes one path segment (slashes included).
    static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

extension JSONValue {
    /// Walks nested objects by key.
    func at(_ keys: String...) -> JSONValue? {
        var current: JSONValue = self
        for key in keys {
            guard case let .object(object) = current, let next = object[key] else { return nil }
            current = next
        }
        if case .null = current { return nil }
        return current
    }

    func str(_ keys: String...) -> String? {
        var current: JSONValue = self
        for key in keys {
            guard case let .object(object) = current, let next = object[key] else { return nil }
            current = next
        }
        switch current {
        case let .string(value): return value
        case let .number(value):
            if value.isFinite, value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        case let .bool(value): return value ? "true" : "false"
        default: return nil
        }
    }

    func int(_ keys: String...) -> Int? {
        var current: JSONValue = self
        for key in keys {
            guard case let .object(object) = current, let next = object[key] else { return nil }
            current = next
        }
        return current.intValue
    }

    func flag(_ keys: String...) -> Bool? {
        var current: JSONValue = self
        for key in keys {
            guard case let .object(object) = current, let next = object[key] else { return nil }
            current = next
        }
        return current.boolValue
    }

    func list(_ keys: String...) -> [JSONValue] {
        var current: JSONValue = self
        for key in keys {
            guard case let .object(object) = current, let next = object[key] else { return [] }
            current = next
        }
        if case let .array(values) = current { return values }
        return []
    }
}

/// Runs a short-lived helper process and captures its standard output.
enum GitLabProcessCapture {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
    }

    static func run(
        _ arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String],
        stdin: String? = nil,
        timeout: TimeInterval = 5
    ) -> Output? {
        let envURL = URL(fileURLWithPath: "/usr/bin/env")
        guard FileManager.default.isExecutableFile(atPath: envURL.path) else { return nil }
        let process = Process()
        process.executableURL = envURL
        process.arguments = arguments
        process.environment = environment
        if let workingDirectory { process.currentDirectoryURL = workingDirectory }
        let outputPipe = Pipe()
        let inputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = inputPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        if let stdin {
            try? inputPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
        }
        try? inputPipe.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { process.terminate() }
        }
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: String(decoding: data, as: UTF8.self))
    }
}
