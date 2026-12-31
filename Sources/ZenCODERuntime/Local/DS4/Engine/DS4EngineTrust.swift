//
//  DS4EngineTrust.swift
//  ZenCODE
//
//  Which engine libraries this process may load, and the only `dlopen` of one.
//
//  On macOS zen has the `disable-library-validation` entitlement (see
//  `ZenCodeSigning.entitlements`), and the engine is a file the user can write:
//  code in a replaced library would read what the Keychain gives to zen. A zen
//  signed with a certificate therefore loads only a library signed with the
//  same one. The check covers a private copy of the file, and dyld loads that
//  copy.
//

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if os(macOS)
import Security
#endif

enum DS4EngineTrustError: LocalizedError, Equatable, Sendable {
    /// This zen does not load the library at `path`.
    case refused(path: String, reason: String)
    /// This zen loads no library: its own signature cannot be established.
    case unverifiable(reason: String)
    case loadFailed(reason: String)

    var errorDescription: String? {
        switch self {
        case let .refused(path, reason):
            return "ZenCODE did not load the DS4 engine \(path): \(reason). This zen is signed with a "
                + "certificate and loads only an engine signed with the same one, because a replaced "
                + "library would read what the Keychain gives to zen. Run `zen --setup`, open "
                + "\"DS4 local runtime\" and either choose \"Manage DS4 models\", then Done, to sign the "
                + "engine built before, or \"Rebuild the DS4 engine\" to compile and sign it again."
        case let .unverifiable(reason):
            return "ZenCODE did not load the DS4 engine: it cannot establish how this zen is signed "
                + "(\(reason)). The DS4 engine works with a zen installed by Scripts/install.sh or signed "
                + "ad hoc, as a build of swift build is."
        case let .loadFailed(reason):
            return "The DS4 engine library cannot be loaded: \(reason)"
        }
    }
}

/// What an engine library must be signed with to be loaded.
enum DS4EngineTrust: Equatable, Sendable {
    /// Any library: Linux, and a zen signed ad hoc, which has no identity of
    /// its own to protect.
    case anyLibrary
    /// The certificate of this SHA-1, the one zen is signed with.
    case signedWith(certificate: String)
    /// No library: how zen is signed cannot be established.
    case nothing(reason: String)

    /// The signing identifier of the engine, never that of zen or of the app.
    static let signingIdentifier = "zencode-ds4-engine"

    /// What this process may load.
    static let current: DS4EngineTrust = {
        #if os(macOS)
        switch ZenCodeSigning.runningSignature() {
        case let .certificate(fingerprint): return .signedWith(certificate: fingerprint)
        case .adHoc: return .anyLibrary
        case let .undetermined(reason): return .nothing(reason: reason)
        }
        #else
        return .anyLibrary
        #endif
    }()

    /// `dlopen(RTLD_NOW | RTLD_LOCAL)` of the engine at `path`, when this
    /// process may load it. Nothing of a refused library runs.
    func openLibrary(atPath path: String) throws -> UnsafeMutableRawPointer {
        switch self {
        case .anyLibrary:
            return try Self.load(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        case let .nothing(reason):
            throw DS4EngineTrustError.unverifiable(reason: reason)
        case let .signedWith(certificate):
            #if os(macOS)
            return try Self.withPrivateCopy(of: path) { copy in
                let identity = Self.identity(of: copy)
                try Self.verify(copy, certificate: certificate, libraryPath: path)
                // The last thing before dyld opens the copy.
                guard identity != nil, Self.identity(of: copy) == identity else {
                    throw DS4EngineTrustError.refused(path: path, reason: "it changed while it was being checked")
                }
                return try Self.load(copy)
            }
            #else
            throw DS4EngineTrustError.unverifiable(reason: "no certificate \(certificate) on this system")
            #endif
        }
    }

    /// Throws unless the library at `path`, as it is now, may be loaded.
    func check(libraryAtPath path: String) throws {
        switch self {
        case .anyLibrary:
            return
        case let .nothing(reason):
            throw DS4EngineTrustError.unverifiable(reason: reason)
        case let .signedWith(certificate):
            #if os(macOS)
            try Self.requireOwnFile(path)
            try Self.verify(path, certificate: certificate, libraryPath: path)
            #else
            throw DS4EngineTrustError.unverifiable(reason: "no certificate \(certificate) on this system")
            #endif
        }
    }

    private static func load(_ path: String) throws -> UnsafeMutableRawPointer {
        _ = dlerror()
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
            throw DS4EngineTrustError.loadFailed(
                reason: dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            )
        }
        return handle
    }

    #if os(macOS)
    /// Throws unless `path` is a regular file of the user, and not a link.
    static func requireOwnFile(_ path: String) throws {
        close(try openOwnFile(path))
    }

    private static func openOwnFile(_ path: String) throws -> Int32 {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            throw DS4EngineTrustError.refused(
                path: path,
                reason: code == ELOOP ? "it is a symbolic link" : "it cannot be opened: \(String(cString: strerror(code)))"
            )
        }
        var info = stat()
        let problem: String? = if fstat(descriptor, &info) != 0 || info.st_mode & S_IFMT != S_IFREG {
            "it is not a regular file"
        } else if info.st_uid != geteuid() {
            "it belongs to another user"
        } else {
            nil
        }
        if let problem {
            close(descriptor)
            throw DS4EngineTrustError.refused(path: path, reason: problem)
        }
        return descriptor
    }

    /// Copies the library, read from one open file, into a new directory of the
    /// temporary folder, and removes the copy afterwards: a loaded library
    /// stays mapped.
    private static func withPrivateCopy<Value>(
        of path: String,
        _ body: (_ copy: String) throws -> Value
    ) throws -> Value {
        let source = try openOwnFile(path)
        defer { close(source) }

        func failure() -> DS4EngineTrustError {
            .refused(path: path, reason: "it cannot be copied to be checked: \(String(cString: strerror(errno)))")
        }
        var template = Array(
            (NSTemporaryDirectory() as NSString).appendingPathComponent("zencode-ds4-engine.XXXXXX").utf8CString
        )
        guard let directory = template.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }) else {
            throw failure()
        }
        let copy = (directory as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        defer {
            unlink(copy)
            rmdir(directory)
        }
        let destination = open(copy, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o500)
        guard destination >= 0 else {
            throw failure()
        }
        let copied = fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_DATA))
        close(destination)
        guard copied == 0 else {
            throw failure()
        }
        return try body(copy)
    }

    /// What tells a file left untouched from a replaced or rewritten one.
    private static func identity(of path: String) -> [Int]? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return [
            Int(info.st_dev), Int(info.st_ino), Int(info.st_size),
            info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec
        ]
    }

    /// The signature of `file` is intact and made with `certificate`.
    private static func verify(_ file: String, certificate: String, libraryPath: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let text = "identifier \"\(signingIdentifier)\" and certificate leaf = H\"\(certificate)\""
        var status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: file, isDirectory: false) as CFURL, [], &code)
        if status == errSecSuccess {
            status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        }
        if status == errSecSuccess, let code, let requirement {
            // Every architecture: dyld may load another slice than the one
            // Security picks.
            status = SecStaticCodeCheckValidity(
                code,
                SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate),
                requirement
            )
            if status == errSecSuccess {
                return
            }
        }
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        throw DS4EngineTrustError.refused(
            path: libraryPath,
            reason: "it is not signed with the certificate of this zen, or it was changed after being signed: \(message)"
        )
    }
    #endif
}
