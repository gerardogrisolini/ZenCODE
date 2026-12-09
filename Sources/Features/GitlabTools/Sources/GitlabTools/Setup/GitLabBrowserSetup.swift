import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ToolCore

/// Values submitted by the user through the local browser setup form.
struct GitLabSetupSubmission: Sendable {
    let url: String
    let token: String
}

/// What the setup page shows about the project the login will be bound to.
struct GitLabSetupPageContext: Sendable {
    let projectName: String
    let workingDirectory: String
    let projectKey: String
    /// Non-secret instance URL shown in the form when it opens.
    let prefilledURL: String
}

/// Result of a successful browser-based GitLab setup: the validated instance,
/// the validated API token, and the account it belongs to.
struct GitLabAuthenticatedConfiguration: Sendable {
    let instance: GitLabInstance
    let apiToken: String
    let login: GitLabValidatedLogin

    var accountName: String { login.username }
}

struct GitLabSetupValidationError: LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { message }
}

#if os(macOS)
import Network

/// Drives the browser-based GitLab setup flow entirely inside the feature process.
///
/// It starts a loopback HTTP server, opens the user's browser on a small form
/// where the instance URL and the personal access token are entered, validates
/// them against that instance, and persists both as the binding of the current
/// project. No terminal (`/dev/tty`) prompt is used, which is what makes it
/// work while running as a tool subprocess.
enum GitLabBrowserSetup {
    static func authenticate(
        context: GitLabSetupPageContext,
        project: GitLabProjectIdentity,
        store: GitLabBindingStore,
        transport: any GitLabTransport
    ) async throws -> GitLabAuthenticatedConfiguration {
        let server = try GitLabBrowserSetupServer(
            context: context,
            validate: { submission in
                await validate(submission, transport: transport)
            }
        )

        let port: UInt16
        do {
            port = try await server.start()
        } catch {
            server.stop()
            throw error
        }
        let setupURL = URL(string: "http://127.0.0.1:\(port)/")!

        writeLine("GitLab setup: complete the connection in your browser.", stderr: true)
        writeLine("If the browser does not open, visit: \(setupURL.absoluteString)", stderr: true)
        openBrowser(setupURL)

        let result: GitLabAuthenticatedConfiguration
        do {
            result = try await server.waitForResult(timeout: 600)
        } catch {
            server.stop()
            throw error
        }

        // `waitForResult` returns only the submission that the server state
        // accepted. Stop first to cancel/reject every other in-flight path,
        // then make the accepted binding durable exactly once, for the
        // current project only.
        server.stop()
        try store.save(
            instance: result.instance, username: result.login.username, token: result.apiToken, project: project
        )
        return result
    }

    /// Validates the submitted URL and token without changing local state.
    /// Persistence is deliberately delayed until the server has selected this
    /// result as the single winner of the setup flow.
    static func validate(
        _ submission: GitLabSetupSubmission,
        transport: any GitLabTransport
    ) async -> Result<GitLabAuthenticatedConfiguration, GitLabSetupValidationError> {
        let instance: GitLabInstance
        do {
            instance = try GitLabInstance.parse(submission.url)
        } catch {
            return .failure(GitLabSetupValidationError(message: error.localizedDescription))
        }
        guard let token = submission.token.nilIfBlank else {
            return .failure(GitLabSetupValidationError(message: "Paste a GitLab personal access token."))
        }
        do {
            let login = try await GitLabSetupRunner.validate(instance: instance, token: token, transport: transport)
            return .success(GitLabAuthenticatedConfiguration(instance: instance, apiToken: token, login: login))
        } catch {
            // The message comes from the redacting client; replace the token defensively anyway.
            let message = error.localizedDescription.replacingOccurrences(of: token, with: "[redacted]")
            return .failure(GitLabSetupValidationError(message: message))
        }
    }

    private static func openBrowser(_ url: URL) {
        let openURL = URL(fileURLWithPath: "/usr/bin/open")
        guard FileManager.default.isExecutableFile(atPath: openURL.path) else { return }
        let process = Process()
        process.executableURL = openURL
        process.arguments = [url.absoluteString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}

/// Loopback HTTP server that renders the GitLab setup form, receives the submitted
/// credentials, and resolves once the supplied validator accepts them.
///
/// The server only ever binds `127.0.0.1`. Every POST must carry the one-time
/// form token embedded in the page served by this process and must come from a
/// loopback origin, so a cross-site form submission from another website open
/// in the same browser (or a DNS-rebinding page) cannot plant foreign GitLab
/// credentials.
final class GitLabBrowserSetupServer: Sendable {
    typealias Validator = @Sendable (GitLabSetupSubmission) async -> Result<GitLabAuthenticatedConfiguration, GitLabSetupValidationError>

    /// Upper bound for a single HTTP request; the form is a few hundred bytes.
    static let maximumRequestSize = 256 * 1024
    /// How long the listener may take to report `.ready` before setup fails.
    static let startTimeout: TimeInterval = 5

    private let queue = DispatchQueue(label: "GitLabTools.GitLabBrowserSetupServer")
    private let listener: NWListener
    private let context: GitLabSetupPageContext
    private let validate: Validator
    private let state = GitLabBrowserSetupState()
    /// One-time token embedded as a hidden form field and required on POST.
    let formToken: String

    init(context: GitLabSetupPageContext, validate: @escaping Validator) throws {
        self.context = context
        self.validate = validate
        self.formToken = Self.makeFormToken()

        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        // Defense in depth: refuse any non-local peer even if the binding is
        // ever widened.
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        do {
            self.listener = try NWListener(using: parameters)
        } catch {
            throw GitLabToolsError.browserSetupFailed(
                "Unable to start the local GitLab setup server. \(error.localizedDescription)"
            )
        }
    }

    /// Starts the listener and returns the bound loopback port once ready.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: GitLabToolsError.browserSetupFailed("The GitLab setup server was stopped."))
                    return
                }
                // A listener stuck in `.waiting` never reports `.ready` or
                // `.failed`; bound the wait so setup fails with an actionable
                // error instead of hanging the tool call.
                let state = self.state
                let timeout = Task(name: "GitLabBrowserSetup.start-timeout") {
                    try? await Task.sleep(nanoseconds: UInt64(Self.startTimeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    state.resumeReadiness(
                        with: .failure(
                            GitLabToolsError.browserSetupFailed("The local GitLab setup server did not become ready in time.")
                        )
                    )
                }
                state.setReadiness(continuation, timeout: timeout)
                listener.stateUpdateHandler = { [weak self] state in
                    self?.handleListenerState(state)
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection: connection)
                }
                listener.start(queue: queue)
            }
        }

        guard let port = listener.port?.rawValue else {
            throw GitLabToolsError.browserSetupFailed("The local GitLab setup server did not report a port.")
        }
        return port
    }

    func stop() {
        state.stop()
        queue.async {
            self.listener.cancel()
        }
    }

    func waitForResult(timeout: TimeInterval) async throws -> GitLabAuthenticatedConfiguration {
        try await withThrowingTaskGroup(of: GitLabAuthenticatedConfiguration.self) { group in
            group.addTask(name: "GitLabBrowserSetup.waitForResult") {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        if let buffered = self.state.takeResult(orRegister: continuation) {
                            continuation.resume(with: buffered)
                        }
                    }
                } onCancel: {
                    // A cancelled waiter means the setup flow can no longer
                    // consume a winner. Stop synchronously so a validator which
                    // completes after cancellation is rejected and cancelled.
                    self.stop()
                }
            }
            group.addTask(name: "GitLabBrowserSetup.waitForResult-timeout") {
                let nanoseconds = UInt64(max(timeout, 1) * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanoseconds)
                // Close the admission gate before reporting timeout. This makes
                // a concurrent validation result late rather than letting it
                // become a buffered winner while the task group unwinds.
                self.stop()
                throw GitLabToolsError.browserSetupTimedOut
            }

            guard let result = try await group.next() else { throw GitLabToolsError.browserSetupTimedOut }
            group.cancelAll()
            return result
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            self.state.resumeReadiness(with: .success(()))
        case let .failed(error):
            let wrapped = GitLabToolsError.browserSetupFailed(
                "The local GitLab setup server failed. \(error.localizedDescription)"
            )
            self.state.resumeReadiness(with: .failure(wrapped))
            self.state.resumeResult(with: .failure(wrapped))
        case .cancelled:
            self.state.resumeReadiness(
                with: .failure(GitLabToolsError.browserSetupFailed("The GitLab setup server was stopped."))
            )
            self.state.resumeResult(
                with: .failure(GitLabToolsError.browserSetupFailed("The GitLab setup server was stopped."))
            )
        default:
            break
        }
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, accumulated: Data())
    }

    private func receiveRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = accumulated
            if let data {
                buffer.append(data)
            }
            if error != nil {
                connection.cancel()
                return
            }
            if buffer.count > Self.maximumRequestSize {
                self.sendHTML(GitLabSetupPage.notFound, statusCode: 413, on: connection)
                return
            }
            if let request = GitLabHTTPRequest.parse(buffer), request.isComplete {
                self.route(request, on: connection)
                return
            }
            if isComplete {
                connection.cancel()
                return
            }
            self.receiveRequest(on: connection, accumulated: buffer)
        }
    }

    private func route(_ request: GitLabHTTPRequest, on connection: NWConnection) {
        guard request.path == "/" else {
            sendHTML(GitLabSetupPage.notFound, statusCode: 404, on: connection)
            return
        }
        // A browser only sends a non-loopback Host for a DNS-rebinding page
        // whose name resolves to 127.0.0.1; such a page must not be able to
        // read the form token or submit the form.
        guard Self.isLoopbackHost(request.headers["host"]) else {
            sendHTML(GitLabSetupPage.notFound, statusCode: 403, on: connection)
            return
        }

        switch request.method {
        case "GET":
            sendHTML(formPage(error: nil), statusCode: 200, on: connection)
        case "POST":
            let fields = GitLabHTTPRequest.parseFormURLEncoded(request.body)
            let submission = GitLabSetupSubmission(url: fields["url"] ?? "", token: fields["token"] ?? "")

            guard Self.isLoopbackOrigin(request.headers["origin"]),
                  Self.constantTimeEquals(fields["state"] ?? "", formToken) else {
                sendHTML(
                    formPage(
                        error: "The submission did not come from this GitLab setup page. Reload the page and try again.",
                        values: submission
                    ),
                    statusCode: 403,
                    on: connection
                )
                return
            }

            guard state.beginSubmission() else {
                sendHTML(
                    formPage(
                        error: "A GitLab setup submission is already being validated. Please wait.",
                        values: submission
                    ),
                    statusCode: 409,
                    on: connection
                )
                return
            }

            let validate = self.validate
            let validationTask = Task(name: "GitLabBrowserSetup.validate-submission") { [weak self] in
                guard let self else { return }
                let result = await validate(submission)
                guard self.state.finishSubmission(with: result) else { return }
                switch result {
                case let .success(configuration):
                    self.sendHTML(
                        GitLabSetupPage.success(
                            accountName: configuration.accountName,
                            instanceURL: configuration.instance.baseURL,
                            context: self.context
                        ),
                        statusCode: 200,
                        on: connection
                    )
                case let .failure(error):
                    self.sendHTML(
                        self.formPage(error: error.localizedDescription, values: submission),
                        statusCode: 200,
                        on: connection
                    )
                }
            }
            state.setSubmissionTask(validationTask)
        default:
            sendHTML(formPage(error: nil), statusCode: 405, on: connection)
        }
    }

    private func formPage(error: String?, values: GitLabSetupSubmission? = nil) -> String {
        // The submitted URL (not secret) is shown again; the token is never
        // echoed back into the page.
        GitLabSetupPage.form(
            context: context, url: values?.url.nilIfBlank ?? context.prefilledURL, error: error, formToken: formToken
        )
    }

    private func sendHTML(_ html: String, statusCode: Int, on connection: NWConnection) {
        let body = Data(html.utf8)
        let header = [
            "HTTP/1.1 \(statusCode) \(GitLabBrowserSetupServer.reasonPhrase(for: statusCode))",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.count)",
            // The form page embeds the one-time token; never let it be cached,
            // and never send a Referer to the GitLab help link.
            // `same-origin` rather than `no-referrer`: under `no-referrer` a
            // browser sends `Origin: null` on the form POST, which
            // `isLoopbackOrigin` rejects as a cross-site submission.
            "Cache-Control: no-store",
            "Referrer-Policy: same-origin",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func reasonPhrase(for statusCode: Int) -> String {
        HTTPURLResponse.localizedString(forStatusCode: statusCode).capitalized
    }

    private static func makeFormToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32)
            .map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    /// Compares two tokens without short-circuiting on the first mismatch.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count, !left.isEmpty else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    /// Accepts `127.0.0.1`, `localhost` and `[::1]` with or without a port. A
    /// missing header is tolerated (HTTP/1.0 clients); browsers always send it.
    static func isLoopbackHost(_ hostHeader: String?) -> Bool {
        guard let hostHeader = hostHeader?.trimmingCharacters(in: .whitespaces).nilIfBlank else { return true }
        return isLoopbackAuthority(hostHeader)
    }

    /// Accepts a missing `Origin` (same-origin form posts from some clients
    /// omit it) or an explicit loopback `http://` origin. A cross-site form
    /// post always carries the foreign origin and is rejected.
    static func isLoopbackOrigin(_ originHeader: String?) -> Bool {
        guard let origin = originHeader?.trimmingCharacters(in: .whitespaces).nilIfBlank else { return true }
        guard origin.lowercased() != "null",
              let components = URLComponents(string: origin),
              components.scheme?.lowercased() == "http",
              let host = components.host else {
            return false
        }
        return isLoopbackAuthority(host)
    }

    private static func isLoopbackAuthority(_ authority: String) -> Bool {
        let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
        var value = authority.lowercased()
        if loopbackHosts.contains(value) {
            return true
        }
        if value.hasPrefix("[") {
            // Bracketed IPv6 literal, optionally followed by `:port`.
            guard let close = value.firstIndex(of: "]") else { return false }
            value = String(value[value.index(after: value.startIndex)..<close])
        } else if let colon = value.lastIndex(of: ":"), value[colon...].dropFirst().allSatisfy(\.isNumber) {
            value = String(value[..<colon])
        }
        return loopbackHosts.contains(value)
    }
}

/// Minimal HTTP request representation covering only what the setup form needs.
private struct GitLabHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
    let isComplete: Bool

    static func parse(_ data: Data) -> GitLabHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else { return nil }
        let headerData = data.subdata(in: data.startIndex ..< headerRange.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[line.startIndex ..< colon]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let body = data.subdata(in: headerRange.upperBound ..< data.endIndex)
        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        let isComplete = method == "POST" ? body.count >= contentLength : true

        return GitLabHTTPRequest(method: method, path: path, headers: headers, body: body, isComplete: isComplete)
    }

    static func parseFormURLEncoded(_ data: Data) -> [String: String] {
        guard let text = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let components = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = components.first else { continue }
            let key = formDecode(String(rawKey))
            let value = components.count > 1 ? formDecode(String(components[1])) : ""
            result[key] = value
        }
        return result
    }

    private static func formDecode(_ value: String) -> String {
        value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            ?? value.replacingOccurrences(of: "+", with: " ")
    }
}
#endif
