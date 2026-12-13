import FeatureKit
import Foundation
import ToolCore

/// What a tool needs to reach Confluence: the stored Atlassian account and a
/// transport. Tests supply a simulated transport and a temporary support
/// directory through `FeatureContext.environment`.
struct ConfluenceToolRuntime: Sendable {
    var makeTransport: @Sendable (AtlassianSiteConfiguration) -> any ConfluenceHTTPTransport

    static let live = ConfluenceToolRuntime { _ in ConfluenceURLSessionTransport() }

    /// Loads the configuration and the token (read-only), then runs
    /// `operation` with an authenticated service. Every request the operation
    /// makes is authenticated, so the first one also verifies the access:
    /// a missing configuration, rejected credentials (HTTP 401), and
    /// insufficient permissions (HTTP 403) surface as distinct errors.
    func run<T>(
        context: FeatureContext,
        _ operation: (ConfluenceRESTService, AtlassianSiteConfiguration) async throws -> T
    ) async throws -> T {
        let resolved = try AtlassianCredentialReader(environment: context.environment).load()
        let service = ConfluenceRESTService(
            configuration: resolved.configuration,
            apiToken: resolved.apiToken,
            transport: makeTransport(resolved.configuration)
        )
        return try await operation(service, resolved.configuration)
    }
}

/// JSON Schema fragments shared by the tools.
enum ConfluenceSchema {
    static let limit = #""limit":{"type":"integer","minimum":1,"maximum":100,"default":20,"description":"Maximum number of items to return (1-100, default 20)."}"#
    static let cursor = #""cursor":{"type":"string","description":"Opaque cursor printed as 'Next cursor' by the previous call of this tool with the same arguments. Omit for the first page."}"#
    static let pageId = #""pageId":{"type":"string","description":"Numeric Confluence page ID, for example 123456789. Pass pageId or url, not both."}"#
    static let url = #""url":{"type":"string","description":"Page URL of the configured Confluence site, https://<site>/wiki/spaces/<spaceKey>/pages/<pageId>/<title>. The origin is verified and only the page ID is used; the URL itself is not fetched."}"#

    static func object(_ properties: [String]) -> String {
        #"{"type":"object","properties":{"# + properties.joined(separator: ",") + #"},"additionalProperties":false}"#
    }
}
