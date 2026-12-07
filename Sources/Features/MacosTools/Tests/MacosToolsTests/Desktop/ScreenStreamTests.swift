import Darwin
import FeatureKit
import Foundation
import Testing

@testable import MacosTools

@Suite
struct ScreenStreamTests {
    @Test
    func idleStatusAndStopNeverAcquireScreenAccess() async throws {
        let controller = await ScreenController()
        let status = await controller.status()
        #expect(status.streaming == false)
        #expect(status.stream_url == nil)
        let stopped = try await controller.stop()
        #expect(stopped.streaming == false)
    }

    @Test
    func startRequiresExplicitConsentBeforeCapture() async throws {
        for confirm: Bool? in [nil, false] {
            do {
                _ = try await DesktopScreenTool().run(.init(action: .start, confirm: confirm), context: FeatureContext())
                Issue.record("Capture accepted without confirmation")
            } catch DesktopControlError.invalidArgument(let field, _) {
                #expect(field == "confirm")
            }
        }
    }

    @Test
    func onlyExactGetPathCanViewFrames() {
        let path = "/private/screen.mjpg"
        func accepted(_ request: String) -> Bool {
            MJPEGServer.accepts(Data("\(request)\r\n\r\n".utf8), path: path)
        }
        #expect(accepted("GET \(path) HTTP/1.1"))
        #expect(accepted("GET \(path) HTTP/1.0"))
        #expect(!accepted("GET / HTTP/1.1"))
        #expect(!accepted("GET \(path)?x=1 HTTP/1.1"))
        #expect(!accepted("POST \(path) HTTP/1.1"))
    }

    /// Exercise the wire without a GUI, a privacy prompt, or any internet access.
    @Test
    func loopbackStreamDeliversSuccessivePartsAndDisconnectsOnStop() async throws {
        let server = try MJPEGServer { error in Issue.record("Listener failed: \(error)") }
        defer { server.close() }
        let address = try await server.start()
        let url = try #require(URL(string: address))
        #expect(url.host == "127.0.0.1")
        let port = UInt16(try #require(url.port))

        let denied = try connect(port: port, path: "/")
        defer { Darwin.close(denied) }
        #expect(try readUntil(denied, Data("\r\n\r\n".utf8)).starts(with: "HTTP/1.1 404".utf8))

        let viewer = try connect(port: port, path: url.path)
        defer { Darwin.close(viewer) }
        let header = try readUntil(viewer, Data("--frame\r\n".utf8))
        #expect(String(decoding: header, as: UTF8.self).contains("multipart/x-mixed-replace; boundary=frame"))
        for value: UInt8 in [1, 2] {
            let jpeg = Data([0xFF, 0xD8, value, 0xFF, 0xD9])
            server.queue.sync { server.publish(jpeg) }
            let part = try readUntil(viewer, Data("\r\n--frame\r\n".utf8))
            #expect(part == Data("Content-Type: image/jpeg\r\nContent-Length: 5\r\n\r\n".utf8) + jpeg + Data("\r\n--frame\r\n".utf8))
        }
        server.close()
        var byte: UInt8 = 0
        #expect(Darwin.recv(viewer, &byte, 1, 0) == 0)
    }

    private func connect(port: UInt16, path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        do {
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else { throw POSIXError(.EIO) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
            let request = Array("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
            guard Darwin.send(fd, request, request.count, 0) == request.count else { throw POSIXError(.EIO) }
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    private func readUntil(_ fd: Int32, _ marker: Data) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while result.range(of: marker) == nil && result.count < 8192 {
            let n = Darwin.recv(fd, &buffer, buffer.count, 0)
            guard n > 0 else { throw POSIXError(.EIO) }
            result.append(contentsOf: buffer.prefix(n))
        }
        return result
    }
}
