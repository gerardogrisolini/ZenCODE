import Foundation
import ToolCore

/// Resolves the `pageId` / `url` arguments of a page tool into a numeric page
/// identifier.
enum ConfluencePageReference {
    static let maximumIdentifierDigits = 20

    static func isValidIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= maximumIdentifierDigits
            && value.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// Exactly one of `pageId` and `url` must be given. A `pageId` that holds a
    /// URL is treated as `url`, so the origin check below cannot be bypassed by
    /// choosing the other argument.
    static func resolve(pageId: ConfluenceFlexibleString?, url: String?, siteURL: URL) throws -> String {
        let identifier = pageId?.value.nilIfBlank
        let address = url?.nilIfBlank
        switch (identifier, address) {
        case (nil, nil):
            throw ConfluenceToolsError.invalidArgument(
                "Pass pageId (the numeric page ID) or url (a page URL of the configured Confluence site)."
            )
        case (.some, .some):
            throw ConfluenceToolsError.invalidArgument("Pass either pageId or url, not both.")
        case let (.some(identifier), nil):
            if identifier.contains("/") || identifier.contains(":") {
                return try pageIdentifier(fromURL: identifier, siteURL: siteURL)
            }
            guard isValidIdentifier(identifier) else {
                throw ConfluenceToolsError.invalidArgument(
                    "pageId must be the numeric Confluence page ID (digits only), for example 123456789."
                )
            }
            return identifier
        case let (nil, .some(address)):
            return try pageIdentifier(fromURL: address, siteURL: siteURL)
        }
    }

    /// Extracts the page ID from a Confluence page URL.
    ///
    /// The origin is verified first: the URL must be HTTPS, carry no
    /// credentials, and have exactly the host and port of the configured site.
    /// Only then is the path read. Supported forms are
    /// `/wiki/spaces/<spaceKey>/pages/<pageId>[/<title>]` and
    /// `/wiki/pages/viewpage.action?pageId=<pageId>`. The URL itself is never
    /// requested.
    static func pageIdentifier(fromURL rawValue: String, siteURL: URL) throws -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let siteHost = siteURL.host ?? "the configured site"
        guard trimmed.utf8.count <= 2_048,
              !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              let components = URLComponents(string: trimmed),
              let url = components.url,
              components.host?.isEmpty == false else {
            throw ConfluenceToolsError.invalidArgument(
                "url is not a valid Confluence page URL. Expected https://\(siteHost)/wiki/spaces/<spaceKey>/pages/<pageId>/<title>."
            )
        }
        guard ConfluenceOriginPolicy.isSameOrigin(url, as: siteURL) else {
            throw ConfluenceToolsError.invalidArgument(
                "url does not belong to the configured Confluence site (https://\(siteHost)). "
                    + "Only HTTPS page URLs of that exact site are accepted; nothing was requested."
            )
        }

        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.first == "wiki" else {
            throw unsupportedPath(siteHost: siteHost)
        }
        if segments.count >= 5, segments[1] == "spaces", segments[3] == "pages", isValidIdentifier(segments[4]) {
            return segments[4]
        }
        if segments.count == 3, segments[1] == "pages", segments[2] == "viewpage.action" {
            let identifiers = (components.queryItems ?? []).filter { $0.name == "pageId" }.compactMap(\.value)
            if identifiers.count == 1, isValidIdentifier(identifiers[0]) {
                return identifiers[0]
            }
        }
        throw unsupportedPath(siteHost: siteHost)
    }

    private static func unsupportedPath(siteHost: String) -> ConfluenceToolsError {
        .invalidArgument(
            "url is not a supported Confluence page URL. Expected "
                + "https://\(siteHost)/wiki/spaces/<spaceKey>/pages/<pageId>/<title>; short links (/wiki/x/…) and "
                + "non-page URLs are not resolved. Use confluence.search to find the page ID."
        )
    }
}
