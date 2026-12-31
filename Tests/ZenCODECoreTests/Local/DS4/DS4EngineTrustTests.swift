//
//  DS4EngineTrustTests.swift
//  ZenCODE
//

#if os(macOS)
import Foundation
import Testing
@testable import ZenCODERuntime

struct DS4EngineTrustTests {
    /// A replaced engine must not run at all: each fake library creates a file
    /// from a constructor when dyld loads it. The identities live in a keychain
    /// of the test, outside the search list, and `codesign` uses their keys
    /// without asking.
    @Test
    func aZenSignedWithACertificateLoadsOnlyAnEngineSignedWithIt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-ds4-trust-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keychain = directory.appendingPathComponent("test.keychain-db").path
        try run("/usr/bin/security", "create-keychain", "-p", "test", keychain)
        defer { _ = try? run("/usr/bin/security", "delete-keychain", keychain) }
        let zen = try makeIdentity("zen", keychain: keychain, in: directory)
        let other = try makeIdentity("other", keychain: keychain, in: directory)
        try run(
            "/usr/bin/security", "set-key-partition-list",
            "-S", "apple-tool:,apple:,codesign:", "-s", "-k", "test", keychain
        )

        func makeLibrary(_ name: String, signedWith fingerprint: String?) throws -> (library: URL, marker: String) {
            let library = directory.appendingPathComponent("\(name).dylib")
            let marker = directory.appendingPathComponent("\(name).loaded").path
            let source = directory.appendingPathComponent("\(name).c")
            try """
            #include <fcntl.h>
            #include <unistd.h>
            __attribute__((constructor)) static void mark(void) { close(open("\(marker)", O_CREAT | O_WRONLY, 0600)); }
            const char *zen_text(void) { return "zen-original-text"; }
            int zencode_ds4_abi_version(void) { return 0; }
            """.write(to: source, atomically: true, encoding: .utf8)
            try run("/usr/bin/cc", "-dynamiclib", "-o", library.path, source.path)
            if let fingerprint {
                try run(
                    "/usr/bin/codesign", "--force", "--sign", fingerprint, "--keychain", keychain,
                    "--identifier", DS4EngineTrust.signingIdentifier, "--timestamp=none", library.path
                )
            }
            return (library, marker)
        }

        // Only the signature of the linker, as every engine built until now.
        let unsigned = try makeLibrary("unsigned", signedWith: nil)
        let foreign = try makeLibrary("foreign", signedWith: other)
        let altered = try makeLibrary("altered", signedWith: zen)
        var contents = try Data(contentsOf: altered.library)
        let text = try #require(contents.range(of: Data("zen-original-text".utf8)))
        contents[text.lowerBound] = UInt8(ascii: "Z")
        try contents.write(to: altered.library)

        let trust = DS4EngineTrust.signedWith(certificate: zen)
        for refused in [unsigned, foreign, altered] {
            #expect(throws: DS4EngineTrustError.self) {
                try DS4EngineLibrary.load(at: refused.library, buildHint: "", trust: trust)
            }
            #expect(throws: DS4EngineTrustError.self) {
                try DS4EngineDynamicLibraryVerifier(trust: trust).abiVersion(ofLibraryAt: refused.library)
            }
            #expect(!FileManager.default.fileExists(atPath: refused.marker), "\(refused.library.lastPathComponent) ran")
        }

        // The control: signed like zen, it is loaded and reaches the ABI check.
        let genuine = try makeLibrary("genuine", signedWith: zen)
        #expect(throws: DS4EngineError.abiMismatch(found: 0, expected: DS4EngineABI.expectedVersion, hint: "")) {
            try DS4EngineLibrary.load(at: genuine.library, buildHint: "", trust: trust)
        }
        #expect(FileManager.default.fileExists(atPath: genuine.marker))
    }

    /// A self-signed code signing identity in `keychain`; returns the SHA-1 of
    /// its certificate.
    private func makeIdentity(_ name: String, keychain: String, in directory: URL) throws -> String {
        let configuration = directory.appendingPathComponent("\(name).cnf").path
        let key = directory.appendingPathComponent("\(name).key").path
        let certificate = directory.appendingPathComponent("\(name).pem").path
        try """
        [req]
        distinguished_name = subject
        x509_extensions = extensions
        prompt = no
        [subject]
        CN = ZenCODE DS4 test \(name)
        [extensions]
        basicConstraints = critical,CA:false
        keyUsage = critical,digitalSignature
        extendedKeyUsage = critical,codeSigning
        """.write(toFile: configuration, atomically: true, encoding: .utf8)
        // `genrsa` writes the format `security import` reads.
        try run("/usr/bin/openssl", "genrsa", "-out", key, "2048")
        try run(
            "/usr/bin/openssl", "req", "-x509", "-new", "-sha256", "-days", "1",
            "-config", configuration, "-key", key, "-out", certificate
        )
        try run("/usr/bin/security", "import", key, "-k", keychain, "-t", "priv", "-f", "openssl", "-A")
        try run("/usr/bin/security", "import", certificate, "-k", keychain, "-t", "cert", "-f", "openssl")
        let fingerprint = try run("/usr/bin/openssl", "x509", "-noout", "-sha1", "-fingerprint", "-in", certificate)
        return fingerprint
            .split(separator: "=").last.map(String.init)?
            .filter(\.isHexDigit) ?? ""
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(executable) \(arguments.first ?? ""): \(output)")
        return output
    }
}
#endif
