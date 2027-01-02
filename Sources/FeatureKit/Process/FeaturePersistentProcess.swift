import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A session-scoped subprocess for a feature that explicitly supports
/// `FeaturePersistentService` (`--serve`).
///
/// The actor owns the process and all pipe endpoints. Requests are serialized,
/// stdout and stderr are drained concurrently, and an EOF/child exit invalidates
/// only this session so the next request can start a clean child. There is no
/// global registry or on-disk state.
public actor FeaturePersistentProcess {
    static let maximumResponseFrameBytes = FeaturePersistentWire.maximumResponseFrameBytes
    private static let maximumDiagnosticBytes = 65_536
    /// When the exit of the child is observed before its stdout reached EOF, how
    /// long the reader may still deliver the child's last events before
    /// `.processEnded` is reported anyway (a grandchild can keep the pipe open).
    private static let exitDrainGrace: Duration = .seconds(2)
    /// How long a child that was asked to cancel a request may take to answer it
    /// before it is closed.
    private static let cancellationGrace: Duration = .seconds(2)

    private let executableURL: URL
    private let workingDirectory: URL?
    private let environment: [String: String]?
    let eventHandler: (@Sendable (FeaturePersistentProcessEvent) -> Void)?

    var process: Process?
    var inputHandle: FileHandle?
    var outputHandle: FileHandle?
    var errorHandle: FileHandle?
    var stdoutReader: Task<Void, Never>?
    var stderrReader: Task<Void, Never>?
    var generation: UUID?
    var stdoutBuffer = Data()
    private var stderrTail = Data()

    var pendingResponse: PendingResponse?
    /// The child (generation) whose end the `eventHandler` has not been told yet.
    /// Cleared when `.processEnded` is delivered, which also stops further events
    /// of that child, so `.processEnded` is the last thing it reports.
    var pendingEndNotice: UUID?
    private var activeRequest: ActiveRequest?
    private var requestWaiters: [RequestWaiter] = []
    private var isClosing = false

    /// The request in flight, which the others wait for.
    private struct ActiveRequest {
        let id = UUID()
        /// `false` for a request that may never end, such as a tool list that
        /// waits for the user to answer a dialog of the system.
        let hasTimeout: Bool
    }

    private struct RequestWaiter {
        let id = UUID()
        /// `nil` when the request has no limit.
        let timeout: TimeInterval?
        /// Resumed with `false` when the wait took too long.
        let continuation: CheckedContinuation<Bool, Never>
    }

    struct PendingResponse {
        /// How much of the request the child can have seen.
        enum Delivery {
            case notStarted
            case writing
            case written
        }

        let id: UUID
        let continuation: CheckedContinuation<Data, Error>
        var delivery = Delivery.notStarted
        /// The caller gave up: whatever answers the request is discarded.
        var isCancelled = false
    }

    /// A cancelled request that leaves the child usable: it answered in time, or
    /// never received the request. `response` turns it into `requestCancelled`.
    struct SettledCancellation: Error {}

    private static let requestCancelled = FeaturePersistentProcessError(
        kind: .closed,
        message: "Feature persistent request was cancelled."
    )

    /// Reader tasks must not retain their owner for the lifetime of the child;
    /// otherwise the actor and its task properties form a cycle and `deinit`
    /// can never close an abandoned session.
    final class WeakOwner: Sendable {
        weak let value: FeaturePersistentProcess?

        init(_ value: FeaturePersistentProcess) {
            self.value = value
        }
    }

    /// Creates a client for the `--serve` executable at `executableURL`.
    ///
    /// `eventHandler`, when set, receives every `FeaturePersistentEvent` the
    /// child emits, in order, and `.processEnded` once per child when it exits,
    /// closes stdout, or is closed by this session. It runs synchronously on this
    /// actor's executor, so it must return quickly and hand the work off. Without
    /// a handler event lines are skipped, exactly as a host that predates events
    /// skips them; events never affect the request in flight.
    public init(
        executableURL: URL,
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        eventHandler: (@Sendable (FeaturePersistentProcessEvent) -> Void)? = nil
    ) {
        self.executableURL = executableURL.standardizedFileURL
        self.workingDirectory = workingDirectory?.standardizedFileURL
        self.environment = environment
        self.eventHandler = eventHandler
    }

    deinit {
        stdoutReader?.cancel()
        stderrReader?.cancel()
        FeatureProcessDescriptors.closeQuietly(inputHandle)
        FeatureProcessDescriptors.closeQuietly(outputHandle)
        FeatureProcessDescriptors.closeQuietly(errorHandle)
        if let process, process.isRunning {
            FeatureProcessTreeSupervisor.terminateImmediately(process)
        }
        if pendingEndNotice != nil {
            eventHandler?(.processEnded)
        }
    }

    /// The PID of the currently connected feature process, exposed primarily
    /// for diagnostics and deterministic lifecycle tests.
    public var processIdentifier: Int32? {
        guard let process, process.isRunning else {
            return nil
        }
        return process.processIdentifier
    }

    /// Sends one request and returns the exact response bytes from the
    /// equivalent one-shot feature command.
    ///
    /// `timeout` starts when the request is sent, after the ones before it. Only
    /// behind a request without a timeout, which may never end, does it bound the
    /// wait too: the request then fails with `.timedOut` and the child, busy with
    /// the other one, is left alone.
    ///
    /// Cancelling the caller asks the child to cancel the request and waits up to
    /// two seconds for its answer, which is discarded: a child that answers stays
    /// alive, with the connections it holds, and one that does not is closed.
    public func response(to request: FeaturePersistentRequest, timeout: TimeInterval? = nil) async throws -> Data {
        try await response(to: request, timeout: timeout, startingProcess: true)
    }

    /// Sends one request like ``response(to:timeout:)``, and, when
    /// `startingProcess` is `false`, only if the child is already running: a
    /// session whose child never started, or exited, fails with a `.closed`
    /// transport error instead of starting a new one. For a request that is
    /// meaningful only to the child that is there (to stop what it is doing, say)
    /// and not worth a start; `startingProcess: true` is the other overload.
    public func response(
        to request: FeaturePersistentRequest,
        timeout: TimeInterval? = nil,
        startingProcess: Bool
    ) async throws -> Data {
        guard !isClosing else {
            throw transportError(kind: .closed, message: "Feature persistent session is closing.")
        }

        try await acquireRequestSlot(timeout: timeout.flatMap { $0 > 0 ? $0 : nil })
        defer { releaseRequestSlot() }
        guard !isClosing else {
            throw transportError(kind: .closed, message: "Feature persistent session is closing.")
        }
        try Task.checkCancellation()

        do {
            return try await exchange(request, timeout: timeout, canStartProcess: startingProcess)
        } catch is SettledCancellation {
            throw Self.requestCancelled
        } catch {
            if shouldInvalidate(after: error) {
                await closeCurrentProcess(
                    failure: transportError(
                        kind: .closed,
                        message: "Feature persistent session was reset after a transport failure."
                    )
                )
            }
            throw error
        }
    }

    /// Gracefully asks an idle feature process to stop, then closes every pipe
    /// and force-terminates it if it did not exit. An in-flight request is
    /// interrupted instead of waiting forever during session teardown.
    public func shutdown() async {
        guard !isClosing else {
            return
        }
        isClosing = true

        guard process != nil, activeRequest == nil else {
            await closeCurrentProcess(
                failure: transportError(kind: .closed, message: "Feature persistent session closed.")
            )
            return
        }

        let request = FeaturePersistentRequest(operation: .shutdown)
        _ = try? await exchange(request, timeout: 3, canStartProcess: false)
        await closeCurrentProcess(failure: transportError(kind: .closed, message: "Feature persistent session closed."))
    }

    private func acquireRequestSlot(timeout: TimeInterval?) async throws {
        guard activeRequest != nil else {
            activeRequest = ActiveRequest(hasTimeout: timeout != nil)
            return
        }
        let acquired = await withCheckedContinuation { continuation in
            let waiter = RequestWaiter(timeout: timeout, continuation: continuation)
            requestWaiters.append(waiter)
            limitWait(of: waiter)
        }
        guard acquired else {
            throw FeaturePersistentProcessError(
                kind: .timedOut,
                message: "Feature persistent session is busy with another request."
            )
        }
    }

    private func releaseRequestSlot() {
        guard !requestWaiters.isEmpty else {
            activeRequest = nil
            return
        }
        let next = requestWaiters.removeFirst()
        activeRequest = ActiveRequest(hasTimeout: next.timeout != nil)
        requestWaiters.forEach(limitWait(of:))
        next.continuation.resume(returning: true)
    }

    /// Gives up on `waiter` when its timeout passes behind the same request, if
    /// that request has no timeout of its own to end it.
    private func limitWait(of waiter: RequestWaiter) {
        guard let timeout = waiter.timeout, let activeRequest, !activeRequest.hasTimeout else {
            return
        }
        Task(name: "Persistent feature request wait") { [weak self, waiterID = waiter.id, activeID = activeRequest.id] in
            try? await Task.sleep(for: .seconds(timeout))
            await self?.giveUpWaiting(waiterID, behind: activeID)
        }
    }

    private func giveUpWaiting(_ waiterID: UUID, behind activeID: UUID) {
        guard activeRequest?.id == activeID,
              let index = requestWaiters.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        requestWaiters.remove(at: index).continuation.resume(returning: false)
    }

    private func exchange(
        _ request: FeaturePersistentRequest,
        timeout: TimeInterval?,
        canStartProcess: Bool = true
    ) async throws -> Data {
        try await ensureProcess(canStartProcess: canStartProcess)
        guard let generation else {
            throw transportError(kind: .unavailable, message: "Feature process did not start.")
        }

        stderrTail.removeAll(keepingCapacity: true)
        let payload = try FeatureProcessProtocol.renderJSON(request)
        let framedPayload = payload + Data("\n".utf8)

        if let timeout, timeout > 0 {
            do {
                return try await withThrowingTaskGroup(of: Data?.self) { group in
                    group.addTask { [self] in
                        try await self.sendAndAwait(
                            requestID: request.id,
                            payload: framedPayload,
                            generation: generation
                        )
                    }
                    group.addTask { [self] in
                        do {
                            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                        } catch {
                            // The request ended, or its caller was cancelled:
                            // `sendAndAwait` settles both.
                            return nil
                        }
                        let timedOut = FeaturePersistentProcessError(
                            kind: .timedOut,
                            message: "Feature persistent request timed out."
                        )
                        // Ends the request before the group is cancelled, so a
                        // timeout never waits for the child to cancel it.
                        await self.failPendingRequest(id: request.id, error: timedOut)
                        throw timedOut
                    }
                    defer { group.cancelAll() }
                    for try await case let response? in group {
                        return response
                    }
                    throw self.transportError(
                        kind: .closed,
                        message: "Feature persistent request ended without a response."
                    )
                }
            } catch let error as FeaturePersistentProcessError where error.kind == .timedOut {
                throw transportError(kind: .timedOut, message: error.message)
            }
        }

        return try await sendAndAwait(requestID: request.id, payload: framedPayload, generation: generation)
    }

    private func ensureProcess(canStartProcess: Bool) async throws {
        if canStartProcess, isClosing {
            throw transportError(kind: .closed, message: "Feature persistent session is closing.")
        }
        if let process, process.isRunning, generation != nil {
            return
        }
        guard canStartProcess else {
            throw transportError(kind: .closed, message: "Feature persistent process is no longer running.")
        }
        await closeCurrentProcess(
            failure: transportError(kind: .closed, message: "Feature process exited before the request started.")
        )
        guard !isClosing else {
            throw transportError(kind: .closed, message: "Feature persistent session is closing.")
        }
        try startProcess()
    }

    private func startProcess() throws {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        FeatureProcessDescriptors.ignoreSIGPIPEOnce()

        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["--serve"]
        process.currentDirectoryURL = workingDirectory
        if let environment {
            process.environment = environment
        }

        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let newGeneration = UUID()
        let monitor = FeatureProcessExitMonitor { [weak self] exitCode in
            Task(name: "Persistent feature process exit") {
                await self?.processExited(exitCode: exitCode, generation: newGeneration)
            }
        }
        monitor.install(on: process)

        do {
            try FeatureProcessLauncher.run(process)
        } catch {
            process.terminationHandler = nil
            throw error
        }
        monitor.startMonitoring(processID: process.processIdentifier)

        let inputHandle = inputPipe.fileHandleForWriting
        let outputHandle = outputPipe.fileHandleForReading
        let errorHandle = errorPipe.fileHandleForReading
        FeatureProcessDescriptors.makeNonBlocking(inputHandle)
        FeatureProcessDescriptors.makeNonBlocking(outputHandle)
        FeatureProcessDescriptors.makeNonBlocking(errorHandle)

        self.process = process
        self.inputHandle = inputHandle
        self.outputHandle = outputHandle
        self.errorHandle = errorHandle
        self.generation = newGeneration
        self.pendingEndNotice = newGeneration
        self.stdoutBuffer.removeAll(keepingCapacity: true)
        self.stderrTail.removeAll(keepingCapacity: true)

        let weakOwner = WeakOwner(self)
        stdoutReader = Task.detached(name: "Persistent feature stdout reader") {
            await Self.readLoop(
                descriptor: outputHandle.fileDescriptor,
                stream: .stdout,
                owner: weakOwner,
                generation: newGeneration
            )
        }
        stderrReader = Task.detached(name: "Persistent feature stderr reader") {
            await Self.readLoop(
                descriptor: errorHandle.fileDescriptor,
                stream: .stderr,
                owner: weakOwner,
                generation: newGeneration
            )
        }
        #else
        throw transportError(kind: .unavailable, message: "Persistent feature processes are unavailable on this platform.")
        #endif
    }

    private func sendAndAwait(requestID: UUID, payload: Data, generation: UUID) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pendingResponse == nil else {
                    continuation.resume(throwing: transportError(
                        kind: .closed,
                        message: "Feature persistent request serialization was violated."
                    ))
                    return
                }
                guard !Task.isCancelled else {
                    continuation.resume(throwing: SettledCancellation())
                    return
                }
                pendingResponse = PendingResponse(id: requestID, continuation: continuation)
                Task(name: "Persistent feature request write") { [weak self] in
                    await self?.writeRequest(id: requestID, payload: payload, generation: generation)
                }
            }
        } onCancel: {
            Task(name: "Persistent feature request cancellation") { [weak self] in
                await self?.cancelPendingRequest(id: requestID, generation: generation)
            }
        }
    }

    private func writeRequest(id: UUID, payload: Data, generation: UUID) async {
        // Cancelled before its first byte: the child never hears about it.
        guard pendingResponse?.id == id else {
            return
        }
        pendingResponse?.delivery = .writing
        do {
            try await writePayload(payload, generation: generation)
        } catch {
            failPendingRequest(
                id: id,
                error: transportError(
                    kind: .closed,
                    message: "Unable to write to feature persistent process: \(error.localizedDescription)"
                )
            )
            return
        }
        guard pendingResponse?.id == id else {
            return
        }
        pendingResponse?.delivery = .written
        if pendingResponse?.isCancelled == true {
            await writeCancellation(ofRequest: id, generation: generation)
        }
    }

    /// The caller of the request `id` was cancelled. The slot stays taken until
    /// the child answers the request, or is closed because it did not in time.
    private func cancelPendingRequest(id: UUID, generation: UUID) async {
        guard let pending = pendingResponse, pending.id == id, !pending.isCancelled else {
            return
        }
        guard !isClosing else {
            failPendingRequest(id: id, error: Self.requestCancelled)
            return
        }
        guard pending.delivery != .notStarted else {
            failPendingRequest(id: id, error: SettledCancellation())
            return
        }
        pendingResponse?.isCancelled = true
        Task(name: "Persistent feature cancellation grace") { [weak self] in
            try? await Task.sleep(for: Self.cancellationGrace)
            await self?.failPendingRequest(id: id, error: Self.requestCancelled)
        }
        // A request still being written is followed by its cancellation in
        // `writeRequest`: the two frames must not mix.
        if pending.delivery == .written {
            await writeCancellation(ofRequest: id, generation: generation)
        }
    }

    /// A failed write is not reported: the request is then answered, or ends
    /// with the grace of the cancellation.
    private func writeCancellation(ofRequest id: UUID, generation: UUID) async {
        guard let frame = try? FeatureProcessProtocol.renderJSON(
            FeaturePersistentRequest(id: id, operation: .cancel)
        ) else {
            return
        }
        try? await writePayload(frame + Data("\n".utf8), generation: generation, whilePending: id)
    }

    func streamClosed(_ stream: OutputStreamKind, generation: UUID) {
        guard self.generation == generation else {
            return
        }
        guard stream == .stdout else {
            return
        }
        failCurrentRequest(
            transportError(kind: .closed, message: "Feature persistent process closed stdout unexpectedly.")
        )
        // EOF comes after every byte the child wrote, so every event it emitted
        // has been delivered by now.
        deliverProcessEnded(generation: generation)
    }

    func streamFailed(_ stream: OutputStreamKind, message: String, generation: UUID) {
        guard self.generation == generation else {
            return
        }
        if stream == .stderr {
            appendDiagnostic(Data(message.utf8))
            return
        }
        failCurrentRequest(
            transportError(kind: .closed, message: "Feature persistent stdout reader failed: \(message)")
        )
        deliverProcessEnded(generation: generation)
    }

    private func processExited(exitCode: Int32, generation: UUID) {
        guard self.generation == generation else {
            return
        }
        failCurrentRequest(
            transportError(
                kind: .closed,
                message: "Feature persistent process exited unexpectedly with status \(exitCode)."
            )
        )
        scheduleProcessEndedNotice(generation: generation)
    }

    /// The exit can be observed while the child's last output is still unread. The
    /// stdout EOF that follows is the ordered end signal (`streamClosed`); this
    /// only bounds the wait for it.
    private func scheduleProcessEndedNotice(generation: UUID) {
        guard pendingEndNotice == generation, eventHandler != nil else {
            return
        }
        Task(name: "Persistent feature end notice") { [weak self] in
            try? await Task.sleep(for: Self.exitDrainGrace)
            await self?.deliverProcessEnded(generation: generation)
        }
    }

    /// Reports `.processEnded` for `generation` at most once.
    func deliverProcessEnded(generation: UUID) {
        guard pendingEndNotice == generation else {
            return
        }
        pendingEndNotice = nil
        eventHandler?(.processEnded)
    }

    private func failPendingRequest(id: UUID, error: Error) {
        guard pendingResponse?.id == id else {
            return
        }
        failCurrentRequest(error)
    }

    /// A cancelled request always ends with the error of its cancellation.
    func failCurrentRequest(_ error: Error) {
        let pending = pendingResponse
        pendingResponse = nil
        pending?.continuation.resume(throwing: pending?.isCancelled == true ? Self.requestCancelled : error)
    }

    func appendDiagnostic(_ chunk: Data) {
        stderrTail.append(chunk)
        if stderrTail.count > Self.maximumDiagnosticBytes {
            stderrTail = Data(stderrTail.suffix(Self.maximumDiagnosticBytes))
        }
    }

    func transportError(
        kind: FeaturePersistentProcessError.Kind,
        message: String
    ) -> FeaturePersistentProcessError {
        FeaturePersistentProcessError(
            kind: kind,
            message: message,
            stderr: String(decoding: stderrTail, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
