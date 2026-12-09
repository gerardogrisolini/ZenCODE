import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// DAP over the adapter's stdin and stdout.
final class StdioDAPTransport: DAPTransport {
    private let process: SpawnedProcess

    init(process: SpawnedProcess) {
        self.process = process
    }

    var incoming: AsyncStream<Data> { process.stdout }

    func send(_ data: Data) throws {
        try process.write(data)
    }

    func close() {
        process.closeStdin()
    }
}

/// Loopback-only policy for TCP adapters.
enum LoopbackPolicy {
    static let defaultHost = "127.0.0.1"

    /// Returns the numeric loopback address for `host`, or throws.
    static func validate(_ host: String?) throws -> String {
        let value = (host ?? defaultHost).trimmingCharacters(in: .whitespaces).lowercased()
        switch value {
        case "127.0.0.1", "localhost": return "127.0.0.1"
        case "::1", "[::1]": return "::1"
        default:
            throw DebugToolsError.invalidArgument(
                "TCP debug adapters are allowed only on loopback (127.0.0.1 or ::1), not '\(host ?? "")'."
            )
        }
    }

    /// Asks the kernel for a free loopback port. The port is released before
    /// the adapter binds it, so the caller must tolerate a rare collision.
    static func freePort() throws -> Int {
        let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValueCompat), 0)
        guard descriptor >= 0 else { throw DebugToolsError.transport("unable to create a socket.") }
        defer { _ = close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0 else { throw DebugToolsError.transport("unable to reserve a loopback port.") }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard named == 0 else { throw DebugToolsError.transport("unable to read the reserved port.") }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}

/// DAP over a TCP connection to a loopback address.
final class TCPDAPTransport: DAPTransport {
    let incoming: AsyncStream<Data>
    private let descriptor: Mutex<Int32?>

    /// Connects to `host:port`, retrying while the adapter is still starting.
    static func dial(host: String?, port: Int, timeout: Double) async throws -> TCPDAPTransport {
        let address = try LoopbackPolicy.validate(host)
        guard (1 ... 65_535).contains(port) else {
            throw DebugToolsError.invalidArgument("port must be between 1 and 65535.")
        }
        let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        var lastError = "connection refused"
        while true {
            do {
                return TCPDAPTransport(descriptor: try openSocket(address: address, port: port))
            } catch {
                lastError = error.localizedDescription
            }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        throw DebugToolsError.transport("unable to connect to the adapter on \(address) port \(port): \(lastError)")
    }

    private static func openSocket(address: String, port: Int) throws -> Int32 {
        let isV6 = address.contains(":")
        let descriptor = socket(isV6 ? AF_INET6 : AF_INET, Int32(SOCK_STREAM.rawValueCompat), 0)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        ProcessIO.setCloseOnExec(descriptor)
        let result: Int32
        if isV6 {
            var socketAddress = sockaddr_in6()
            socketAddress.sin6_family = sa_family_t(AF_INET6)
            socketAddress.sin6_port = UInt16(port).bigEndian
            _ = inet_pton(AF_INET6, address, &socketAddress.sin6_addr)
            result = withUnsafePointer(to: &socketAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var socketAddress = sockaddr_in()
            socketAddress.sin_family = sa_family_t(AF_INET)
            socketAddress.sin_port = UInt16(port).bigEndian
            socketAddress.sin_addr.s_addr = inet_addr(address)
            result = withUnsafePointer(to: &socketAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard result == 0 else {
            let code = errno
            ProcessIO.closeDescriptor(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .ECONNREFUSED)
        }
        return descriptor
    }

    private init(descriptor: Int32) {
        self.descriptor = Mutex(descriptor)
        self.incoming = AsyncStream<Data>(bufferingPolicy: .unbounded) { continuation in
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let count = buffer.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, 0) }
                    if count > 0 {
                        continuation.yield(Data(buffer[0 ..< count]))
                    } else if count == -1, errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                continuation.finish()
            }
        }
    }

    func send(_ data: Data) throws {
        try descriptor.withLock { descriptor in
            guard let descriptor else { throw POSIXError(.EPIPE) }
            try ProcessIO.writeAll(descriptor, data)
        }
    }

    func close() {
        descriptor.withLock { descriptor in
            if let open = descriptor {
                _ = shutdown(open, Int32(SHUT_RDWR))
                ProcessIO.closeDescriptor(open)
                descriptor = nil
            }
        }
    }
}

#if canImport(Darwin)
private extension Int32 {
    var rawValueCompat: Int32 { self }
}
#else
private extension __socket_type {
    var rawValueCompat: Int32 { Int32(rawValue) }
}
#endif
