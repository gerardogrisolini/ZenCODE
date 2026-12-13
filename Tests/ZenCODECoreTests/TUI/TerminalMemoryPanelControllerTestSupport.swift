//
//  TerminalMemoryPanelControllerTestSupport.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 14/12/26.
//
//  The fixtures of `TerminalMemoryPanelControllerTests`: a controller wired to
//  a recorder instead of a terminal, a resize hub standing for the terminal's
//  resize signals, and the reads the tests hand to the controller. Nothing here
//  touches a real terminal, `~/.zencode` or the clock of the machine.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime

/// What the controller drew and reported, in the order it did.
@ChatSessionActor
final class MemoryPanelRecorder {
    var viewport: (rows: Int, columns: Int)
    var frames: [[String]] = []
    var closed: [TerminalMemoryPanelController.CloseReason] = []
    var modes: [Bool] = []
    var failures: [TerminalMemoryPanelController.LoadFailure] = []
    var isCancelled = false
    var unreadCount = 0

    init(viewport: (rows: Int, columns: Int)) {
        self.viewport = viewport
    }

    var lastFrame: [String] { frames.last ?? [] }

    /// The last frame without any styling, one line per row.
    var text: String {
        lastFrame.map(TerminalANSIText.stripANSI).joined(separator: "\n")
    }

    /// The bottom border of the last frame, without styling.
    var bottomBorder: String {
        lastFrame.last.map(TerminalANSIText.stripANSI) ?? ""
    }
}

/// The terminal's resize signals: the controller subscribes an observer, the
/// test fires it.
final class MemoryPanelResizeHub: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: (@Sendable () -> Void)?
    private var cancellations = 0

    func subscribe(_ observer: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        lock.withLock { self.observer = observer }
        return { [self] in
            lock.withLock {
                cancellations += 1
                self.observer = nil
            }
        }
    }

    /// Delivers one resize signal, if somebody is subscribed.
    func fire() {
        let current = lock.withLock { observer }
        current?()
    }

    /// How many times a subscription was cancelled.
    var cancellationCount: Int { lock.withLock { cancellations } }
}

/// A controller of the memory panel drawing into a ``MemoryPanelRecorder``.
@ChatSessionActor
struct MemoryPanelRig {
    let recorder: MemoryPanelRecorder
    let hub = MemoryPanelResizeHub()
    let controller: TerminalMemoryPanelController

    /// - Parameters:
    ///   - pollInterval: How often the controller compares the viewport; an
    ///     hour by default, so that only the resize signal of ``hub`` does.
    ///   - permissions: What the grant of the session allows, read when the
    ///     entries open and before every write; nothing by default.
    ///   - operations: What the panel writes through; none (read-only) by default.
    init(
        rows: Int = 14,
        columns: Int = 60,
        isTerminal: Bool = false,
        pollInterval: Duration = .seconds(3600),
        permissions: @escaping @ChatSessionActor () async -> TerminalMemoryPanelController.Actions = { [] },
        operations: TerminalMemoryPanelController.Operations? = nil
    ) {
        let recorder = MemoryPanelRecorder(viewport: (rows, columns))
        let hub = hub
        self.recorder = recorder
        controller = TerminalMemoryPanelController(environment: .init(
            viewport: { recorder.viewport },
            present: { recorder.frames.append($0) },
            isCancelled: { recorder.isCancelled },
            onClosed: { recorder.closed.append($0) },
            modeDidChange: { recorder.modes.append($0) },
            loadDidFail: { recorder.failures.append($0) },
            sharedChatUnreadCount: { recorder.unreadCount },
            permissions: permissions,
            operations: operations,
            standardErrorIsTerminal: isTerminal,
            timeZone: MemoryPanelFixtures.utc,
            sleep: { try await Task.sleep(for: $0) },
            viewportPollInterval: pollInterval,
            subscribeResize: { hub.subscribe($0) }
        ))
    }

    /// Starts the read and waits for it to end.
    func load(_ read: @escaping @Sendable () async throws -> [MemoryEntry]) async {
        controller.load(read)
        await controller.loadTask?.value
    }

    /// Opens the entries as a read that returned them would, and waits.
    func load(_ entries: [MemoryEntry]) async {
        await load { entries }
    }
}

/// Polls `condition` until it holds, giving up after 30 seconds: the wait only
/// bounds a failure.
@ChatSessionActor
func memoryPanelEventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

/// A read that waits until the test lets it go.
final class MemoryPanelGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var didStart = false

    var hasStarted: Bool { lock.withLock { didStart } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                didStart = true
                guard !isOpen else { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiting = lock.withLock {
            isOpen = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

/// A read that never ends by itself and notes that it was cancelled.
final class MemoryPanelCancellationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    var hasStarted: Bool { lock.withLock { started } }
    var wasCancelled: Bool { lock.withLock { cancelled } }

    var read: @Sendable () async throws -> [MemoryEntry] {
        {
            self.lock.withLock { self.started = true }
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                self.lock.withLock { self.cancelled = true }
                throw error
            }
            return []
        }
    }
}

/// The error of a failing read.
struct MemoryPanelReadError: LocalizedError {
    let errorDescription: String?
}

enum MemoryPanelFixtures {
    static let utc = TimeZone(identifier: "UTC") ?? .gmt

    /// 2026-11-`day` at `hour`:`minute`, in UTC.
    static func date(_ day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(
            year: 2026, month: 11, day: day, hour: hour, minute: minute
        )) ?? Date(timeIntervalSince1970: 0)
    }

    static func entry(
        _ content: String,
        id: UUID = UUID(),
        day: Int = 14,
        archived: Bool = false,
        category: MemoryCategory = .fact,
        tags: [String] = [],
        source: String? = nil,
        author: String? = nil,
        embedding: [Float]? = nil,
        embeddingModel: String? = nil
    ) -> MemoryEntry {
        MemoryEntry(
            content: content,
            id: id,
            isArchived: archived,
            category: category,
            tags: tags,
            source: source,
            createdAt: date(day),
            updatedAt: date(day, hour: 11),
            embedding: embedding,
            embeddingModel: embeddingModel,
            author: author
        )
    }

    /// Whether `row` is one line free of every control character the panel
    /// must never draw: C0, DEL, C1, the bidi override and the line separator.
    static func isSafe(_ row: String) -> Bool {
        row.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20
                && scalar.value != 0x7F
                && !(0x80...0x9F).contains(scalar.value)
                && scalar.value != 0x202E
                && scalar.value != 0x2028
        }
    }
}
