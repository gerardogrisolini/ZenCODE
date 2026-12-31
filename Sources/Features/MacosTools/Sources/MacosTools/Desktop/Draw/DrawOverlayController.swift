import CoreGraphics
import Darwin
import FeatureKit
import Foundation

/// Owns the model's drawing on the screen. The drawing is shown by a helper
/// process (see `DrawOverlayHelper`) that lives only while something is drawn:
/// it ends on clear, when the screen or the displays change, at the optional
/// deadline, and with this feature process, so nothing outlives the ZenCODE
/// session.
@MainActor
final class DrawOverlayController {
    static let shared = DrawOverlayController()

    /// How long the helper may take to show the shapes it was sent.
    static let acknowledgementTimeout: Duration = .seconds(5)

    private final class Helper {
        let id = UUID()
        let process: Process
        let input: FileHandle
        let replies: AsyncStream<String>

        init(process: Process, input: FileHandle, replies: AsyncStream<String>) {
            self.process = process
            self.input = input
            self.replies = replies
        }
    }

    private var shapes: [DrawShape] = []
    private var helper: Helper?
    private var expiresAt: Date?
    private var expiration: Task<Void, Never>?
    private var lastEnd: String?
    /// The calls that change the drawing run one at a time, in order.
    private var pending: Task<Void, Never>?

    static func mainDisplayBounds() throws -> CGRect {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard bounds.width >= 1, bounds.height >= 1 else {
            throw DesktopControlError.operationFailed("No main display is available. Draw from a logged-in graphical session.")
        }
        return bounds
    }

    func draw(_ newShapes: [DrawShape], replace: Bool, duration: Double?) async throws -> DrawOutput {
        try await serialized { try await self.performDraw(newShapes, replace: replace, duration: duration) }
    }

    func clear() async -> DrawOutput {
        let cleared = try? await serialized { () -> DrawOutput in
            let count = self.shapes.count
            self.removeDrawing()
            self.lastEnd = nil
            return DrawOutput(
                action: .clear,
                summary: count == 0 ? "Nothing was drawn on the screen." : "Removed \(count) shape\(count == 1 ? "" : "s") from the screen.",
                visible: false,
                shape_count: 0
            )
        }
        return cleared ?? DrawOutput(action: .clear, summary: "Nothing was drawn on the screen.", visible: false, shape_count: 0)
    }

    func status() -> DrawOutput {
        guard helper != nil, !shapes.isEmpty else {
            return DrawOutput(
                action: .status, summary: "Nothing is drawn on the screen.", visible: false, shape_count: 0, hint: lastEnd
            )
        }
        return DrawOutput(
            action: .status,
            summary: "\(shapes.count) shape\(shapes.count == 1 ? " is" : "s are") drawn on the screen.",
            visible: true,
            shape_count: shapes.count,
            expires_at: expiresAt.map(ScreenTimestamp.string),
            hint: expiresAt == nil ? Self.persistenceHint : nil
        )
    }

    static let persistenceHint = "The drawing stays until the screen changes (a window is opened, closed, moved, resized, or brought to the front, or the displays change) or until action=clear. Clear it when it is no longer needed."

    // MARK: Drawing

    private func serialized<Value: Sendable>(
        _ body: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let previous = pending
        let task = Task { @MainActor () async throws -> Value in
            await previous?.value
            return try await body()
        }
        pending = Task { _ = try? await task.value }
        return try await task.value
    }

    private func performDraw(_ newShapes: [DrawShape], replace: Bool, duration: Double?) async throws -> DrawOutput {
        guard FeatureProcessProtocol.isPersistentService(arguments: Array(CommandLine.arguments.dropFirst())) else {
            throw DesktopControlError.operationFailed("Drawing on the screen requires a persistent ZenCODE feature session; a one-shot invocation cannot keep the drawing visible.")
        }
        guard CGSessionCopyCurrentDictionary() != nil else {
            throw DesktopControlError.operationFailed("No graphical session is available. Draw from a logged-in graphical session.")
        }
        let combined = (replace || helper == nil ? [] : shapes) + newShapes
        guard combined.count <= DrawPlan.maximumShapesOnScreen else {
            throw DesktopControlError.operationFailed("The drawing would hold \(combined.count) shapes; the limit is \(DrawPlan.maximumShapesOnScreen). Use replace=true or action=clear first.")
        }

        let current = try helper ?? startHelper()
        helper = current
        do {
            var line = try JSONEncoder().encode(combined)
            line.append(0x0A)
            try current.input.write(contentsOf: line)
        } catch {
            removeDrawing()
            throw DesktopControlError.operationFailed("The drawing could not be sent to the screen overlay: \(error.localizedDescription)")
        }
        let reply = await Self.nextReply(from: current.replies, timeout: Self.acknowledgementTimeout)
        guard helper?.id == current.id else {
            throw DesktopControlError.operationFailed(lastEnd ?? "The screen overlay ended before showing the drawing.")
        }
        guard let reply, reply.hasPrefix("ok "), let windows = Int(reply.dropFirst(3)), windows > 0 else {
            removeDrawing()
            throw DesktopControlError.operationFailed(
                reply == "ok 0"
                    ? "No display is available to draw on."
                    : "The screen overlay did not confirm the drawing\(reply.map { " (\($0))" } ?? ""). Nothing is drawn."
            )
        }

        shapes = combined
        // A draw without a duration also lifts the deadline of what was visible.
        let deadline = duration.map { Date().addingTimeInterval($0) }
        expiresAt = deadline
        lastEnd = nil
        expiration?.cancel()
        expiration = nil
        if let duration { scheduleExpiration(after: duration) }
        let drawn = "Drew \(newShapes.count) shape\(newShapes.count == 1 ? "" : "s") on the screen; \(combined.count) visible"
        return DrawOutput(
            action: .draw,
            summary: deadline == nil
                ? "\(drawn) until the screen changes or the drawing is cleared."
                : "\(drawn) until expires_at, unless the screen changes or the drawing is cleared earlier.",
            visible: true,
            shape_count: combined.count,
            expires_at: deadline.map(ScreenTimestamp.string),
            hint: "The drawing is an overlay that does not receive clicks or keys. It appears in screenshots and in a shared screen. \(Self.persistenceHint)"
        )
    }

    private static func nextReply(from replies: AsyncStream<String>, timeout: Duration) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var iterator = replies.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: Lifetime

    private func scheduleExpiration(after duration: Double) {
        expiration?.cancel()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.removeDrawing()
            self.lastEnd = "The last drawing reached its duration and was removed."
        }
    }

    private func removeDrawing() {
        expiration?.cancel()
        expiration = nil
        shapes = []
        expiresAt = nil
        guard let current = helper else { return }
        helper = nil
        // The helper exits when its stdin closes; terminate covers one that is stuck.
        try? current.input.close()
        if current.process.isRunning { current.process.terminate() }
    }

    private func helperEnded(_ id: UUID, status: Int32) {
        guard helper?.id == id else { return }
        removeDrawing()
        switch status {
        case DrawOverlayHelper.screenChangedStatus:
            lastEnd = "The screen changed (a window was opened, closed, moved, resized, or brought to the front), so the drawing was removed. Draw again if it is still needed."
        case DrawOverlayHelper.displaysChangedStatus:
            lastEnd = "The displays changed, so the drawing was removed. Draw again with current coordinates."
        default:
            lastEnd = "The screen overlay ended unexpectedly, so the drawing was removed."
        }
    }

    private func startHelper() throws -> Helper {
        guard let executableURL = Bundle.main.executableURL else {
            throw DesktopControlError.operationFailed("Could not locate the feature executable to show the drawing.")
        }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executableURL
        process.arguments = [DrawOverlayHelper.flag]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a helper that already exited must fail, not raise SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let (replies, continuation) = AsyncStream<String>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                continuation.finish()
                return
            }
            // A reply is one short line, written at once.
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                continuation.yield(String(line))
            }
        }
        let started = Helper(process: process, input: input.fileHandleForWriting, replies: replies)
        let id = started.id
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            Task { @MainActor in self?.helperEnded(id, status: status) }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            continuation.finish()
            throw DesktopControlError.operationFailed("The screen overlay could not be started: \(error.localizedDescription)")
        }
        // Only the helper keeps its ends of the pipes open.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        return started
    }
}
