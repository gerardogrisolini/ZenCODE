//
//  ZenCronSessionLink.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//
//  What the two sides of a scheduled run say to each other (`ZenCronSession`),
//  and the system calls they wait with.
//

#if os(macOS)
import Darwin
import Foundation

/// The private socket between the `zen` that cron started and the one that
/// launchd started in the login session.
///
/// 1. cron's side sends the ``Request`` together with its standard input,
///    output and error, as descriptors: the run then writes to cron itself, and
///    nothing is copied.
/// 2. After that, each byte it sends is the number of a signal to forward.
/// 3. The other side answers with one ``Reply`` and closes.
///
/// Either side knows from the end of the connection that the other is gone,
/// however it ended.
enum ZenCronSessionLink {
    struct Request: Codable {
        let arguments: [String]
        let environment: [String: String]
        let workingDirectory: String
    }

    enum Reply: Codable {
        /// The status `waitpid` gave for the run.
        case ended(Int32)
        case notStarted(String)
    }

    struct Failure: LocalizedError {
        let step: String
        let code: Int32

        init(_ step: String, code: Int32 = errno) {
            self.step = step
            self.code = code
        }

        var errorDescription: String? { "\(step): \(String(cString: strerror(code)))" }
    }

    static let standardStreams = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO]

    // MARK: - Connection

    /// A listening socket at `path`, in a directory only the user can enter.
    static func listen(at path: String) throws -> Int32 {
        let descriptor = try makeSocket()
        guard try withAddress(path, { Darwin.bind(descriptor, $0, $1) }) == 0,
              Darwin.listen(descriptor, 1) == 0 else {
            let failure = Failure("the socket \(path) cannot be created")
            close(descriptor)
            throw failure
        }
        return descriptor
    }

    static func accept(from listener: Int32) throws -> Int32 {
        let descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { throw Failure("accept") }
        return try prepared(descriptor)
    }

    static func connect(to path: String) throws -> Int32 {
        let descriptor = try makeSocket()
        guard try withAddress(path, { Darwin.connect(descriptor, $0, $1) }) == 0 else {
            let failure = Failure("connect")
            close(descriptor)
            throw failure
        }
        return try prepared(descriptor)
    }

    private static func makeSocket() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure("socket") }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        return descriptor
    }

    /// Refuses a peer that is another user: the directory of the socket already
    /// keeps the others out.
    private static func prepared(_ descriptor: Int32) throws -> Int32 {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var user = uid_t()
        var group = gid_t()
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid() else {
            close(descriptor)
            throw Failure("the other side of the socket is another user", code: EPERM)
        }
        return descriptor
    }

    private static func withAddress(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) throws -> Int32 {
        var address = sockaddr_un()
        let name = path.utf8CString.map(UInt8.init(bitPattern:))
        guard name.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw Failure(path, code: ENAMETOOLONG)
        }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    // MARK: - Messages

    static func send(_ request: Request, streams: [Int32], to connection: Int32) throws {
        let data = try JSONEncoder().encode(request)
        // The descriptors travel with the length.
        var length = UInt32(data.count).bigEndian
        var control = ControlMessage(descriptors: streams)
        let sent = withUnsafeMutableBytes(of: &length) { control.send($0, to: connection) }
        guard sent == MemoryLayout<UInt32>.size else { throw Failure("sendmsg") }
        try write(data, to: connection)
    }

    /// The request and the three standard streams, which the caller closes.
    static func receiveRequest(from connection: Int32) throws -> (request: Request, streams: [Int32]) {
        var length = UInt32()
        var control = ControlMessage(descriptors: standardStreams.map { _ in -1 })
        let received = withUnsafeMutableBytes(of: &length) { control.receive($0, from: connection) }
        let streams = control.descriptors.filter { $0 >= 0 }
        do {
            guard received == MemoryLayout<UInt32>.size, streams.count == standardStreams.count else {
                throw Failure("recvmsg", code: received < 0 ? errno : ECONNRESET)
            }
            for stream in streams { _ = fcntl(stream, F_SETFD, FD_CLOEXEC) }
            let data = try read(count: Int(UInt32(bigEndian: length)), from: connection)
            return (try JSONDecoder().decode(Request.self, from: data), streams)
        } catch {
            streams.forEach { close($0) }
            throw error
        }
    }

    static func send(_ reply: Reply, to connection: Int32) throws {
        try write(JSONEncoder().encode(reply), to: connection)
    }

    /// `nil` when the other side is gone without an answer.
    static func receiveReply(from connection: Int32) -> Reply? {
        guard let data = try? read(count: nil, from: connection) else { return nil }
        return try? JSONDecoder().decode(Reply.self, from: data)
    }

    static func forward(_ signal: Int32, to connection: Int32) {
        try? write(Data([UInt8(signal)]), to: connection)
    }

    /// The signals that arrived, `nil` at the end of the connection.
    static func receiveSignals(from connection: Int32) -> [Int32]? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = retrying { Darwin.read(connection, &bytes, bytes.count) }
        return count > 0 ? bytes[..<count].map(Int32.init) : nil
    }

    private static func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = retrying {
                    Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                }
                guard count > 0 else { throw Failure("write") }
                offset += count
            }
        }
    }

    /// Exactly `count` bytes, or everything up to the end of the connection.
    private static func read(count: Int?, from descriptor: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while count.map({ data.count < $0 }) ?? true {
            let wanted = min(buffer.count, count.map { $0 - data.count } ?? buffer.count)
            let received = retrying { Darwin.read(descriptor, &buffer, wanted) }
            guard received >= 0 else { throw Failure("read") }
            guard received > 0 else {
                guard count == nil else { throw Failure("read", code: ECONNRESET) }
                break
            }
            data.append(contentsOf: buffer[..<received])
        }
        return data
    }

    fileprivate static func retrying(_ call: () -> Int) -> Int {
        while true {
            let result = call()
            if result >= 0 || errno != EINTR { return result }
        }
    }
}

/// An `SCM_RIGHTS` control message. The `CMSG_*` macros are not importable; on
/// Darwin the descriptors follow the 12 bytes of `cmsghdr` directly.
private struct ControlMessage {
    private static let headerSize = MemoryLayout<cmsghdr>.size
    private var buffer: [UInt8]

    init(descriptors: [Int32]) {
        let size = Self.headerSize + descriptors.count * MemoryLayout<Int32>.size
        buffer = [UInt8](repeating: 0, count: size)
        buffer.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(
                of: cmsghdr(cmsg_len: socklen_t(size), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS),
                as: cmsghdr.self
            )
            for (index, descriptor) in descriptors.enumerated() {
                bytes.storeBytes(
                    of: descriptor,
                    toByteOffset: Self.headerSize + index * MemoryLayout<Int32>.size,
                    as: Int32.self
                )
            }
        }
    }

    var descriptors: [Int32] {
        buffer.withUnsafeBytes { bytes in
            stride(from: Self.headerSize, to: bytes.count, by: MemoryLayout<Int32>.size).map {
                bytes.loadUnaligned(fromByteOffset: $0, as: Int32.self)
            }
        }
    }

    mutating func send(_ payload: UnsafeMutableRawBufferPointer, to socket: Int32) -> Int {
        withMessage(payload) { message in
            ZenCronSessionLink.retrying { sendmsg(socket, &message, 0) }
        }
    }

    mutating func receive(_ payload: UnsafeMutableRawBufferPointer, from socket: Int32) -> Int {
        withMessage(payload) { message in
            ZenCronSessionLink.retrying { recvmsg(socket, &message, MSG_WAITALL) }
        }
    }

    private mutating func withMessage(
        _ payload: UnsafeMutableRawBufferPointer,
        _ body: (inout msghdr) -> Int
    ) -> Int {
        var vector = iovec(iov_base: payload.baseAddress, iov_len: payload.count)
        return withUnsafeMutablePointer(to: &vector) { vector in
            buffer.withUnsafeMutableBytes { control in
                var message = msghdr()
                message.msg_iov = vector
                message.msg_iovlen = 1
                message.msg_control = control.baseAddress
                message.msg_controllen = socklen_t(control.count)
                return body(&message)
            }
        }
    }
}

/// Waits for signals, descriptors and the end of a process in one thread.
final class ZenCronSessionEvents {
    enum Event: Equatable {
        case signal(Int32)
        case readable(Int32)
        case processEnded
        case timeout
    }

    private let queue: Int32

    init() throws {
        queue = kqueue()
        guard queue >= 0 else { throw ZenCronSessionLink.Failure("kqueue") }
        _ = fcntl(queue, F_SETFD, FD_CLOEXEC)
    }

    deinit { close(queue) }

    /// From here on `signal` only arrives as an event. One that was ignored, for
    /// example under `nohup`, stays ignored.
    func watch(signal number: Int32) {
        let ignored = unsafeBitCast(SIG_IGN, to: Int.self)
        guard unsafeBitCast(signal(number, SIG_IGN), to: Int.self) != ignored else { return }
        add(filter: EVFILT_SIGNAL, identifier: UInt(number))
    }

    func watch(readable descriptor: Int32) {
        add(filter: EVFILT_READ, identifier: UInt(descriptor))
    }

    func stopWatching(readable descriptor: Int32) {
        add(filter: EVFILT_READ, identifier: UInt(descriptor), flags: EV_DELETE)
    }

    /// `false` when `process` is already ending, and no event will say so.
    func watch(endOf process: pid_t) -> Bool {
        add(filter: EVFILT_PROC, identifier: UInt(process), filterFlags: UInt32(NOTE_EXIT))
    }

    /// The next event, or `timeout` when `seconds` are over.
    func next(within seconds: Int? = nil) -> Event {
        var event = kevent()
        var count: Int32
        repeat {
            if let seconds {
                var limit = timespec(tv_sec: seconds, tv_nsec: 0)
                count = kevent(queue, nil, 0, &event, 1, &limit)
            } else {
                count = kevent(queue, nil, 0, &event, 1, nil)
            }
        } while count < 0 && errno == EINTR
        guard count > 0 else { return .timeout }
        switch Int32(event.filter) {
        case EVFILT_SIGNAL: return .signal(Int32(event.ident))
        case EVFILT_READ: return .readable(Int32(event.ident))
        default: return .processEnded
        }
    }

    @discardableResult
    private func add(filter: Int32, identifier: UInt, flags: Int32 = EV_ADD, filterFlags: UInt32 = 0) -> Bool {
        var change = kevent(
            ident: identifier, filter: Int16(filter), flags: UInt16(flags),
            fflags: filterFlags, data: 0, udata: nil
        )
        return kevent(queue, &change, 1, nil, 0, nil) == 0
    }
}
#endif
