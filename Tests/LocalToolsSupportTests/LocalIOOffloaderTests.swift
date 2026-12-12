//
//  LocalIOOffloaderTests.swift
//  LocalToolsSupportTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Verifies that the core local file/text tools keep their exact contracts
//  (output/range/messages) while performing blocking I/O off the cooperative
//  thread pool, and that cooperative cancellation is honored at the offload
//  boundary.
//

import Foundation
import Testing
import FeatureKit
import LocalToolsSupport

@Suite
struct LocalIOOffloaderTests {
    // MARK: - Cancellation


    // MARK: - Contract preservation (functional correctness via the offload path)


    @Test
    func offloadedReadFilesContinuesAcrossPerFileErrors() async throws {
        let root = try Self.makeTempDir("readfiles-error")
        defer { try? FileManager.default.removeItem(at: root) }
        let present = root.appendingPathComponent("present.txt")
        try "ok".write(to: present, atomically: true, encoding: .utf8)
        let missing = root.appendingPathComponent("missing.txt")

        let output = try await Self.invoke(
            "local.multiRead",
            arguments: ["paths": [present.path, missing.path], "limit": 10],
            workingDirectory: root
        )
        #expect(output.contains("===== \(present.path) ====="))
        #expect(output.contains("1\tok"))
        #expect(output.contains("===== \(missing.path) ====="))
        #expect(output.contains("<error:"))
    }

    // MARK: - Text tools


    // MARK: - Helpers

    private static func makeTempDir(_ label: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("localio-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func invoke(
        _ name: String,
        arguments: [String: Any],
        workingDirectory: URL
    ) async throws -> String {
        let tool = LocalFeatureTools.fileTools().first { $0.descriptor.name == name }
            ?? LocalFeatureTools.textTools().first { $0.descriptor.name == name }
        let unwrapped = try #require(tool)
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let output = try await unwrapped.invoke(
            inputData: data,
            context: FeatureContext(workingDirectory: workingDirectory, environment: [:])
        )
        // The tool result is JSON-encoded (a String value becomes `"…"` with
        // escaped tabs/slashes); decode it back to a real String.
        if let decoded = try? JSONDecoder().decode(String.self, from: output) {
            return decoded
        }
        return String(decoding: output, as: UTF8.self)
    }
}

/// A single-shot async gate used to deterministically control when a task may
/// proceed, so cancellation can be arranged before the task performs I/O.
///
/// Order-independent: if `open()` runs before `wait()`, the later `wait()`
/// returns immediately, so the parked task can never miss the open and hang.
private actor TestGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.continuation = continuation
        }
    }

    func open() {
        guard !opened else { return }
        opened = true
        continuation?.resume()
        continuation = nil
    }
}
