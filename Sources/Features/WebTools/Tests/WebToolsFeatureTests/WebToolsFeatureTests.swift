import FeatureKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WebToolsFeature
import Testing

/// Deterministic resolver used to exercise the network request policy without
/// touching the real DNS stack.
struct StaticWebHostResolver: WebHostResolving {
    let addressesByHost: [String: [String]]

    func resolve(host: String) throws -> [String] {
        let normalized = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let addresses = addressesByHost[normalized] ?? addressesByHost[host] else {
            throw WebNetworkGuardError.unresolvedHost(host)
        }
        return addresses
    }
}

@Suite
struct WebURLPolicyTests {

    @Test
    func rejectsNonPublicDestinations() {
        let policy = WebURLPolicy(environment: [:])

        #expect(throws: WebURLPolicyError.restrictedHost("localhost")) {
            try policy.validate("http://localhost:8080")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://127.0.0.1:3000")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[::1]:8080")
        }
        #expect(throws: WebURLPolicyError.restrictedHost("10.0.0.1")) {
            try policy.validate("http://10.0.0.1")
        }
        #expect(throws: WebURLPolicyError.restrictedHost("169.254.169.254")) {
            try policy.validate("http://169.254.169.254/latest/meta-data")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://192.168.1.1/admin")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://172.16.0.5")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://100.64.0.1")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("https://service.local")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://0177.0.0.1")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[fe80::1]")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[fd00::1]")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[ff02::1]")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[::ffff:a00:1]")
        }
        #expect(throws: WebURLPolicyError.self) {
            try policy.validate("http://[::]")
        }
        #expect(throws: WebURLPolicyError.credentialsNotAllowed("https://user:secret@example.com")) {
            try policy.validate("https://user:secret@example.com")
        }
        #expect(throws: WebURLPolicyError.unsupportedScheme("file")) {
            try policy.validate("file:///etc/passwd")
        }
    }

    @Test
    func privateNetworkOverrideIsHostControlled() throws {
        let policy = WebURLPolicy(environment: [
            "ZENCODE_WEBTOOLS_ALLOW_PRIVATE_NETWORK": "true"
        ])

        #expect(try policy.validate("http://192.168.1.10:8080").host == "192.168.1.10")
        #expect(try policy.validate("https://service.local").host == "service.local")
    }



    @Test
    func rejectsSpecialIPv6RangesAndUnparsableLiterals() throws {
        let policy = WebURLPolicy(environment: [:])

        let restricted = [
            "[fe80::1%25en0]",
            "[100::1]",
            "[2001:db8::1]",
            "[2001:2::1]",
            "[2001:10::1]",
            "[2001:2f::1]",
            "[2002:7f00:1::1]",
            "[2002:a00:1::1]",
            "[2002:c0a8:101::1]",
            "[64:ff9b::7f00:1]",
            "[64:ff9b::a9fe:a9fe]",
            "[64:ff9b:1::1]",
            "[::7f00:1]",
            "[::ffff:127.0.0.1]",
            "[::ffff:169.254.169.254]",
            "[fec0::1]",
            "[::ffff:0:0]",
        ]
        for host in restricted {
            #expect(throws: WebURLPolicyError.self, "\(host) should be restricted") {
                try policy.validate("http://\(host)/")
            }
        }
        // Zone identifiers are never public, and malformed literals fail closed.
        #expect(throws: WebURLPolicyError.self) { try policy.validateResolvedAddress("fe80::1%en0") }
        #expect(throws: WebURLPolicyError.self) { try policy.validateResolvedAddress("2606:2800:220:1:248:1893:25c8:1946:ffff") }
        #expect(throws: WebURLPolicyError.self) { try policy.validateResolvedAddress("1:2:3") }
        // Public IPv6 in the neighbourhood of the special ranges stays allowed.
        #expect(try policy.validate("http://[2001:4860:4860::8888]/").host != nil)
        #expect(try policy.validate("http://[2002:5d27:7ed2::1]/").host != nil)
        #expect(try policy.validate("http://[64:ff9b::5d27:7ed2]/").host != nil)
        #expect(try policy.validate("http://[2001:200::1]/").host != nil)
        #expect(try policy.validate("http://[2001:30::1]/").host != nil)
    }
}

@Suite
struct WebNetworkRequestPolicyTests {
    let resolver = StaticWebHostResolver(addressesByHost: [
        "public.example": ["93.184.216.34"],
        "mixed.example": ["93.184.216.34", "fd00::1"],
        "rebound.example": ["127.0.0.1"],
        "metadata.example": ["169.254.169.254"],
        "localhost": ["127.0.0.1", "::1"],
        "dualstack.example": ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"],
    ])



    @Test
    func rejectsResolvedPrivateAddresses() {
        let policy = WebNetworkRequestPolicy(
            urlPolicy: WebURLPolicy(environment: [:]),
            resolver: resolver
        )

        // Mixed A/AAAA where any address is restricted fails closed.
        #expect(throws: WebURLPolicyError.self) {
            try policy.validateRequestURL("https://mixed.example/app")
        }
        // DNS rebinding: a public-looking host that resolves to loopback.
        #expect(throws: WebNetworkGuardError.self) {
            try policy.validateRequestURL("https://rebound.example/app")
        }
        // DNS rebinding to the cloud metadata endpoint.
        #expect(throws: WebURLPolicyError.self) {
            try policy.validateRequestURL("https://metadata.example/latest/meta-data")
        }
    }




}

@Suite
struct WebFetchToolPolicyTests {
    func makeContext(_ environment: [String: String] = [:]) -> FeatureContext {
        FeatureContext(workingDirectory: URL(fileURLWithPath: "/tmp"), environment: environment)
    }

    @Test
    func fetchToolRejectsLoopbackBeforeAnyNetworkActivity() async {
        let tool = WebFetchTool()
        let input = WebFetchTool.Input(url: "http://127.0.0.1:8080/admin", maxBytes: nil, timeoutSeconds: nil)

        await #expect(throws: WebURLPolicyError.self) {
            _ = try await tool.run(input, context: makeContext())
        }
    }

    @Test
    func fetchToolRejectsMetadataEndpointBeforeAnyNetworkActivity() async {
        let tool = WebFetchTool()
        let input = WebFetchTool.Input(
            url: "http://169.254.169.254/latest/meta-data/iam/security-credentials",
            maxBytes: nil,
            timeoutSeconds: nil
        )

        await #expect(throws: WebURLPolicyError.self) {
            _ = try await tool.run(input, context: makeContext())
        }
    }



    @Test
    func markdownTruncationNeverSplitsACharacter() {
        let text = "héllo wörld ✓ done"
        for limit in 1...text.utf8.count {
            let cut = WebFetchTool.truncated(text, toBytes: limit)
            #expect(cut.utf8.count <= limit)
            #expect(text.hasPrefix(cut))
            #expect(String(decoding: Array(cut.utf8), as: UTF8.self) == cut)
        }
        #expect(WebFetchTool.truncated(text, toBytes: 1_000) == text)
    }
}

@Suite
struct WebBodyDecodingTests {



}
