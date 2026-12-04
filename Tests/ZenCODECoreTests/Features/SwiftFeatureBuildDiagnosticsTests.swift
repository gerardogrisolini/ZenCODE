//
//  SwiftFeatureBuildDiagnosticsTests.swift
//  ZenCODE
//
//  The single native-build-system retry of a feature build that failed on the
//  Swift Build linker probe, and the build output shown when a build fails.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SwiftFeatureBuildDiagnosticsTests {
    private static let releaseBuild = ["build", "-c", "release", "--product", "web-tools-feature"]
    private static let probeFailure =
        "error: Could not parse output of `ld -version_details` as JSON: The data couldn't be read."

    @Test(arguments: [
        "Could not parse output of `ld -version_details` as JSON",
        "Could not parse output of `/usr/bin/ld -version_details` as JSON",
        "Could not parse output of `ld.lld -version_details` as JSON",
        "Could not parse output of `/usr/bin/ld.bfd -version_details` as JSON"
    ])
    func linkerProbeFailureRetriesOnceWithNativeBuildSystem(message: String) {
        let arguments = SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: Self.releaseBuild,
            exitCode: 1,
            timedOut: false,
            output: "Building for production...\nerror: \(message): details\n"
        )

        #expect(arguments == [
            "build", "--build-system", "native", "-c", "release", "--product", "web-tools-feature"
        ])
    }

    @Test
    func otherFailuresTimeoutsAndExplicitBuildSystemsAreNotRetried() {
        #expect(SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: Self.releaseBuild,
            exitCode: 1,
            timedOut: false,
            output: "error: cannot find 'FeatureKit' in scope"
        ) == nil)
        #expect(SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: Self.releaseBuild,
            exitCode: 0,
            timedOut: false,
            output: Self.probeFailure
        ) == nil)
        #expect(SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: Self.releaseBuild,
            exitCode: 1,
            timedOut: true,
            output: Self.probeFailure
        ) == nil)
        #expect(SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: ["build", "--build-system", "native", "-c", "release"],
            exitCode: 1,
            timedOut: false,
            output: Self.probeFailure
        ) == nil)
        #expect(SwiftFeatureRuntime.nativeBuildSystemRetryArguments(
            after: ["build", "--build-system=swiftbuild", "-c", "release"],
            exitCode: 1,
            timedOut: false,
            output: Self.probeFailure
        ) == nil)
    }

    @Test
    func outputTailKeepsTheLastNonBlankLinesWithStandardErrorLast() {
        let report = SwiftFeatureBuildReport(
            ok: false,
            id: "web-tools",
            command: ["swift"] + Self.releaseBuild,
            workingDirectory: "/tmp/feature",
            executablePath: "/tmp/feature/.build/release/web-tools-feature",
            exitCode: 1,
            timedOut: false,
            stdout: "Building for production...\n\n[1/3] Compiling\r\n",
            stderr: "   \nerror: first\n  detail\nerror: last\n"
        )

        #expect(report.outputTail() == [
            "Building for production...",
            "[1/3] Compiling",
            "error: first",
            "  detail",
            "error: last"
        ])
        #expect(report.outputTail(maximumLines: 2) == ["  detail", "error: last"])
        #expect(report.outputTail(maximumLines: 0).isEmpty)
    }
}
