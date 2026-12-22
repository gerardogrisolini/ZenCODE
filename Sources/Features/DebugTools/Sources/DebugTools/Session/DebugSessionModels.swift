import Foundation
import ToolCore

/// Bounded log of program and adapter output with absolute byte offsets, so a
/// caller can page through it even after old entries were dropped.
struct OutputBuffer: Sendable {
    struct Entry: Sendable {
        let offset: Int
        let category: String
        let text: String
    }

    struct Slice: Sendable, Equatable {
        var text: String
        var nextOffset: Int
        var firstAvailableOffset: Int
        var endOffset: Int
        /// True when `offset` pointed at output that was already dropped.
        var skippedDropped: Bool
    }

    let capacity: Int
    private(set) var entries: [Entry] = []
    private(set) var endOffset = 0
    private var storedBytes = 0

    init(capacity: Int = DebugLimits.outputBufferBytes) {
        self.capacity = capacity
    }

    var firstAvailableOffset: Int { entries.first?.offset ?? endOffset }

    mutating func append(category: String, text: String) {
        guard !text.isEmpty else { return }
        var text = text
        if text.utf8.count > capacity {
            text = String(decoding: Array(text.utf8.suffix(capacity)), as: UTF8.self)
        }
        let size = text.utf8.count
        entries.append(Entry(offset: endOffset, category: category, text: text))
        endOffset += size
        storedBytes += size
        while storedBytes > capacity, entries.count > 1 {
            storedBytes -= entries.removeFirst().text.utf8.count
        }
    }

    /// Output from `offset`, limited in bytes and lines. A `[category]` header
    /// line marks every change of category; headers do not consume offsets.
    func read(from offset: Int, categories: Set<String>? = nil, maxBytes: Int, maxLines: Int) -> Slice {
        let start = max(offset, 0)
        var slice = Slice(
            text: "", nextOffset: max(start, firstAvailableOffset), firstAvailableOffset: firstAvailableOffset,
            endOffset: endOffset, skippedDropped: start < firstAvailableOffset
        )
        var usedBytes = 0
        var usedLines = 0
        var lastCategory: String?
        for entry in entries {
            let size = entry.text.utf8.count
            guard entry.offset + size > start else { continue }
            guard categories?.contains(entry.category) ?? true else {
                slice.nextOffset = entry.offset + size
                continue
            }
            var text = Substring(entry.text)
            var entryStart = entry.offset
            if start > entry.offset {
                let bytes = Array(entry.text.utf8.dropFirst(start - entry.offset))
                text = Substring(String(decoding: bytes, as: UTF8.self))
                entryStart = start
            }
            let (piece, complete) = Self.prefix(text, maxBytes: maxBytes - usedBytes, maxLines: maxLines - usedLines)
            if !piece.isEmpty {
                if lastCategory != entry.category {
                    if !slice.text.isEmpty, !slice.text.hasSuffix("\n") { slice.text += "\n" }
                    slice.text += "[\(entry.category)]\n"
                    lastCategory = entry.category
                }
                slice.text += piece
                usedBytes += piece.utf8.count
                usedLines += piece.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            }
            slice.nextOffset = entryStart + piece.utf8.count
            if !complete { break }
        }
        return slice
    }

    /// The longest prefix within both budgets, cut at a character boundary.
    private static func prefix(_ text: Substring, maxBytes: Int, maxLines: Int) -> (String, complete: Bool) {
        var result = ""
        var bytes = 0
        var lines = 0
        for character in text {
            let size = String(character).utf8.count
            if bytes + size > maxBytes || lines >= maxLines { return (result, false) }
            result.append(character)
            bytes += size
            if character == "\n" { lines += 1 }
        }
        return (result, true)
    }
}

struct StopInfo: Sendable, Equatable {
    var reason: String
    var description: String?
    var text: String?
    var threadId: Int?
    var hitBreakpointIds: [Int] = []
}

enum SessionStatus: Sendable, Equatable {
    case starting
    case running
    case stopped(StopInfo)
    case ended(exitCode: Int?)

    var label: String {
        switch self {
        case .starting: return "starting"
        case .running: return "running"
        case .stopped: return "stopped"
        case .ended: return "ended"
        }
    }
}

struct SourceBreakpoint: Sendable, Equatable {
    var line: Int
    var condition: String?
    var hitCondition: String?
    var logMessage: String?
    var id: Int?
    var verified: Bool?
    var actualLine: Int?
    var message: String?
    /// The alias of the file the adapter verified the breakpoint with, when
    /// it is not the path the breakpoint was set with.
    var resolvedPath: String?
    /// What the adapter answered for each alias of the file the breakpoint
    /// was sent with, in alias order. `id`, `verified`, `actualLine` and
    /// `message` above summarise them as one logical breakpoint.
    var aliasStates: [BreakpointAliasState] = []

    /// The alias that defines the logical state: the first verified one,
    /// otherwise the first the breakpoint was sent with.
    var primaryState: BreakpointAliasState? {
        aliasStates.first { $0.verified == true } ?? aliasStates.first
    }

    var verifiedAlias: String? { aliasStates.first { $0.verified == true }?.path }

    mutating func summarise(displayPath: String) {
        let primary = primaryState
        id = primary?.id
        verified = primary?.verified
        actualLine = primary?.line
        message = primary?.message
        resolvedPath = primary?.verified == true && primary?.path != displayPath ? primary?.path : nil
    }
}

/// The adapter's answer for a source breakpoint under one path of its file.
struct BreakpointAliasState: Sendable, Equatable {
    var path: String
    var id: Int?
    var verified: Bool?
    var line: Int?
    var message: String?
}

/// One source file with breakpoints: the path the user named it with and
/// every path that names the same file.
struct SourceFileBreakpoints: Sendable, Equatable {
    var path: String
    var aliases: [String]
    var breakpoints: [SourceBreakpoint] = []
}

struct FunctionBreakpoint: Sendable, Equatable {
    var name: String
    var condition: String?
    var hitCondition: String?
    var id: Int?
    var verified: Bool?
    var message: String?
}

/// Breakpoints requested in one call (`debug.start` or `debug.breakpoints`).
struct BreakpointRequest: Sendable, Equatable {
    var source: [(file: String, breakpoint: SourceBreakpoint)] = []
    var functions: [FunctionBreakpoint] = []
    var exceptionFilters: [String]?

    var isEmpty: Bool { source.isEmpty && functions.isEmpty && exceptionFilters == nil }

    static func == (lhs: BreakpointRequest, rhs: BreakpointRequest) -> Bool {
        lhs.source.map(\.file) == rhs.source.map(\.file) && lhs.source.map(\.breakpoint) == rhs.source.map(\.breakpoint)
            && lhs.functions == rhs.functions && lhs.exceptionFilters == rhs.exceptionFilters
    }
}

struct StackFrameInfo: Sendable, Equatable {
    var id: Int
    var name: String
    var path: String?
    var line: Int?

    var location: String {
        guard let path else { return "<no source>" }
        return line.map { "\(path):\($0)" } ?? path
    }
}

struct VariableInfo: Sendable, Equatable {
    var name: String
    var value: String
    var type: String?
    var reference: Int
}

struct SessionDescriptor: Sendable {
    enum Mode: String, Sendable { case launch, attach }

    let id: String
    let adapter: ResolvedAdapter
    let mode: Mode
    let program: String?
    let createdAt: Date
}
