//
//  ZenCodeSigningTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 31/12/26.
//

#if os(macOS)
import Foundation
import Testing
@testable import ZenCODERuntime

struct ZenCodeSigningTests {
    /// The identifier names the preferences domain that holds the trusted
    /// folders, and the requirement of the Keychain and of TCC; macOS refuses,
    /// without asking, a permission `zen` does not describe.
    @Test
    func zenKeepsItsIdentifierAndDescribesEveryPermissionOfTheApp() {
        let zen = ZenCodeSigning.zenInfo(
            version: "1.0.0",
            featureUsageDescriptions: SwiftBundledFeatureCatalog.applicationUsageDescriptions
        )
        #expect(zen["CFBundleIdentifier"] as? String == "zen")

        let described = ZenAppInstallation.applicationBundleInfo(version: "1.0.0", hasIcon: false)
            .filter { $0.key.hasSuffix("UsageDescription") }
        #expect(described.keys.contains("NSMicrophoneUsageDescription"))
        for (key, description) in described {
            #expect(zen[key] as? String == description as? String, "\(key)")
        }
    }

    /// Either entitlement would let any program run its code as `zen`.
    @Test
    func theEntitlementsKeepOtherProgramsOut() {
        #expect(ZenCodeSigning.entitlements["com.apple.security.cs.allow-dyld-environment-variables"] == nil)
        #expect(ZenCodeSigning.entitlements["com.apple.security.get-task-allow"] == nil)
    }

    @Test
    func anAppThatTheIdentityCannotSignIsSignedAdHoc() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zen-code-signing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = directory.appendingPathComponent(ZenAppInstallation.applicationBundleName, isDirectory: true)
        let executables = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"),
            to: executables.appendingPathComponent(ZenAppInstallation.productName)
        )
        try PropertyListSerialization.data(
            fromPropertyList: ZenAppInstallation.applicationBundleInfo(version: "1.0.0", hasIcon: false),
            format: .xml,
            options: 0
        ).write(to: bundle.appendingPathComponent("Contents/Info.plist"))

        // No certificate has this SHA-1, so codesign fails without asking.
        let signature = try await ZenAppInstallation.signApplicationBundle(
            bundle,
            fingerprint: String(repeating: "0", count: 40)
        )

        guard case .adHoc(identityFailure: _?) = signature else {
            Issue.record("signed as \(signature)")
            return
        }
        let verification = try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: ZenAppInstallation.codesignExecutablePath),
            arguments: ["--verify", "--strict", bundle.path]
        )
        #expect(verification.exitCode == 0)
    }
}
#endif
