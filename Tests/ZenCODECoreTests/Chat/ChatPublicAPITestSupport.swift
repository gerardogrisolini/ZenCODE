//
//  ChatPublicAPITestSupport.swift
//  ZenCODECoreTests
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
import ZenCODECore

/// The view model of `Docs/embedding.md`, on the main actor.
@MainActor
final class SessionViewModel {
    private(set) var snapshot: ChatSessionSnapshot?
    private let host: ChatPendingRequestHost

    init(host: ChatPendingRequestHost) {
        self.host = host
    }

    /// Runs until the task that calls it is cancelled.
    func observe(_ reducer: ChatSessionStateReducer) async {
        for await snapshot in await reducer.snapshots() {
            self.snapshot = snapshot
        }
    }

    func answer(_ request: ChatPendingRequest, with answer: ChatPendingRequest.Answer?) async {
        await host.resolve(request.id, answer: answer)
    }
}

/// The catch-up of `Docs/embedding.md`.
func entries(
    after lastSeen: Int,
    epoch: UInt64,
    in snapshot: ChatSessionSnapshot
) -> [ChatTurnEntry]? {
    guard snapshot.epoch == epoch, lastSeen + 1 >= snapshot.firstRetainedSequence else {
        return nil
    }
    return snapshot.log.filter { $0.sequence > lastSeen }
}

/// The composition a host app starts from, in a support directory and a workspace of its own: a hosted
/// configuration and the environment without a feature runtime (a sandboxed app starts no feature process).
func withHostedAppEnvironment(_ body: (ChatSessionEnvironment, _ workspace: URL) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("chat-public-api-\(UUID().uuidString)", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    let workspace = root.appendingPathComponent("workspace", isDirectory: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try await AppStorageDirectory.withSupportDirectoryURL(support) {
        let configuration = try AgentConfiguration(
            hostedModelID: "public-api-model",
            availableAgents: AgentProfileStore.defaultProfiles(),
            availableModels: [
                AgentSettingsModelManifest(id: "public-api-model", kind: .remoteAPI, modelID: "local/public-api-model"),
            ],
            workingDirectory: workspace,
            appMode: true
        )
        let environment = ChatSessionEnvironment(configuration: configuration, featureRuntime: nil, userHomeDirectoryURL: nil)
        try await body(environment, workspace)
    }
}
