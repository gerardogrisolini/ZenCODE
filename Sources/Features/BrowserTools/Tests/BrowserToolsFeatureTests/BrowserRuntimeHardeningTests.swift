import Foundation
@testable import BrowserToolsFeature
import Testing

/// Regression coverage for hostile or malformed input reaching the Browser
/// runtime: URL policy edge cases, CDP numeric payloads, dead-session
/// behaviour, and the Chrome HTTP target listing.
@Suite
struct BrowserRuntimeHardeningTests {



    @Test
    func offloadedRequestPolicyEnforcesUrlLoopbackAndResolvedAddressChecks() async throws {
        let resolver = StaticBrowserHostResolver(addressesByHost: [
            "public.example": ["10.0.0.1"],
            "rebound.example": ["127.0.0.1"],
            "safe.example": ["93.184.216.34"],
            "localhost": ["127.0.0.1", "::1"],
        ])
        let policy = BrowserNetworkRequestPolicy(
            urlPolicy: BrowserURLPolicy(environment: [:]),
            resolver: resolver
        )

        try await policy.validateRequestURLOffloaded("https://safe.example/app")
        try await policy.validateRequestURLOffloaded("data:text/plain,hello")
        await #expect(throws: BrowserURLPolicyError.restrictedHost("10.0.0.1")) {
            try await policy.validateRequestURLOffloaded("https://public.example/app")
        }
        await #expect(throws: BrowserNetworkGuardError.self) {
            try await policy.validateRequestURLOffloaded("https://rebound.example/app")
        }
        await #expect(throws: BrowserNetworkGuardError.self) {
            try await policy.validateRequestURLOffloaded("wss://localhost:3000/hmr")
        }
        await #expect(throws: BrowserNetworkGuardError.self) {
            try await policy.validateRequestURLOffloaded("file:///etc/hosts")
        }

        let localDevelopmentPolicy = BrowserNetworkRequestPolicy(
            urlPolicy: BrowserURLPolicy(environment: [:]),
            resolver: resolver,
            allowsLoopback: true
        )
        try await localDevelopmentPolicy.validateRequestURLOffloaded("wss://localhost:3000/hmr")
    }





}
