import CoreGraphics
import CoreMedia
import CoreVideo
import FeatureKit
import Foundation
import ScreenCaptureKit

@MainActor
final class ScreenController {
    static let shared = ScreenController()

    private struct Session {
        let id: UUID
        let stream: SCStream
        let frames: ScreenFrames // The stream's delegate is weak.
        let server: MJPEGServer
        var url: String?
    }

    private var session: Session?
    private var expiration: Task<Void, Never>?
    private var lastProblem: String?

    func start() async throws -> ScreenStreamOutput {
        guard FeatureProcessProtocol.isPersistentService(arguments: Array(CommandLine.arguments.dropFirst())) else {
            throw DesktopControlError.operationFailed("Live capture requires a persistent ZenCODE feature session; a one-shot invocation cannot keep a stream alive.")
        }
        if let url = session?.url { return started(url) } // Do not extend the consent window.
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
            throw DesktopControlError.operationFailed("No main display is available. Start the stream from a logged-in graphical session.")
        }
        let id = UUID()
        let failed: @Sendable (String) -> Void = { [weak self] reason in
            Task { @MainActor in
                guard let self, self.session?.id == id else { return }
                self.lastProblem = reason
                try? await self.endSession()
            }
        }
        let server = try MJPEGServer(didFail: failed)
        let frames = ScreenFrames(server: server, stopped: failed)
        let config = SCStreamConfiguration()
        let scale = min(1.0, 1280.0 / Double(max(display.width, display.height)))
        config.width = max(1, Int(Double(display.width) * scale))
        config.height = max(1, Int(Double(display.height) * scale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.capturesAudio = false
        config.captureMicrophone = false
        config.showsCursor = true
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: frames)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: server.queue)
        session = Session(id: id, stream: stream, frames: frames, server: server)
        lastProblem = nil
        do {
            let url = try await server.start()
            try await stream.startCapture()
            guard session?.id == id else {
                try? await stream.stopCapture()
                throw DesktopControlError.operationFailed(lastProblem ?? "Capture was interrupted during startup.")
            }
            session?.url = url
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                guard let self, self.session?.id == id else { return }
                try? await self.endSession()
            }
            return started(url)
        } catch {
            if session?.id == id { try? await endSession() }
            throw error
        }
    }

    private func started(_ url: String) -> ScreenStreamOutput {
        ScreenStreamOutput(action: .start, summary: "Live stream of the main display (no audio); open stream_url on this Mac.", streaming: true, stream_url: url)
    }

    func status() -> ScreenStreamOutput {
        let active = session?.url != nil
        return ScreenStreamOutput(action: .status, summary: active ? "Screen stream is active." : "No active screen stream.", streaming: active, hint: lastProblem)
    }

    func stop() async throws -> ScreenStreamOutput {
        try await endSession()
        return ScreenStreamOutput(action: .stop, summary: "No active screen stream.", streaming: false)
    }

    private func endSession() async throws {
        guard let current = session else { return }
        session = nil
        expiration?.cancel()
        expiration = nil
        current.server.close()
        try await current.stream.stopCapture()
    }
}
