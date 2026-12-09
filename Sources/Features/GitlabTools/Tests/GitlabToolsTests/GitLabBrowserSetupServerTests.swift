#if os(macOS)
import Foundation
import Testing
@testable import GitlabTools

/// Exercises the setup page over loopback only, with a scripted GitLab
/// transport; nothing is persisted because the server just validates and
/// hands the result back to its caller.
@Suite
struct GitLabBrowserSetupServerTests {
    private static let context = GitLabSetupPageContext(
        projectName: "alpha", workingDirectory: "/Users/x/Projects/alpha",
        projectKey: "alpha-0123456789abcdef01234567", prefilledURL: "https://gitlab.azienda.it"
    )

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
    func servesTheFormAndAcceptsOnlyGenuineValidSubmissions() async throws {
        let goodToken = "good-token-\(UUID().uuidString)"
        let badToken = "bad-token-\(UUID().uuidString)"
        // The scripted "GitLab" accepts only goodToken, on whatever instance is submitted.
        let gitlab = TokenCheckingTransport(accepted: goodToken)
        let server = try GitLabBrowserSetupServer(context: Self.context) { submission in
            await GitLabBrowserSetup.validate(submission, transport: gitlab)
        }
        let port = try await server.start()
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/"))

        let (pageData, _) = try await URLSession(configuration: .ephemeral).data(from: url)
        let page = String(decoding: pageData, as: UTF8.self)
        #expect(page.contains("Connect GitLab"))
        #expect(page.contains("Project: <strong>alpha</strong>"))
        #expect(page.contains("/Users/x/Projects/alpha"))
        #expect(page.contains("name=\"url\" type=\"url\" value=\"https://gitlab.azienda.it\""))
        #expect(page.contains("name=\"token\" type=\"password\""))
        #expect(page.contains("https://gitlab.azienda.it/-/user_settings/personal_access_tokens?name=ZenCODE&amp;scopes=api"))
        #expect(page.contains("value=\"\(server.formToken)\""))

        // Without the one-time form token the submission is refused.
        let forged = try await post(url, fields: ["url": "https://gitlab.azienda.it", "token": goodToken, "state": "forged"])
        #expect(forged.1 == 403)
        #expect(!forged.0.contains(goodToken))

        // A cross-site origin is refused even with the right form token.
        let crossSite = try await post(
            url, fields: ["url": "https://gitlab.azienda.it", "token": goodToken, "state": server.formToken],
            origin: "https://evil.example"
        )
        #expect(crossSite.1 == 403)
        #expect(gitlab.requestCount == 0)

        // A non-HTTPS instance is refused before any request; the URL is shown again, the token never.
        let insecure = try await post(url, fields: ["url": "http://gitlab.azienda.it", "token": goodToken, "state": server.formToken])
        #expect(insecure.0.contains("only https:// URLs are accepted"))
        #expect(insecure.0.contains("value=\"http://gitlab.azienda.it\""))
        #expect(!insecure.0.contains(goodToken))
        #expect(gitlab.requestCount == 0)

        // A rejected token shows GitLab's error and is never echoed back.
        let rejected = try await post(url, fields: ["url": "https://gitlab.azienda.it/", "token": badToken, "state": server.formToken])
        #expect(rejected.0.contains("HTTP 401"))
        #expect(!rejected.0.contains(badToken))

        let accepted = try await post(
            url, fields: ["url": "https://Azienda.IT/gitlab/", "token": goodToken, "state": server.formToken]
        )
        #expect(accepted.1 == 200)
        #expect(accepted.0.contains("Signed in as anna on https://azienda.it/gitlab"))
        #expect(accepted.0.contains("<strong>alpha</strong>"))
        #expect(!accepted.0.contains(goodToken))

        let result = try await server.waitForResult(timeout: 5)
        #expect(result.accountName == "anna")
        #expect(result.apiToken == goodToken)
        #expect(result.instance.baseURL == "https://azienda.it/gitlab")
        #expect(gitlab.lastUserURL == "https://azienda.it/gitlab/api/v4/user")
    }
}

/// Answers `GET …/user` with 200 for one token and 401 for any other.
private final class TokenCheckingTransport: GitLabTransport, @unchecked Sendable {
    private let accepted: String
    private let lock = NSLock()
    private var count = 0
    private var userURL: String?

    init(accepted: String) {
        self.accepted = accepted
    }

    var requestCount: Int { lock.withLock { count } }
    var lastUserURL: String? { lock.withLock { userURL } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let isUser = request.url?.path.hasSuffix("/user") == true
        lock.withLock {
            count += 1
            if isUser { userURL = request.url?.absoluteString }
        }
        let authorized = request.value(forHTTPHeaderField: "Authorization") == "Bearer \(accepted)"
        let status = authorized ? (isUser ? 200 : 404) : 401
        let body = authorized && isUser ? #"{"username":"anna"}"# : #"{"message":"\#(status) Unauthorized"}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        return (Data(body.utf8), response)
    }
}
#endif
