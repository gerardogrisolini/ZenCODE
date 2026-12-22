//
//  BrowserNetworkHeaderRedaction.swift
//  BrowserToolsFeature
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

enum BrowserNetworkHeaderRedaction {
    static let maximumHeaders = 12
    static let maximumTotalCapturedBytes = 24 * 1_024
    private static let maximumHeaderSourceBytes = 512
    private static let maximumHeaderValueBytes = 256

    private static let allowedRequestHeaders: Set<String> = [
        "accept", "accept-charset", "accept-encoding", "accept-language", "cache-control",
        "content-length", "content-type", "origin", "pragma", "range", "referer",
        "sec-ch-ua", "sec-ch-ua-mobile", "sec-ch-ua-platform", "sec-fetch-dest",
        "sec-fetch-mode", "sec-fetch-site", "sec-fetch-user",
    ]
    private static let allowedResponseHeaders: Set<String> = [
        "accept-ranges", "access-control-allow-credentials", "access-control-allow-headers",
        "access-control-allow-methods", "access-control-allow-origin", "access-control-expose-headers",
        "access-control-max-age", "age", "cache-control", "content-disposition", "content-encoding",
        "content-language", "content-length", "content-location", "content-range", "content-type",
        "cross-origin-embedder-policy", "cross-origin-opener-policy", "cross-origin-resource-policy",
        "date", "expires", "last-modified", "location", "pragma", "referrer-policy", "retry-after",
        "server", "strict-transport-security", "timing-allow-origin", "vary", "via",
        "x-content-type-options", "x-frame-options", "x-xss-protection",
    ]

    static func sanitize(_ rawHeaders: Any?, direction: BrowserNetworkHeaderDirection) -> BrowserNetworkHeaderSelection {
        guard let rawHeaders = rawHeaders as? [String: Any] else {
            return BrowserNetworkHeaderSelection(headers: [], truncated: false)
        }
        let allowed: Set<String>
        switch direction {
        case .request:
            allowed = allowedRequestHeaders
        case .response:
            allowed = allowedResponseHeaders
        }

        var candidates: [BrowserNetworkHeader] = []
        var seenNames = Set<String>()
        for (rawName, rawValue) in rawHeaders {
            guard rawName.lengthOfBytes(using: .utf8) <= 128 else { continue }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !name.isEmpty,
                  allowed.contains(name),
                  !BrowserNetworkSensitiveTextRedaction.isSensitiveName(name),
                  seenNames.insert(name).inserted,
                  let stringValue = BrowserNetworkValue.headerString(rawValue)
            else {
                continue
            }

            let boundedSource = BrowserNetworkOutputBounds.clip(stringValue, maximumBytes: maximumHeaderSourceBytes)
            let redactedValue: String
            if name == "location" || name == "content-location" || name == "origin" || name == "referer" {
                redactedValue = BrowserNetworkSensitiveTextRedaction.redactHeaderValue(
                    BrowserNetworkURLRedaction.apply(to: boundedSource)
                )
            } else {
                redactedValue = BrowserNetworkSensitiveTextRedaction.redactHeaderValue(boundedSource)
            }
            candidates.append(BrowserNetworkHeader(
                name: name,
                value: BrowserNetworkOutputBounds.clip(redactedValue, maximumBytes: maximumHeaderValueBytes)
            ))
        }
        candidates.sort { lhs, rhs in
            lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name
        }
        return BrowserNetworkHeaderSelection(
            headers: Array(candidates.prefix(maximumHeaders)),
            truncated: candidates.count > maximumHeaders
        )
    }
}
