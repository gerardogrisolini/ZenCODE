import Dispatch
import FeatureKit
import Foundation
import Synchronization

/// Why a screen share ended: the raw value is the `reason` attribute of the
/// `screen.ended` event, a contract `zen` consumes.
enum ScreenEndReason: String, Sendable {
    /// The model or the user stopped the sharing.
    case stopped
    /// The five-minute sharing window ran out.
    case expired
    /// The display went away, blank, or suspended.
    case displayUnavailable = "display_unavailable"
    /// Capture failed, or `zen` stopped reading the frames.
    case captureFailed = "capture_failed"

    /// What `macos.screen action=status` tells after an unexpected end.
    var hint: String? {
        switch self {
        case .stopped: return nil
        case .expired: return "Screen sharing stopped after five minutes. Start it again to resume."
        case .displayUnavailable: return "The display is blank, suspended, or no longer available. Start sharing again to resume."
        case .captureFailed: return "Screen capture failed. Start sharing again to resume."
        }
    }
}

/// One encoded screen image. Plain bytes only: no pixel buffer or IOSurface
/// outlives the ScreenCaptureKit callback that produced it.
struct ScreenFrame: Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
    let capturedAt: Date
}

/// ISO 8601 in UTC with whole seconds (`2026-12-07T12:00:00Z`), the form every
/// parser accepts; shared by the event attributes and the tool output.
enum ScreenTimestamp {
    static func string(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}

/// Sends the screen events to `zen` without ever blocking the capture queue.
///
/// Writing to the host can wait for a slow reader, so frames do not go out on the
/// ScreenCaptureKit queue: `submit` only replaces the one pending frame, and a
/// serial output queue drains it. When the host is slower than the capture, the
/// frames in between are dropped and the next write is the most recent image.
/// `screen.ended` goes through the same queue, so it always follows the last
/// `screen.frame` and no frame follows it.
final class ScreenFrameOutbox: Sendable {
    private enum Step {
        case frame(ScreenFrame, sequence: Int)
        case ended(ScreenEndReason)
        case idle
    }

    private struct State {
        /// The latest frame still waiting to go out; a newer one replaces it.
        var pending: ScreenFrame?
        /// The `screen.ended` reason to send once the queue is empty.
        var ending: ScreenEndReason?
        /// Frames taken for sending so far; the sequence of the last one.
        var sequence = 0
        /// No frame is accepted any more.
        var closed = false
        /// A drain is queued or running; only one runs at a time.
        var draining = false
    }

    private let captureID: UUID
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "macos.screen.output")
    private let send: @Sendable (FeaturePersistentEvent) -> Bool
    private let sendFailed: @Sendable () -> Void

    /// `send` reports whether the event was written; a false result is final for
    /// the persistent channel (host gone, writer closed), so the outbox closes
    /// itself and calls `sendFailed` once.
    init(
        captureID: UUID,
        send: @escaping @Sendable (FeaturePersistentEvent) -> Bool = { FeaturePersistentService.emit($0) },
        sendFailed: @escaping @Sendable () -> Void
    ) {
        self.captureID = captureID
        self.send = send
        self.sendFailed = sendFailed
    }

    var isOpen: Bool {
        state.withLock { !$0.closed }
    }

    /// Queues `frame`, replacing the one still waiting; false once closed.
    @discardableResult
    func submit(_ frame: ScreenFrame) -> Bool {
        var accepted = false
        let shouldDrain = state.withLock { current -> Bool in
            guard !current.closed else { return false }
            accepted = true
            current.pending = frame
            guard !current.draining else { return false }
            current.draining = true
            return true
        }
        if shouldDrain { queue.async { self.drain() } }
        return accepted
    }

    /// Drops the waiting frame, accepts no more, and sends `screen.ended` with
    /// `reason` after the frame being written. `announcingWithoutFrames` false
    /// skips the event when no frame ever went out, as for a start that failed
    /// before the model saw anything. Only the first close counts.
    func close(reason: ScreenEndReason, announcingWithoutFrames: Bool) {
        let shouldDrain = state.withLock { current -> Bool in
            guard !current.closed else { return false }
            current.closed = true
            current.pending = nil
            current.ending = announcingWithoutFrames || current.sequence > 0 ? reason : nil
            guard !current.draining else { return false }
            current.draining = true
            return true
        }
        if shouldDrain { queue.async { self.drain() } }
    }

    /// Returns once everything queued before the call has been written.
    func drained() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    private func drain() {
        while true {
            let step = state.withLock { current -> Step in
                if let frame = current.pending {
                    current.pending = nil
                    current.sequence += 1
                    return .frame(frame, sequence: current.sequence)
                }
                if let reason = current.ending {
                    current.ending = nil
                    return .ended(reason)
                }
                current.draining = false
                return .idle
            }
            switch step {
            case let .frame(frame, sequence):
                if !send(frameEvent(frame, sequence: sequence)) {
                    state.withLock { current in
                        current.closed = true
                        current.pending = nil
                        current.ending = nil
                    }
                    sendFailed()
                }
            case let .ended(reason):
                _ = send(FeaturePersistentEvent(
                    event: "screen.ended", attributes: ["captureID": captureID.uuidString, "reason": reason.rawValue]
                ))
            case .idle:
                return
            }
        }
    }

    private func frameEvent(_ frame: ScreenFrame, sequence: Int) -> FeaturePersistentEvent {
        FeaturePersistentEvent(
            event: "screen.frame",
            attributes: [
                "captureID": captureID.uuidString,
                "sequence": String(sequence),
                "width": String(frame.width),
                "height": String(frame.height),
                "capturedAt": ScreenTimestamp.string(frame.capturedAt),
                "contentType": "image/jpeg"
            ],
            data: frame.jpeg
        )
    }
}
