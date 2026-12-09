#if os(macOS)
import Foundation
import Testing
@testable import GithubTools

/// Exercises the setup page over loopback only; nothing is persisted because
/// the server just validates and hands the result back to its caller.
@Suite
struct GitHubBrowserSetupServerTests {
    private func post(_ url: URL, fields: [String: String], origin: String? = nil) async throws -> (String, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (String(decoding: data, as: UTF8.self), (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    @Test
    func servesTheTokenFormAndAcceptsOnlyGenuineSubmissions() async throws {
        let goodToken = "good-token-\(UUID().uuidString)"
        let badToken = "bad-token-\(UUID().uuidString)"
        let server = try GitHubBrowserSetupServer(reason: .manual) { submission in
            submission.token == goodToken
                ? .success(GitHubAuthenticatedConfiguration(apiToken: submission.token, accountName: "octo"))
                : .failure(GitHubSetupValidationError(message: "Bad credentials"))
        }
        let port = try await server.start()
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/"))

        let (pageData, _) = try await URLSession(configuration: .ephemeral).data(from: url)
        let page = String(decoding: pageData, as: UTF8.self)
        #expect(page.contains("Connect GitHub"))
        #expect(page.contains("name=\"token\" type=\"password\""))
        #expect(page.contains("value=\"\(server.formToken)\""))
        #expect(!page.contains("name=\"site\""))
        #expect(!page.contains("name=\"email\""))

        // Without the one-time form token the submission is refused.
        let forged = try await post(url, fields: ["token": goodToken, "state": "forged"])
        #expect(forged.1 == 403)
        #expect(!forged.0.contains(goodToken))

        // A cross-site origin is refused even with the right form token.
        let crossSite = try await post(url, fields: ["token": goodToken, "state": server.formToken], origin: "https://evil.example")
        #expect(crossSite.1 == 403)

        // A rejected token shows the error and is never echoed back.
        let rejected = try await post(url, fields: ["token": badToken, "state": server.formToken])
        #expect(rejected.0.contains("Bad credentials"))
        #expect(!rejected.0.contains(badToken))

        let accepted = try await post(url, fields: ["token": goodToken, "state": server.formToken])
        #expect(accepted.1 == 200)
        #expect(accepted.0.contains("Signed in as octo"))
        #expect(!accepted.0.contains(goodToken))

        let result = try await server.waitForResult(timeout: 5)
        #expect(result.accountName == "octo")
        #expect(result.apiToken == goodToken)
    }

    @Test
    func validationUsesGetUserAndRedactsTheTokenFromErrors() async throws {
        let transport = FakeTransport([.init(body: #"{"login":"octo"}"#)])
        #expect(try await GitHubSetupRunner.validate(token: Fixture.secret, transport: transport) == "octo")
        #expect(transport.requests[0].url?.absoluteString == "https://api.github.com/user")
        #expect(transport.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer \(Fixture.secret)")

        let failing = FakeTransport([.init(status: 401, body: #"{"message":"Bad credentials \#(Fixture.secret)"}"#)])
        do {
            _ = try await GitHubSetupRunner.validate(token: Fixture.secret, transport: failing)
            Issue.record("Expected validation to fail.")
        } catch {
            #expect(error.localizedDescription.contains("HTTP 401"))
            #expect(!error.localizedDescription.contains(Fixture.secret))
        }
    }
}
#endif
