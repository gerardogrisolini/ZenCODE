//
//  ZenCodeSigningIdentity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Crypto
import Darwin
import Foundation
import Security

extension ZenCodeSigning {
    /// The keychain that holds the local identity, when it is not in the
    /// keychain search list; the same variable as `Scripts/install.sh`.
    static let keychainEnvironmentKey = "ZENCODE_SIGNING_KEYCHAIN"

    /// How the running program is signed.
    enum RunningSignature: Equatable, Sendable {
        /// With the certificate of this SHA-1, as `codesign --sign` and the
        /// `certificate leaf = H"…"` of a requirement take it.
        case certificate(String)
        /// Ad hoc, as a build of `swift build` is.
        case adHoc
        /// It cannot be established, for this reason. What depends on the
        /// certificate must refuse, never go on as for `adHoc`.
        case undetermined(String)
    }

    /// The SHA-1 of the certificate the running program is signed with; `nil`
    /// when it is signed ad hoc or that cannot be established.
    ///
    /// The app is signed with the identity found here, so nothing on disk says
    /// which one it is: a certificate with the same name, added by another
    /// program, is never chosen.
    static func runningCertificateFingerprint() -> String? {
        guard case let .certificate(fingerprint) = runningSignature() else { return nil }
        return fingerprint
    }

    /// Whether the program at `url` is signed ad hoc, for a message to the user:
    /// this reads the file, so nothing that grants access may depend on it.
    static func isSignedAdHoc(programAt url: URL) -> Bool {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
              let flags = (information as? [CFString: Any])?[kSecCodeInfoFlags] as? UInt32 else {
            return false
        }
        return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
    }

    /// Read from the signature the kernel holds for this process, never from
    /// the file of the program. The file can be replaced or deleted while the
    /// program runs, and the same code signed with another certificate passes
    /// the validity check of Security, which would then report that certificate.
    static func runningSignature() -> RunningSignature {
        typealias SignatureOperations = @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
        // `csops`, `CS_OPS_CDHASH` and `CS_OPS_BLOB` of the `sys/codesign.h` of
        // XNU are not in the SDK. Any unexpected answer is `undetermined`.
        let cdhashOperation: UInt32 = 5
        let blobOperation: UInt32 = 10
        // `RTLD_DEFAULT`.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops") else {
            return .undetermined("this macOS does not provide csops")
        }
        let csops = unsafeBitCast(symbol, to: SignatureOperations.self)
        let noSignature = RunningSignature.undetermined("the kernel gave no code signature for this process")

        var cdhash = [UInt8](repeating: 0, count: 20)
        guard cdhash.withUnsafeMutableBytes({ csops(getpid(), cdhashOperation, $0.baseAddress, $0.count) }) == 0 else {
            return noSignature
        }
        // With room for a header only, the kernel answers ERANGE and writes
        // the length of the signature in it.
        var header = [UInt8](repeating: 0, count: 8)
        let probe = header.withUnsafeMutableBytes { csops(getpid(), blobOperation, $0.baseAddress, $0.count) }
        let probeError = errno
        let length = header[4...].reduce(0) { $0 << 8 | Int($1) }
        guard probe == -1, probeError == ERANGE, length > header.count, length <= 1 << 25 else {
            return noSignature
        }
        var signature = [UInt8](repeating: 0, count: length)
        guard signature.withUnsafeMutableBytes({ csops(getpid(), blobOperation, $0.baseAddress, $0.count) }) == 0 else {
            return noSignature
        }
        return runningSignature(embedded: signature, cdhash: cdhash)
    }

    /// The signature of the program whose code directory has `cdhash`, from its
    /// embedded signature.
    ///
    /// The certificate is the one the designated requirement names, and the
    /// signer must be that one. The code directory holds the hash of the
    /// requirement, and the Keychain takes a program for `zen` only with the
    /// code directory of `zen`: a copy signed again by someone else keeps the
    /// requirement, and is refused here because its signer is another.
    private static func runningSignature(embedded signature: [UInt8], cdhash: [UInt8]) -> RunningSignature {
        let unreadable = RunningSignature.undetermined("its code signature cannot be read")
        // Slots: 0 code directory, 2 requirements, 0x10000 the CMS signature.
        guard let blobs = signatureBlobs(in: signature, magic: 0xfade_0cc0),
              let directory = blobs[0], directory.count >= 40,
              bigEndian(directory, at: 0) == 0xfade_0c02,
              // SHA-256, the hash of the code directory the kernel runs.
              directory[37] == 2,
              Array(SHA256.hash(data: directory).prefix(cdhash.count)) == cdhash else {
            return unreadable
        }
        let cms = blobs[0x10000]
        // `CS_ADHOC` in the flags.
        if bigEndian(directory, at: 12).map({ $0 & 0x2 != 0 }) == true {
            return (cms?.count ?? 8) == 8 ? .adHoc : unreadable
        }

        guard let cms, cms.count > 8, let signer = signerFingerprint(cms: Array(cms.dropFirst(8))) else {
            return unreadable
        }
        let unpinned = RunningSignature.undetermined(
            "its designated requirement does not name the certificate that signed it, "
                + "as with an Apple certificate or a signature changed by another program"
        )
        // The special slot -2 of the code directory is the hash of the requirements.
        guard let hashOffset = bigEndian(directory, at: 16),
              let specialSlots = bigEndian(directory, at: 24), specialSlots >= 2,
              directory[36] == 32, hashOffset >= 64, hashOffset <= directory.count,
              let requirements = blobs[2],
              Array(SHA256.hash(data: requirements)) == Array(directory[(hashOffset - 64)..<(hashOffset - 32)]),
              // Type 3 is the designated requirement.
              let designated = signatureBlobs(in: requirements, magic: 0xfade_0c01)?[3] else {
            return unpinned
        }
        var requirement: SecRequirement?
        var text: CFString?
        guard SecRequirementCreateWithData(Data(designated) as CFData, [], &requirement) == errSecSuccess,
              let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess,
              let text,
              (text as String).lowercased().contains("certificate leaf = h\"\(signer.lowercased())\"") else {
            return unpinned
        }
        return .certificate(signer)
    }

    /// The SHA-1 of the certificate of the only signer of a CMS signature.
    private static func signerFingerprint(cms: [UInt8]) -> String? {
        var decoder: CMSDecoder?
        var signers = 0
        var certificate: SecCertificate?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
              cms.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess,
              CMSDecoderGetNumSigners(decoder, &signers) == errSecSuccess, signers == 1,
              CMSDecoderCopySignerCert(decoder, 0, &certificate) == errSecSuccess, let certificate else {
            return nil
        }
        return Insecure.SHA1.hash(data: SecCertificateCopyData(certificate) as Data)
            .map { String(format: "%02X", $0) }
            .joined()
    }

    /// The blobs of a "superblob" by slot: magic, length and count, then `count`
    /// pairs of slot and offset, each pointing to a blob that starts with its
    /// own magic and length. `nil` when anything does not fit.
    private static func signatureBlobs(in superblob: [UInt8], magic: Int) -> [Int: [UInt8]]? {
        guard bigEndian(superblob, at: 0) == magic,
              let count = bigEndian(superblob, at: 8), count <= 64 else {
            return nil
        }
        var blobs: [Int: [UInt8]] = [:]
        for index in 0..<count {
            guard let slot = bigEndian(superblob, at: 12 + index * 8),
                  let offset = bigEndian(superblob, at: 16 + index * 8),
                  let length = bigEndian(superblob, at: offset + 4),
                  length >= 8, offset + length <= superblob.count,
                  blobs[slot] == nil else {
                return nil
            }
            blobs[slot] = Array(superblob[offset..<(offset + length)])
        }
        return blobs
    }

    private static func bigEndian(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
    }
}
#endif
