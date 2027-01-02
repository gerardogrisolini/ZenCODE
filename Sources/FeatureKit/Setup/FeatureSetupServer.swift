import Foundation

/// Socket layer of the setup page. A transport binds `127.0.0.1` on an ephemeral
/// port, reads one request per connection through `FeatureSetupHTTP.RequestReader`,
/// passes it to the handler, writes the response, and closes the connection.
public protocol FeatureSetupTransport: Sendable {
    /// Starts accepting loopback connections and returns the bound port.
    func start(handler: any FeatureSetupRequestHandler) async throws -> UInt16
    /// Stops accepting connections. Safe to call more than once.
    func stop()
}

/// Loopback server of one setup form: it resolves with the first submission the
/// form's validator accepts.
public final class FeatureSetupServer<Accepted: Sendable>: Sendable {
    private let flow: FeatureSetupFlow<Accepted>
    private let transport: any FeatureSetupTransport

    public init(form: FeatureSetupForm<Accepted>, transport: any FeatureSetupTransport) {
        self.flow = FeatureSetupFlow(form: form)
        self.transport = transport
    }

    #if os(macOS)
    /// A server on the platform's own transport.
    public convenience init(form: FeatureSetupForm<Accepted>) throws {
        let transport: FeatureSetupNetworkTransport
        do {
            transport = try FeatureSetupNetworkTransport()
        } catch {
            throw form.failure(.unableToStart(error.localizedDescription))
        }
        self.init(form: form, transport: transport)
    }
    #endif

    /// Serves the form, hands its loopback URL to `open`, and waits for the
    /// first accepted submission or fails after `timeout` seconds. The server
    /// is stopped on return, so no other in-flight submission can win: the
    /// caller persists the result exactly once.
    public func run(timeout: TimeInterval, open: (URL) -> Void) async throws -> Accepted {
        defer { stop() }
        let port = try await transport.start(handler: flow)
        open(URL(string: "http://127.0.0.1:\(port)/")!)
        return try await waitForResult(timeout: timeout)
    }

    private func stop() {
        flow.state.stop()
        transport.stop()
    }

    private func waitForResult(timeout: TimeInterval) async throws -> Accepted {
        let flow = self.flow
        return try await withThrowingTaskGroup(of: Accepted.self) { group in
            group.addTask(name: "FeatureSetup.waitForResult") {
                // A cancelled waiter can no longer consume a winner: stop, so a
                // validation that completes later is rejected and cancelled.
                try await withTaskCancellationHandler {
                    try await flow.state.value()
                } onCancel: {
                    self.stop()
                }
            }
            group.addTask(name: "FeatureSetup.waitForResult-timeout") {
                try await Task.sleep(nanoseconds: UInt64(max(timeout, 1) * 1_000_000_000))
                // Resolve the wait as timed out first: stopping resolves it as
                // cancelled, and that must not win the race with this error.
                flow.fail(.timedOut)
                self.stop()
                throw flow.error(.timedOut)
            }
            guard let result = try await group.next() else { throw flow.error(.timedOut) }
            group.cancelAll()
            return result
        }
    }
}

/// Opens a page in the system browser: `open` on macOS; `wslview` (WSL) and then
/// `xdg-open` elsewhere, the launchers and order of ZenCODE's other sign-ins.
public enum FeatureBrowserLauncher {
    #if os(macOS)
    private static let launchers = ["/usr/bin/open"]
    #else
    private static let launchers = [
        "/usr/bin/wslview", "/usr/local/bin/wslview",
        "/usr/bin/xdg-open", "/usr/local/bin/xdg-open"
    ]
    #endif

    /// Starts the launcher without waiting for it and reports whether it could
    /// be started. Its streams are detached: the feature talks to ZenCODE over
    /// stdin/stdout, which a child must neither read nor write.
    @discardableResult
    public static func open(_ url: URL) -> Bool {
        guard let launcher = launchers.first(where: FileManager.default.isExecutableFile(atPath:)) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launcher)
        process.arguments = [url.absoluteString]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? FeatureProcessLauncher.run(process)) != nil
    }
}

#if os(macOS)
import Network

/// macOS socket layer of the setup page, built on the Network framework.
public final class FeatureSetupNetworkTransport: FeatureSetupTransport {
    /// How long the listener may take to report `.ready` before setup fails.
    private static let startTimeout: Duration = .seconds(5)

    private let queue = DispatchQueue(label: "FeatureKit.FeatureSetupNetworkTransport")
    private let listener: NWListener

    public init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        // Defense in depth: refuse any non-local peer even if the binding is
        // ever widened.
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        self.listener = try NWListener(using: parameters)
    }

    public func start(handler: any FeatureSetupRequestHandler) async throws -> UInt16 {
        let readiness = FeatureSingleResumeBox<Void>()
        // A listener stuck in `.waiting` never reports `.ready` or `.failed`;
        // bound the wait so setup fails instead of hanging the tool call.
        let timeout = Task(name: "FeatureSetup.start-timeout") {
            guard (try? await Task.sleep(for: Self.startTimeout)) != nil else { return }
            readiness.resume(throwing: handler.error(.startTimedOut))
        }
        defer { timeout.cancel() }
        listener.stateUpdateHandler = { state in
            let failure: FeatureSetupFailure
            switch state {
            case .ready:
                readiness.resume(returning: ())
                return
            case let .failed(error): failure = .serverFailed(error.localizedDescription)
            case .cancelled: failure = .stopped
            default: return
            }
            readiness.resume(throwing: handler.error(failure))
            handler.fail(failure)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receiveRequest(on: connection, handler: handler, reader: FeatureSetupHTTP.RequestReader())
        }
        try await withCheckedThrowingContinuation { continuation in
            readiness.attach(continuation)
            listener.start(queue: queue)
        }
        guard let port = listener.port?.rawValue else { throw handler.error(.missingPort) }
        return port
    }

    public func stop() {
        queue.async { self.listener.cancel() }
    }

    private func receiveRequest(
        on connection: NWConnection,
        handler: any FeatureSetupRequestHandler,
        reader: FeatureSetupHTTP.RequestReader
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard error == nil else {
                connection.cancel()
                return
            }
            var reader = reader
            switch reader.append(data ?? Data()) {
            case .tooLarge:
                Self.send(handler.requestTooLarge, on: connection)
            case let .request(request):
                handler.handle(request) { Self.send($0, on: connection) }
            case .incomplete where isComplete:
                connection.cancel()
            case .incomplete:
                self.receiveRequest(on: connection, handler: handler, reader: reader)
            }
        }
    }

    private static func send(_ response: FeatureSetupHTTP.Response, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
#endif
