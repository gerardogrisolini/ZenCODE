import Dispatch
import Foundation
import Network

/// All mutable state, network callbacks, and frame publication use `queue`.
final class MJPEGServer: @unchecked Sendable {
    let queue = DispatchQueue(label: "macos.screen.frames")
    private let listener: NWListener
    private let path = "/\(UUID().uuidString)/screen.mjpg"
    private let didFail: @Sendable (String) -> Void
    private var ready: CheckedContinuation<String, any Error>?
    private var closed = false
    private var peers: [UUID: NWConnection] = [:]
    private var viewers: Set<UUID> = []
    private var writing: Set<UUID> = []
    private var latest: Data?
    private var sequence: UInt64 = 0

    init(didFail: @escaping @Sendable (String) -> Void) throws {
        self.didFail = didFail
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                ready = continuation
                listener.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
                listener.newConnectionHandler = { [weak self] peer in self?.accept(peer) }
                listener.start(queue: queue)
            }
        }
    }

    private func stateChanged(_ state: NWListener.State) {
        guard !closed else { return }
        switch state {
        case .ready:
            guard let port = listener.port else {
                ready?.resume(throwing: DesktopControlError.operationFailed("The local stream listener has no port."))
                ready = nil
                closeOnQueue()
                return
            }
            ready?.resume(returning: "http://127.0.0.1:\(port.rawValue)\(path)")
            ready = nil
        case .waiting(let error), .failed(let error):
            if let ready {
                ready.resume(throwing: error)
                self.ready = nil
            } else {
                didFail(error.localizedDescription)
            }
            closeOnQueue()
        default: break
        }
    }

    /// Called off `queue`; do not report stop until the URL and clients are revoked.
    func close() { queue.sync { closeOnQueue() } }

    private func closeOnQueue() {
        closed = true
        listener.cancel()
        ready?.resume(throwing: CancellationError())
        ready = nil
        for id in Array(peers.keys) { disconnect(id) }
        latest = nil
    }

    private func disconnect(_ id: UUID) {
        viewers.remove(id)
        writing.remove(id)
        peers.removeValue(forKey: id)?.cancel()
    }

    private func accept(_ peer: NWConnection) {
        guard !closed, peers.count < 8 else { peer.cancel(); return }
        let id = UUID()
        peers[id] = peer
        peer.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.disconnect(id)
            default: break
            }
        }
        peer.start(queue: queue)
        readHeader(id, prefix: Data())
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !self.viewers.contains(id) else { return }
            self.disconnect(id)
        }
    }

    private func readHeader(_ id: UUID, prefix: Data) {
        guard let peer = peers[id] else { return }
        peer.receive(minimumIncompleteLength: 1, maximumLength: 4096 - prefix.count) { [weak self] data, _, eof, error in
            guard let self, self.peers[id] != nil else { return }
            guard let data, !data.isEmpty, error == nil else { self.disconnect(id); return }
            let request = prefix + data
            if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                if Self.accepts(request, path: self.path) {
                    self.beginViewing(id)
                } else {
                    self.sendAndClose(id, status: "404 Not Found")
                }
            } else if request.count == 4096 || eof {
                self.disconnect(id)
            } else {
                self.readHeader(id, prefix: request)
            }
        }
    }

    static func accepts(_ header: Data, path: String) -> Bool {
        guard let lineEnd = header.range(of: Data("\r\n".utf8)) else { return false }
        let line = String(decoding: header[..<lineEnd.lowerBound], as: UTF8.self)
        return line == "GET \(path) HTTP/1.1" || line == "GET \(path) HTTP/1.0"
    }

    private func sendAndClose(_ id: UUID, status: String) {
        let response = Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
        peers[id]?.send(content: response, completion: .contentProcessed { [weak self] _ in self?.disconnect(id) })
    }

    private func beginViewing(_ id: UUID) {
        guard let peer = peers[id] else { return }
        viewers.insert(id)
        writing.insert(id)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=frame\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nCross-Origin-Resource-Policy: same-origin\r\nConnection: close\r\n\r\n--frame\r\n"
        peer.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.writing.remove(id)
            if error != nil { self.disconnect(id) } else { self.sendLatest(id) }
        })
        // Observe viewer disconnects even when the display is completely still.
        peer.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in self?.disconnect(id) }
    }

    func publish(_ jpeg: Data) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !closed else { return }
        var part = Data("Content-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
        part.append(jpeg)
        part.append(Data("\r\n--frame\r\n".utf8))
        latest = part
        sequence &+= 1
        for id in viewers { sendLatest(id) }
    }

    private func sendLatest(_ id: UUID) {
        guard let latest, let peer = peers[id], writing.insert(id).inserted else { return }
        let sent = sequence
        peer.send(content: latest, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.writing.remove(id)
            if error != nil { self.disconnect(id) }
            else if sent != self.sequence { self.sendLatest(id) } // Skip intermediate frames on slow clients.
        })
    }
}
