import CoreGraphics
import CoreMedia
import CoreVideo
import FeatureKit
import Foundation
import ScreenCaptureKit

/// Shares the main display with the model of the ZenCODE session: frames travel to
/// `zen` as `screen.frame` events on the persistent feature channel, and every end
/// sends `screen.ended`. There is no URL, no listener, and nothing on disk.
@MainActor
final class ScreenController {
    static let shared = ScreenController()

    /// The sharing window; a start on an active sharing does not extend it.
    static let lifetime: TimeInterval = 300

    private struct Session {
        let id: UUID
        let displayID: CGDirectDisplayID
        let bounds: CGRect
        let stream: SCStream
        let frames: ScreenFrames // The stream's delegate is weak.
        /// Set once capture runs; nil while the session is still starting.
        var expiresAt: Date?
    }

    private var session: Session?
    private var expiration: Task<Void, Never>?
    private var lastProblem: String?

    func start(hostAcceptsEvents: Bool, captureID: UUID?) async throws -> ScreenStreamOutput {
        guard FeatureProcessProtocol.isPersistentService(arguments: Array(CommandLine.arguments.dropFirst())) else {
            throw DesktopControlError.operationFailed("Screen sharing requires a persistent ZenCODE feature session; a one-shot invocation cannot keep it alive.")
        }
        guard hostAcceptsEvents, let id = captureID else {
            throw DesktopControlError.operationFailed("This ZenCODE version cannot receive the shared screen; update ZenCODE.")
        }
        if let session {
            // A new owner's start can overtake the old owner's asynchronous stop.
            // Never hand the existing stream or its deadline to the new owner.
            guard session.id == id, let expiresAt = session.expiresAt else {
                throw DesktopControlError.operationFailed("The previous screen share is still ending. Try again.")
            }
            return started(expiresAt)
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !CGPreflightScreenCaptureAccess() {
                throw DesktopControlError.permissionRequired("Screen capture is not authorized. Check macos.run action=permissions and allow \(DesktopHostApplication.subject()) in System Settings > Privacy & Security > Screen & System Audio Recording, then reopen it if prompted.")
            }
            throw error
        }
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
              display.width > 0, display.height > 0 else {
            throw DesktopControlError.operationFailed("No main display is available. Start sharing from a logged-in graphical session.")
        }
        let ended: @Sendable (ScreenEndReason, String?) -> Void = { [weak self] reason, detail in
            Task { @MainActor in
                guard let self, self.session?.id == id else { return }
                self.lastProblem = detail ?? reason.hint
                await self.endSession(reason: reason)
            }
        }
        let frames = ScreenFrames(captureID: id, ended: ended)
        let config = SCStreamConfiguration()
        let longSide = ScreenFrames.maximumLongSide
        let scale = min(1.0, Double(longSide) / Double(max(display.width, display.height)))
        config.width = max(1, min(longSide, Int((Double(display.width) * scale).rounded())))
        config.height = max(1, min(longSide, Int((Double(display.height) * scale).rounded())))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.capturesAudio = false
        config.captureMicrophone = false
        config.showsCursor = true
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: frames)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
        session = Session(
            id: id, displayID: display.displayID, bounds: CGDisplayBounds(display.displayID),
            stream: stream, frames: frames
        )
        lastProblem = nil
        do {
            try await stream.startCapture()
            guard session?.id == id else {
                try? await stream.stopCapture()
                throw DesktopControlError.operationFailed(lastProblem ?? "Capture was interrupted during startup.")
            }
            let expiresAt = Date().addingTimeInterval(Self.lifetime)
            session?.expiresAt = expiresAt
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.lifetime)) } catch { return }
                guard let self, self.session?.id == id else { return }
                self.lastProblem = ScreenEndReason.expired.hint
                await self.endSession(reason: .expired)
            }
            return started(expiresAt)
        } catch {
            if session?.id == id { await endSession(reason: .captureFailed) }
            throw error
        }
    }

    private func started(_ expiresAt: Date) -> ScreenStreamOutput {
        ScreenStreamOutput(
            action: .start,
            summary: "Sharing the main display with the model (no audio, about one frame per second, only when the screen changes). This confirms capture, not receipt of an image. Sharing stops at expires_at unless stopped earlier.",
            streaming: true,
            expires_at: ScreenTimestamp.string(expiresAt)
        )
    }

    /// A queued step must not use a replacement capture or a new main display.
    /// Quartz bounds are desktop points, not Retina backing pixels or JPEG pixels.
    func pointerBounds(captureID: UUID?) throws -> CGRect {
        guard let captureID, let session, session.id == captureID,
              let expiresAt = session.expiresAt, expiresAt > Date() else {
            throw DesktopControlError.operationFailed("No active screen share for this session's normalized coordinates.")
        }
        guard session.displayID == CGMainDisplayID(), CGDisplayIsActive(session.displayID) != 0,
              CGDisplayBounds(session.displayID) == session.bounds else {
            throw DesktopControlError.operationFailed("The shared display changed. Do not use coordinates from the previous screen.")
        }
        return session.bounds
    }

    func status(captureID: UUID?) -> ScreenStreamOutput {
        if session?.id == captureID, let expiresAt = session?.expiresAt {
            return ScreenStreamOutput(action: .status, summary: "Screen sharing is active.", streaming: true, expires_at: ScreenTimestamp.string(expiresAt))
        }
        return ScreenStreamOutput(action: .status, summary: "No active screen sharing.", streaming: false, hint: lastProblem)
    }

    func stop(captureID: UUID?) async -> ScreenStreamOutput {
        if let captureID, session?.id == captureID {
            await endSession(reason: .stopped)
            lastProblem = nil
        }
        return ScreenStreamOutput(action: .stop, summary: "No active screen sharing.", streaming: false)
    }

    /// Ends the session: no more frames are sent, `screen.ended` follows the last
    /// one (unless the model never saw a frame and start failed), and capture stops.
    private func endSession(reason: ScreenEndReason) async {
        guard let current = session else { return }
        session = nil
        expiration?.cancel()
        expiration = nil
        current.frames.close(reason: reason, announcingWithoutFrames: current.expiresAt != nil)
        try? await current.stream.stopCapture() // A stream that already stopped itself reports an error here.
        await current.frames.drained()
    }
}
