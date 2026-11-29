import FeatureKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WebToolsFeature
import Testing

/// In-memory fixtures for the web.fetch pipeline: no test here touches the network.
private enum FetchFixture {
    static let pageURL = URL(string: "https://example.com/docs/page.html")!

    static func input(
        format: String? = nil,
        offset: Int? = nil,
        includeLinks: Bool? = nil,
        mainContentOnly: Bool? = nil,
        selector: String? = nil,
        render: String? = nil,
        maxBytes: Int? = nil,
        timeoutSeconds: Int? = nil
    ) -> WebFetchTool.Input {
        WebFetchTool.Input(
            url: pageURL.absoluteString,
            maxBytes: maxBytes,
            timeoutSeconds: timeoutSeconds,
            format: format,
            offset: offset,
            includeLinks: includeLinks,
            mainContentOnly: mainContentOnly,
            selector: selector,
            render: render
        )
    }

    static func response(
        _ url: URL = pageURL,
        status: Int = 200,
        contentType: String?
    ) throws -> HTTPURLResponse {
        var headers: [String: String] = [:]
        if let contentType {
            headers["Content-Type"] = contentType
        }
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
    }

    static func document(
        _ body: String,
        contentType: String?,
        status: Int = 200,
        wasTruncated: Bool = false,
        options: WebFetchOptions = WebFetchOptions()
    ) throws -> WebFetchDocument {
        try document(Data(body.utf8), contentType: contentType, status: status, wasTruncated: wasTruncated, options: options)
    }

    static func document(
        _ data: Data,
        contentType: String?,
        status: Int = 200,
        wasTruncated: Bool = false,
        options: WebFetchOptions = WebFetchOptions()
    ) throws -> WebFetchDocument {
        try WebFetchContent.document(
            data: data,
            response: response(status: status, contentType: contentType),
            requestURL: pageURL,
            wasTruncated: wasTruncated,
            options: options
        )
    }

    static func content(of document: WebFetchDocument) -> String? {
        if case let .content(text, _) = document.body {
            return text
        }
        return nil
    }

    static func message(of document: WebFetchDocument) -> String? {
        if case let .message(text) = document.body {
            return text
        }
        return nil
    }

    /// A minimal uncompressed PDF: one Helvetica text line per page and a
    /// byte-exact cross-reference table.
    static func pdf(pages: [String]) -> Data {
        let pageNumbers = pages.indices.map { 4 + $0 * 2 }
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [\(pageNumbers.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pages.count) >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ]
        for (index, text) in pages.enumerated() {
            objects.append(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> "
                    + "/Contents \(pageNumbers[index] + 1) 0 R >>"
            )
            let stream = "BT /F1 24 Tf 72 700 Td (\(text)) Tj ET"
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream")
        }
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            let digits = String(offset)
            pdf += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

/// Namespace suite so `swift test --filter WebFetchContent` selects every
/// web.fetch option, assembly, dispatch and extraction test below.
@Suite
enum WebFetchContentTests {}

extension WebFetchContentTests {
    @Suite
    struct WebFetchOptionTests {






        @Test
        func schemaDescribesEveryProperty() throws {
            let schema = try #require(
                JSONSerialization.jsonObject(with: Data(WebFetchTool.inputSchema.utf8)) as? [String: Any]
            )
            let properties = try #require(schema["properties"] as? [String: [String: Any]])
            #expect(Set(properties.keys) == [
                "url", "maxBytes", "timeoutSeconds", "format", "offset", "includeLinks", "mainContentOnly", "selector", "render",
            ])
            for (name, property) in properties {
                #expect((property["description"] as? String)?.isEmpty == false, "\(name) needs a description")
            }
            #expect(properties["format"]?["enum"] as? [String] == ["markdown", "text", "html"])
            #expect(properties["render"]?["enum"] as? [String] == ["auto", "raw", "rendered"])
            #expect(schema["required"] as? [String] == ["url"])
        }
    }
}

extension WebFetchContentTests {
    @Suite
    struct WebFetchDispatchTests {










    }
}

extension WebFetchContentTests {
    @Suite
    struct WebFetchPDFTests {
        #if canImport(PDFKit)


        #else
        #endif
    }
}
