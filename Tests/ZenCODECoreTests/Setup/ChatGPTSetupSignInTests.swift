//
//  ChatGPTSetupSignInTests.swift
//  ZenCODE
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

/// The ChatGPT catalog rejected with HTTP 401 during setup. Every test passes
/// fake `signIn` and `load` closures, so no network, browser or `~/.zencode` is used.
@Suite
struct ChatGPTSetupSignInTests: SubscriptionCredentialFixtures {
    private static func candidate(_ modelID: String) -> ZenCODESetupRunner.SubscriptionModelCandidate {
        ZenCODESetupRunner.SubscriptionModelCandidate(
            manifestID: "chatgpt:\(modelID)", modelID: modelID, title: modelID,
            detail: modelID, contextWindowTokenLimit: nil, thinkingSupport: nil
        )
    }

    @Test func aRejectedSavedSignInIsReplacedOnceAndTheCatalogIsLoadedAgain() async throws {
        let saved = Self.chatGPT("saved")
        let fresh = Self.chatGPT("fresh")
        var signInCalls = 0
        var loadedTokens: [String] = []

        let result = try await ZenCODESetupRunner.chatGPTCandidatesSigningInWhenRejected(
            credentials: saved,
            environmentSuppliesCredentials: false,
            signIn: {
                signInCalls += 1
                return fresh
            },
            load: { credentials in
                loadedTokens.append(credentials.accessToken)
                guard credentials == saved else { return [Self.candidate("fresh-model")] }
                throw SubscriptionModelCatalogClient.CatalogError.http(401)
            }
        )

        #expect(signInCalls == 1)
        #expect(loadedTokens == [saved.accessToken, fresh.accessToken])
        #expect(result.credentials == fresh)
        #expect(result.candidates.map(\.modelID) == ["fresh-model"])
    }

    @Test func aRejectedEnvironmentCredentialPropagatesWithoutSignIn() async throws {
        let environment = Self.chatGPT("environment")
        var signInCalls = 0

        do {
            _ = try await ZenCODESetupRunner.chatGPTCandidatesSigningInWhenRejected(
                credentials: environment,
                environmentSuppliesCredentials: true,
                signIn: {
                    signInCalls += 1
                    return Self.chatGPT("fresh")
                },
                load: { _ in throw SubscriptionModelCatalogClient.CatalogError.http(401) }
            )
            Issue.record("A 401 with environment credentials must propagate.")
        } catch SubscriptionModelCatalogClient.CatalogError.http(let status) {
            #expect(status == 401)
        }
        #expect(signInCalls == 0)
    }
}
