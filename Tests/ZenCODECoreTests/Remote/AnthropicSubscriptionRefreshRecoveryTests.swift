import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite("Anthropic subscription refresh recovery")
struct AnthropicSubscriptionRefreshRecoveryTests {
    private static let credentials = AnthropicSubscriptionCredentials(
        accessToken: "test-access",
        refreshToken: "test-refresh",
        expiresAt: Date(timeIntervalSince1970: 4_000_000_000)
    )

    @Test
    func rejectedRefreshStartsOneNewLogin() async throws {
        let requests = RequestCounter()
        var loginCount = 0
        let result = try await ZenCODESetupRunner.ensureAnthropicSubscriptionCredentials(
            loadCredentials: {
                try await AnthropicSubscriptionAuthService.tokenRequest(
                    parameters: ["grant_type": "refresh_token"],
                    sendRequest: { request in
                        await requests.increment()
                        #expect(request.method == "POST")
                        return (400, Data(#"{"error":"invalid_grant","error_description":"Refresh token expired"}"#.utf8))
                    }
                )
            },
            signIn: {
                loginCount += 1
                return Self.credentials
            }
        )
        #expect(result == Self.credentials)
        #expect(loginCount == 1)
        #expect(await requests.count == 1)
    }

    @Test
    func codeExchangeInvalidGrantDoesNotBecomeRefreshRejection() async {
        do {
            _ = try await AnthropicSubscriptionAuthService.tokenRequest(
                parameters: ["grant_type": "authorization_code"],
                sendRequest: { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
            )
            Issue.record("Expected code exchange failure")
        } catch AnthropicSubscriptionAuthError.tokenExchangeFailed(status: 400, body: _) {
            // A bad authorization code must remain visible, not restart login.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test(arguments: [false, true])
    func transportAndCancellationErrorsDoNotStartLogin(cancelled: Bool) async {
        let requests = RequestCounter()
        do {
            _ = try await ZenCODESetupRunner.ensureAnthropicSubscriptionCredentials(
                loadCredentials: {
                    try await AnthropicSubscriptionAuthService.tokenRequest(
                        parameters: ["grant_type": "refresh_token"],
                        sendRequest: { _ in
                            await requests.increment()
                            if cancelled { throw CancellationError() }
                            throw URLError(.notConnectedToInternet)
                        }
                    )
                },
                signIn: {
                    Issue.record("Unexpected login after transport error/cancellation")
                    return Self.credentials
                }
            )
            Issue.record("Expected error")
        } catch is CancellationError {
            #expect(cancelled)
        } catch let error as URLError {
            #expect(!cancelled)
            #expect(error.code == .notConnectedToInternet)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(await requests.count == 1)
    }
}

private actor RequestCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}
