import Foundation
@testable import BrowserToolsFeature
import Testing

@Suite
struct BrowserNetworkDiagnosticsTests {



    @Test
    func networkBodyPreviewIsTextOnlyBoundedAndRedactsSensitiveValues() throws {
        let jsonPreview = try #require(BrowserNetworkBodyCapture.preview(
            body: #"{"safe":"value","token":"top-secret","nested":{"apiKey":"key-secret"}}"#,
            isBase64Encoded: false,
            mimeType: "application/json"
        ))
        #expect(jsonPreview.text.contains("value"))
        #expect(!jsonPreview.text.contains("top-secret"))
        #expect(!jsonPreview.text.contains("key-secret"))

        let encoded = Data("cookie=cookie-secret&mode=debug&token=token-secret".utf8).base64EncodedString()
        let textPreview = try #require(BrowserNetworkBodyCapture.preview(
            body: encoded,
            isBase64Encoded: true,
            mimeType: "text/plain; charset=utf-8"
        ))
        #expect(!textPreview.text.contains("cookie-secret"))
        #expect(!textPreview.text.contains("token-secret"))
        #expect(textPreview.text.contains("mode=debug"))
        #expect(BrowserNetworkBodyCapture.preview(
            body: "not textual",
            isBase64Encoded: false,
            mimeType: "image/png"
        ) == nil)

        let oversized = try #require(BrowserNetworkBodyCapture.preview(
            body: String(repeating: "x", count: BrowserNetworkBodyCapture.maximumBodyPreviewBytes + 100),
            isBase64Encoded: false,
            mimeType: "text/plain"
        ))
        #expect(oversized.truncated)
        #expect(oversized.text.lengthOfBytes(using: .utf8) <= BrowserNetworkBodyCapture.maximumBodyPreviewBytes)
    }
}

private actor RedirectResponseBodyFetcher: BrowserNetworkResponseBodyFetching {
    private let payload: BrowserNetworkResponseBodyPayload
    private var capturedRequestIDs: [String] = []

    init(body: String, isBase64Encoded: Bool = false) {
        payload = BrowserNetworkResponseBodyPayload(
            body: body,
            isBase64Encoded: isBase64Encoded
        )
    }

    func responseBody(for requestID: String) async throws -> BrowserNetworkResponseBodyPayload? {
        capturedRequestIDs.append(requestID)
        return payload
    }

    func requestIDs() -> [String] {
        capturedRequestIDs
    }
}
