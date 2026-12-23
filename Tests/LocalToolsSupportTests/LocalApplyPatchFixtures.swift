//
//  LocalApplyPatchFixtures.swift
//  ZenCODE
//

import FeatureKit
import Foundation
import Testing
@testable import LocalToolsSupport

/// What the suites about `local.applyPatch` share: a workspace of their own and the tool itself.
protocol LocalApplyPatchFixtures {}

extension LocalApplyPatchFixtures {
    func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func bytes(of file: URL) throws -> [UInt8] {
        Array(try Data(contentsOf: file))
    }

    func applyPatch(_ patch: String, root: URL) async throws {
        let tool = try #require(LocalFeatureTools.fileTools().first { $0.descriptor.name == "local.applyPatch" })
        let data = try JSONSerialization.data(withJSONObject: ["patch": patch])
        _ = try await tool.invoke(inputData: data, context: FeatureContext(workingDirectory: root, environment: [:]))
    }

    /// The error description of a patch that must fail, or `nil` if it applied.
    func failureOfApplying(_ patch: String, root: URL) async throws -> String? {
        do {
            try await applyPatch(patch, root: root)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
