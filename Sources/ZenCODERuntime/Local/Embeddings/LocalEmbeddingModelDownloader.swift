//
//  LocalEmbeddingModelDownloader.swift
//  ZenCODE
//
//  The network seam of `LocalEmbeddingModelInstaller`: a streaming HTTPS
//  download that can resume from a byte offset. The production downloader
//  runs on the shared SwiftNIO transport (`RemoteTransportCore`), like the
//  voice-file download of `SherpaOnnxHTTPDownloader`, and adds what a
//  multi-gigabyte model needs: a `Range` request and the check of the
//  `206 Partial Content` answer. Tests substitute a fake and never open a
//  connection.
//

import Foundation

/// Where the body of a download starts, known once the response head arrived.
package struct LocalEmbeddingDownloadStart: Equatable, Sendable {
    /// Offset in the file of the first byte of the body: the requested offset
    /// when the server honoured the range (`206`), 0 when it sends the whole
    /// file (`200`), which also happens when it ignores the range.
    package let offset: Int64
    /// Size of the whole file announced by the server (the total of
    /// `Content-Range`, or the `Content-Length` of a `200`), when known.
    package let totalBytes: Int64?

    package init(offset: Int64, totalBytes: Int64?) {
        self.offset = offset
        self.totalBytes = totalBytes
    }
}

/// Streams a model download. Production uses `LocalEmbeddingHTTPModelDownloader`.
package protocol LocalEmbeddingModelDownloading: Sendable {
    /// Downloads `url` from byte `offset` (a `Range` request when `offset` is
    /// greater than 0). `onStart` is called once, before any chunk, with the
    /// offset the body really starts at; `onChunk` receives the body in order.
    /// An error thrown by either closure stops the download and is rethrown.
    func download(
        _ url: URL,
        from offset: Int64,
        onStart: (LocalEmbeddingDownloadStart) throws -> Void,
        onChunk: (Data) throws -> Void
    ) async throws
}

/// HTTPS download over the shared SwiftNIO transport. Hugging Face answers a
/// `resolve` URL with a redirect to its CDN, so redirects are followed (HTTPS
/// only, at most 5, keeping the `Range` header); a body that stalls for a
/// minute is aborted. The body is never decoded, so the request asks for the
/// file as is (`Accept-Encoding: identity`).
package struct LocalEmbeddingHTTPModelDownloader: LocalEmbeddingModelDownloading {
    static let maximumRedirects = 5
    static let idleTimeoutNanoseconds: UInt64 = 60 * 1_000_000_000

    private let transport: RemoteTransportCore

    package init() {
        self.init(transport: RemoteTransportCore())
    }

    init(transport: RemoteTransportCore) {
        self.transport = transport
    }

    package func download(
        _ url: URL,
        from offset: Int64,
        onStart: (LocalEmbeddingDownloadStart) throws -> Void,
        onChunk: (Data) throws -> Void
    ) async throws {
        let headers = Self.requestHeaders(offset: offset)
        var currentURL = url
        for _ in 0...Self.maximumRedirects {
            let response = try await transport.openHTTPStream(
                RemoteHTTPStreamingRequest(url: currentURL, headers: headers, timeout: .seconds(60))
            )
            let start: LocalEmbeddingDownloadStart
            switch response.status {
            case 301, 302, 303, 307, 308:
                response.body.cancel()
                currentURL = try Self.redirectTarget(
                    location: response.headers.firstValue(for: "location"),
                    from: currentURL
                )
                continue
            case 200:
                start = LocalEmbeddingDownloadStart(
                    offset: 0,
                    totalBytes: response.headers.firstValue(for: "content-length").flatMap(Self.parseByteCount)
                )
            case 206:
                let header = response.headers.firstValue(for: "content-range")
                guard offset > 0,
                      let range = header.flatMap(Self.parseContentRange),
                      range.start == offset else {
                    response.body.cancel()
                    throw LocalEmbeddingModelInstallError.unexpectedContentRange(header ?? "")
                }
                start = LocalEmbeddingDownloadStart(offset: range.start, totalBytes: range.total)
            case 416:
                response.body.cancel()
                throw LocalEmbeddingModelInstallError.rangeNotSatisfiable
            default:
                response.body.cancel()
                throw LocalEmbeddingModelInstallError.httpStatus(response.status)
            }

            do {
                try onStart(start)
                var iterator = response.body.makeAsyncIterator()
                while let chunk = try await iterator.next(idleTimeoutNanoseconds: Self.idleTimeoutNanoseconds) {
                    try onChunk(chunk)
                }
            } catch {
                response.body.cancel()
                throw error
            }
            return
        }
        throw LocalEmbeddingModelInstallError.tooManyRedirects
    }

    // MARK: HTTP helpers

    /// `Accept-Encoding: identity`, plus `Range: bytes=<offset>-` when resuming.
    static func requestHeaders(offset: Int64) -> [RemoteHTTPHeader] {
        var headers = [RemoteHTTPHeader(name: "Accept-Encoding", value: "identity")]
        if offset > 0 {
            headers.append(RemoteHTTPHeader(name: "Range", value: "bytes=\(offset)-"))
        }
        return headers
    }

    /// The absolute HTTPS URL a redirect points to (a relative `Location` is
    /// resolved against `currentURL`). Anything else is refused: a missing or
    /// unparsable `Location`, or a scheme other than `https`.
    static func redirectTarget(location: String?, from currentURL: URL) throws -> URL {
        guard let location, !location.isEmpty,
              let target = URL(string: location, relativeTo: currentURL)?.absoluteURL,
              target.scheme?.lowercased() == "https",
              target.host?.isEmpty == false else {
            throw LocalEmbeddingModelInstallError.invalidRedirect(location ?? "")
        }
        return target
    }

    /// Parses `bytes <first>-<last>/<total>` (`<total>` may be `*`).
    static func parseContentRange(_ value: String) -> (start: Int64, end: Int64, total: Int64?)? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes ") else {
            return nil
        }
        let spec = trimmed.dropFirst("bytes ".count).trimmingCharacters(in: .whitespaces)
        let parts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return nil
        }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2,
              let start = parseByteCount(String(bounds[0])),
              let end = parseByteCount(String(bounds[1])),
              end >= start else {
            return nil
        }
        if parts[1] == "*" {
            return (start, end, nil)
        }
        guard let total = parseByteCount(String(parts[1])), total > end else {
            return nil
        }
        return (start, end, total)
    }

    /// A non-negative decimal byte count, digits only.
    static func parseByteCount(_ value: String) -> Int64? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return Int64(trimmed)
    }
}
