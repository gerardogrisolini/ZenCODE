import Foundation
import Synchronization

/// Why a submission was refused; the message is shown on the page.
public struct FeatureSetupValidationError: LocalizedError, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Failures of the setup server itself. Each feature maps them to its own error.
public enum FeatureSetupFailure: Sendable, Equatable {
    case unableToStart(String)
    case startTimedOut
    case missingPort
    case serverFailed(String)
    case stopped
    case timedOut

    /// The text shared by the features that talk about a "setup server".
    public func message(service: String) -> String {
        switch self {
        case let .unableToStart(detail): return "Unable to start the local \(service) setup server. \(detail)"
        case .startTimedOut: return "The local \(service) setup server did not become ready in time."
        case .missingPort: return "The local \(service) setup server did not report a port."
        case let .serverFailed(detail): return "The local \(service) setup server failed. \(detail)"
        case .stopped: return "The \(service) setup server was stopped."
        case .timedOut: return "The \(service) setup timed out."
        }
    }
}

/// What a feature supplies to the shared setup page: its HTML, its validation,
/// and its errors. `Accepted` is the result of a successful submission.
public struct FeatureSetupForm<Accepted: Sendable>: Sendable {
    /// Submitted fields by name.
    public typealias Fields = [String: String]

    let form: @Sendable (_ error: String?, _ submitted: Fields?, _ formToken: String) -> String
    let success: @Sendable (Accepted) -> String
    let notFound: String
    let foreignSubmissionMessage: String
    let busyMessage: String
    let failure: @Sendable (FeatureSetupFailure) -> any Error
    let validate: @Sendable (Fields) async -> Result<Accepted, FeatureSetupValidationError>

    /// - Parameters:
    ///   - form: The page with the form. It must embed `formToken` in a hidden
    ///     field named `state`, and must not echo a submitted secret.
    ///   - validate: Checks a submission without changing local state: only the
    ///     caller of `waitForResult` persists the accepted one.
    public init(
        form: @escaping @Sendable (_ error: String?, _ submitted: Fields?, _ formToken: String) -> String,
        success: @escaping @Sendable (Accepted) -> String,
        notFound: String,
        foreignSubmissionMessage: String,
        busyMessage: String,
        failure: @escaping @Sendable (FeatureSetupFailure) -> any Error,
        validate: @escaping @Sendable (Fields) async -> Result<Accepted, FeatureSetupValidationError>
    ) {
        self.form = form
        self.success = success
        self.notFound = notFound
        self.foreignSubmissionMessage = foreignSubmissionMessage
        self.busyMessage = busyMessage
        self.failure = failure
        self.validate = validate
    }
}

/// The half of the setup flow a transport talks to.
public protocol FeatureSetupRequestHandler: AnyObject, Sendable {
    /// Answers one complete request. `respond` is called at most once, from
    /// any thread, and only when the connection should still be answered.
    func handle(_ request: FeatureSetupHTTP.Request, respond: @escaping @Sendable (FeatureSetupHTTP.Response) -> Void)
    /// The answer to a request over the size limit.
    var requestTooLarge: FeatureSetupHTTP.Response { get }
    /// Fails the wait for a result, unless it is already resolved.
    func fail(_ failure: FeatureSetupFailure)
    /// The feature's own error for a transport failure.
    func error(_ failure: FeatureSetupFailure) -> any Error
}

/// Routing and security rules of the setup page, independent of how the bytes
/// reach it: every transport hands each complete request to `handle`.
///
/// Every POST must carry the one-time form token embedded in the page served by
/// this process and must come from a loopback origin, so a cross-site form
/// submission from another website open in the same browser (or a DNS-rebinding
/// page) cannot plant foreign credentials.
final class FeatureSetupFlow<Accepted: Sendable>: FeatureSetupRequestHandler {
    let state = FeatureSetupState<Accepted>()
    private let formToken = FeatureSetupHTTP.makeFormToken()
    private let form: FeatureSetupForm<Accepted>

    init(form: FeatureSetupForm<Accepted>) {
        self.form = form
    }

    var requestTooLarge: FeatureSetupHTTP.Response { .init(statusCode: 413, html: form.notFound) }

    func fail(_ failure: FeatureSetupFailure) {
        state.fail(form.failure(failure))
    }

    func error(_ failure: FeatureSetupFailure) -> any Error {
        form.failure(failure)
    }

    func handle(
        _ request: FeatureSetupHTTP.Request,
        respond: @escaping @Sendable (FeatureSetupHTTP.Response) -> Void
    ) {
        guard request.path == "/" else {
            respond(.init(statusCode: 404, html: form.notFound))
            return
        }
        // A browser only sends a non-loopback Host for a DNS-rebinding page
        // whose name resolves to 127.0.0.1; such a page must not be able to
        // read the form token or submit the form.
        guard FeatureSetupHTTP.isLoopbackHost(request.headers["host"]) else {
            respond(.init(statusCode: 403, html: form.notFound))
            return
        }

        switch request.method {
        case "GET":
            respond(page(200))
        case "POST":
            let fields = FeatureSetupHTTP.parseFormURLEncoded(request.body)
            guard FeatureSetupHTTP.isLoopbackOrigin(request.headers["origin"]),
                  FeatureSetupHTTP.constantTimeEquals(fields["state"] ?? "", formToken) else {
                respond(page(403, error: form.foreignSubmissionMessage, submitted: fields))
                return
            }
            guard state.beginSubmission() else {
                respond(page(409, error: form.busyMessage, submitted: fields))
                return
            }
            let validate = form.validate
            let task = Task(name: "FeatureSetup.validate") { [weak self] in
                guard let self else { return }
                switch await validate(fields) {
                case let .success(accepted):
                    guard self.state.finishSubmission(isAccepted: true) else { return }
                    // Answer the browser before the waiter is released: the waiter
                    // stops the transport, which must not cut this response short.
                    respond(.init(statusCode: 200, html: self.form.success(accepted)))
                    self.state.deliver(accepted)
                case let .failure(error):
                    guard self.state.finishSubmission(isAccepted: false) else { return }
                    respond(self.page(200, error: error.message, submitted: fields))
                }
            }
            state.setSubmissionTask(task)
        default:
            respond(page(405))
        }
    }

    private func page(_ statusCode: Int, error: String? = nil, submitted: [String: String]? = nil) -> FeatureSetupHTTP.Response {
        .init(statusCode: statusCode, html: form.form(error, submitted, formToken))
    }
}

/// Which submission wins the setup page. The first outcome resolves the wait;
/// every later one is ignored, so nothing is persisted after a stop or a timeout.
final class FeatureSetupState<Accepted: Sendable>: Sendable {
    private struct Flags: Sendable {
        var isResolved = false
        var isStopped = false
        var isValidating = false
        var submissionTask: Task<Void, Never>?
    }

    private let flags = Mutex(Flags())
    private let outcome = FeatureSingleResumeBox<Accepted>()

    func value() async throws -> Accepted {
        try await withCheckedThrowingContinuation { outcome.attach($0) }
    }

    func deliver(_ accepted: Accepted) {
        outcome.resume(returning: accepted)
    }

    func fail(_ error: any Error) {
        let isFirst = flags.withLock { flags -> Bool in
            defer { flags.isResolved = true }
            return !flags.isResolved
        }
        if isFirst { outcome.resume(throwing: error) }
    }

    /// Starts at most one validation at a time: the transport may receive
    /// simultaneous POSTs, while the validation itself runs asynchronously.
    func beginSubmission() -> Bool {
        flags.withLock { flags in
            guard !flags.isStopped, !flags.isResolved, !flags.isValidating else { return false }
            flags.isValidating = true
            return true
        }
    }

    /// Keeps the validation owned by the server. If the stop won the small race
    /// between `beginSubmission` and the task creation, the task is cancelled
    /// immediately instead of outliving the flow.
    func setSubmissionTask(_ task: Task<Void, Never>) {
        let isLate = flags.withLock { flags -> Bool in
            guard !flags.isStopped, flags.isValidating else { return true }
            flags.submissionTask = task
            return false
        }
        if isLate { task.cancel() }
    }

    /// Ends the active validation and says whether its outcome still counts. An
    /// accepted one resolves the flow, and `deliver` must follow; a refused one
    /// permits a new POST.
    func finishSubmission(isAccepted: Bool) -> Bool {
        flags.withLock { flags in
            flags.isValidating = false
            flags.submissionTask = nil
            guard !flags.isStopped, !flags.isResolved else { return false }
            flags.isResolved = isAccepted
            return true
        }
    }

    func stop() {
        let task = flags.withLock { flags -> Task<Void, Never>? in
            flags.isStopped = true
            flags.isValidating = false
            defer { flags.submissionTask = nil }
            return flags.submissionTask
        }
        task?.cancel()
        fail(CancellationError())
    }
}
