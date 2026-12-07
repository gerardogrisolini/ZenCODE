import FeatureKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
import ToolCore
@testable import figma_tools_feature

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

@Suite
struct FigmaReferenceTests {
    @Test
    func designLinkWithNodeIDResolvesToAPINodeID() throws {
        let reference = try FigmaReference.resolve(
            url: "https://www.figma.com/design/AbC123xyz/My-File?node-id=12-34&t=abc-0",
            fileKey: nil,
            nodeID: nil
        )
        #expect(reference == FigmaReference(fileKey: "AbC123xyz", nodeID: "12:34"))
        #expect(reference.webURL == "https://www.figma.com/design/AbC123xyz?node-id=12-34")
    }





    @Test
    func invalidReferencesAreRejected() {
        #expect(throws: FigmaToolsError.self) {
            try FigmaReference.parse(link: "https://example.com/design/KEY/File")
        }
        #expect(throws: FigmaToolsError.self) {
            try FigmaReference.normalizeNodeID("1:2&ids=3")
        }
        #expect(throws: FigmaToolsError.missingFileReference) {
            try FigmaReference.resolve(url: nil, fileKey: " ", nodeID: "1:2")
        }
        #expect(throws: FigmaToolsError.self) {
            try FigmaReference.resolve(url: nil, fileKey: "../etc", nodeID: nil)
        }
    }
}

@Suite
struct FigmaCredentialStoreTests {
    private func makeSupportDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FigmaCredentialStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private let credential = FigmaStoredCredential(
        accessToken: "figd_example",
        accountHandle: "Gerardo",
        accountEmail: "gerardo@example.com",
        signedInAt: Date(timeIntervalSince1970: 1_800_000_000)
    )

    @Test
    func loginRoundTripsInAPrivateStoreAndLogoutRemovesIt() throws {
        let support = try makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let store = FigmaCredentialStore(environment: ["ZENCODE_SUPPORT_DIRECTORY": support.path])
        #expect(store.fileURL.path.hasPrefix(support.standardizedFileURL.path))
        #expect(try store.load() == nil)

        try store.save(credential)
        #expect(try store.load() == credential)
        let fileMode = try #require(
            try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber
        )
        let directoryMode = try #require(
            try FileManager.default.attributesOfItem(atPath: store.fileURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
        )
        #expect(fileMode.intValue & 0o777 == 0o600)
        #expect(directoryMode.intValue & 0o777 == 0o700)
        #expect(credential.accountLabel == "Gerardo <gerardo@example.com>")

        #expect(try store.remove())
        #expect(try store.load() == nil)
        #expect(try !store.remove())
    }

    @Test
    func sharedOrCorruptStoresAreRejected() throws {
        let support = try makeSupportDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let store = FigmaCredentialStore(environment: ["ZENCODE_SUPPORT_DIRECTORY": support.path])

        try store.save(credential)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.fileURL.path)
        #expect(throws: FigmaToolsError.self) { try store.load() }

        try Data("not json".utf8).write(to: store.fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.fileURL.path)
        #expect(throws: FigmaToolsError.self) { try store.load() }
    }

    @Test
    func malformedTokensAreRejectedBeforeContactingFigma() async {
        #expect(!FigmaCredentialStore.isWellFormedToken("figd_a\r\nX-Evil: 1"))
        #expect(!FigmaCredentialStore.isWellFormedToken(""))
        #expect(FigmaCredentialStore.isWellFormedToken("figd_AbC-123_xyz"))

        guard case .failure = await FigmaLogin.verify(token: "   ") else {
            Issue.record("A blank token must be rejected.")
            return
        }
        guard case .failure = await FigmaLogin.verify(token: "two words") else {
            Issue.record("A token with spaces must be rejected.")
            return
        }
    }


}

@Suite
struct FigmaLoginServerTests {
    @Test
    func onlyLoopbackHostsAndOriginsAreAccepted() {
        #expect(FigmaLoginHTTP.isLoopbackHost("127.0.0.1:53682"))
        #expect(FigmaLoginHTTP.isLoopbackHost("localhost"))
        #expect(FigmaLoginHTTP.isLoopbackHost("[::1]:80"))
        #expect(!FigmaLoginHTTP.isLoopbackHost("evil.example:53682"))

        #expect(FigmaLoginHTTP.isLoopbackOrigin(nil))
        #expect(FigmaLoginHTTP.isLoopbackOrigin("http://127.0.0.1:53682"))
        #expect(!FigmaLoginHTTP.isLoopbackOrigin("null"))
        #expect(!FigmaLoginHTTP.isLoopbackOrigin("https://evil.example"))
    }

    @Test
    func formTokensAreRandomAndComparedExactly() {
        let token = FigmaLoginHTTP.makeFormToken()
        #expect(token.count == 64)
        #expect(token != FigmaLoginHTTP.makeFormToken())
        #expect(FigmaLoginHTTP.constantTimeEquals(token, token))
        #expect(!FigmaLoginHTTP.constantTimeEquals(token, String(token.dropLast()) + "x"))
        #expect(!FigmaLoginHTTP.constantTimeEquals("", ""))
    }


}

@Suite
struct FigmaFormatTests {


}

@Suite
struct FigmaRendererTests {
    private let sample = #"""
    {
      "document": {
        "id": "1:2", "name": "Card", "type": "FRAME",
        "absoluteBoundingBox": {"x": 100, "y": 200, "width": 320, "height": 120},
        "layoutMode": "VERTICAL", "itemSpacing": 8,
        "paddingTop": 16, "paddingRight": 24, "paddingBottom": 16, "paddingLeft": 24,
        "counterAxisAlignItems": "CENTER",
        "cornerRadius": 12,
        "fills": [{"type": "SOLID", "color": {"r": 1, "g": 1, "b": 1, "a": 1}}],
        "styles": {"fill": "S:surface"},
        "children": [
          {
            "id": "1:3", "name": "Title <b>", "type": "TEXT",
            "absoluteBoundingBox": {"x": 124, "y": 216, "width": 272, "height": 24},
            "characters": "Hello",
            "style": {"fontFamily": "Inter", "fontStyle": "Semi Bold", "fontWeight": 600, "fontSize": 16, "lineHeightPx": 24, "lineHeightUnit": "PIXELS", "letterSpacing": 0},
            "styles": {"text": "S:heading"},
            "fills": [{"type": "SOLID", "color": {"r": 0, "g": 0, "b": 0, "a": 1}, "boundVariables": {"color": {"type": "VARIABLE_ALIAS", "id": "VariableID:1:9"}}}]
          },
          {
            "id": "1:4", "name": "Button", "type": "INSTANCE", "componentId": "C:1",
            "absoluteBoundingBox": {"x": 124, "y": 256, "width": 100, "height": 40},
            "componentProperties": {"Size": {"type": "VARIANT", "value": "Large"}, "Label#12:0": {"type": "TEXT", "value": "OK"}},
            "itemSpacing": 4, "boundVariables": {"itemSpacing": {"type": "VARIABLE_ALIAS", "id": "VariableID:2:1"}}
          }
        ]
      },
      "components": {"C:1": {"key": "abc", "name": "Button/Primary", "description": "Main action"}},
      "styles": {
        "S:surface": {"name": "Surface/Default", "styleType": "FILL"},
        "S:heading": {"name": "Heading/H3", "styleType": "TEXT"}
      }
    }
    """#



}

@Suite
struct FigmaScreenshotTests {

    @Test
    func toolNamesKeepTheFigmaPrefix() {
        let names = [
            FigmaGetDesignContextTool.name,
            FigmaGetMetadataTool.name,
            FigmaGetScreenshotTool.name,
            FigmaGetVariableDefsTool.name,
            FigmaWhoAmITool.name,
            FigmaLoginTool.name,
            FigmaLogoutTool.name
        ]
        #expect(names.allSatisfy { $0.hasPrefix("figma.") })
        #expect(Set(names).count == names.count)
    }

    /// PNG signature and IHDR header for `width` x `height`, padded to `bytes`.
    private func pngHeader(width: Int, height: Int, bytes: Int = 24) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        data.append(contentsOf: Array("IHDR".utf8))
        for value in [width, height] {
            data.append(contentsOf: [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) })
        }
        if bytes > data.count {
            data.append(Data(count: bytes - data.count))
        }
        return data
    }

    /// Patches OpenAI counts for an image (32 px tiles); it rejects over 30,000.
    private func openAIPatches(width: Int, height: Int) -> Int {
        ((width + 31) / 32) * ((height + 31) / 32)
    }

    @Test
    func renderWithinLimitsIsKeptAtTheRequestedScale() async throws {
        var scales: [Double] = []
        let rendered = try await FigmaScreenshotFitting.render(nodeID: "1:2", requestedScale: 2, format: "png") { scale in
            scales.append(scale)
            return pngHeader(width: Int(390 * scale), height: Int(844 * scale))
        }
        #expect(scales == [2])
        #expect(rendered.scale == 2)
        #expect(!rendered.isDownscaled)
        #expect(rendered.width == 780)
        #expect(rendered.height == 1688)
    }

    @Test
    func oversizedRenderIsRequestedAgainAtALowerScale() async throws {
        // A long page that, at scale 1, exceeds OpenAI's 30,000-patch limit.
        let (nodeWidth, nodeHeight) = (1440.0, 23000.0)
        #expect(openAIPatches(width: Int(nodeWidth), height: Int(nodeHeight)) > 30000)

        var scales: [Double] = []
        let rendered = try await FigmaScreenshotFitting.render(nodeID: "1:2", requestedScale: 1, format: "png") { scale in
            scales.append(scale)
            return pngHeader(width: Int((nodeWidth * scale).rounded()), height: Int((nodeHeight * scale).rounded()))
        }
        let width = try #require(rendered.width)
        let height = try #require(rendered.height)
        let limits = FigmaImageLimits.modelContext
        #expect(scales.count == 2)
        #expect(rendered.isDownscaled)
        #expect(rendered.scale == scales.last)
        #expect(rendered.scale < 1)
        #expect(max(width, height) <= limits.maximumLongEdge)
        #expect(width * height <= limits.maximumPixels)
        #expect(openAIPatches(width: width, height: height) <= 30000)
        #expect(limits.fittingFactor(width: width, height: height, bytes: rendered.data.count) == 1)
        let summary = FigmaGetScreenshotTool.summary(rendered, nodeID: "1:2", fileKey: "KEY")
        #expect(summary.contains("requested scale 1 was lowered"))
    }

    @Test
    func renderOverTheByteLimitIsRequestedAgainUntilItFits() async throws {
        // Encoded size that shrinks more slowly than the pixel count.
        var scales: [Double] = []
        let rendered = try await FigmaScreenshotFitting.render(nodeID: "1:2", requestedScale: 1, format: "png") { scale in
            scales.append(scale)
            return pngHeader(width: Int(1000 * scale), height: Int(1000 * scale), bytes: Int(8_000_000 * scale))
        }
        #expect(scales.count >= 2)
        #expect(rendered.data.count <= FigmaImageLimits.modelContext.maximumBytes)
        #expect(rendered.isDownscaled)
    }

    @Test
    func nodeTooLargeEvenAtTheMinimumScaleFailsWithoutAttaching() async {
        var attempts = 0
        await #expect(throws: FigmaToolsError.self) {
            _ = try await FigmaScreenshotFitting.render(nodeID: "1:2", requestedScale: 0.01, format: "png") { scale in
                attempts += 1
                return pngHeader(width: Int(2_000_000 * scale), height: Int(2_000_000 * scale))
            }
        }
        #expect(attempts == 1)
    }

    @Test
    func reducedScaleIsFlooredToHundredthsAndBounded() {
        #expect(FigmaScreenshotFitting.reducedScale(1, factor: 0.5) == 0.49)
        #expect(FigmaScreenshotFitting.reducedScale(0.02, factor: 0.4) == nil)
        #expect(FigmaScreenshotFitting.reducedScale(0.01, factor: 0.99) == nil)
    }

    @Test
    func jpegDimensionsAreReadFromTheStartOfFrame() throws {
        var jpeg = Data([0xFF, 0xD8])
        // APP0 segment (length 16) before the frame header.
        jpeg.append(contentsOf: [0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00])
        // SOF2 (progressive): length 17, precision 8, height 1688, width 780.
        jpeg.append(contentsOf: [0xFF, 0xC2, 0x00, 0x11, 0x08, 0x06, 0x98, 0x03, 0x0C, 0x03])
        jpeg.append(Data(count: 9))
        jpeg.append(contentsOf: [0xFF, 0xD9])

        let dimensions = try #require(try FigmaImageHeader.validate(jpeg, format: "jpg"))
        #expect(dimensions.width == 780)
        #expect(dimensions.height == 1688)
        #expect(throws: FigmaToolsError.self) {
            try FigmaImageHeader.validate(jpeg, format: "png")
        }
        #expect(FigmaImageHeader.jpegDimensions(Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02])) == nil)
    }
}

/// Socket layers the sign-in server can run on. `.nio` is also exercised on
/// macOS, where the platform default is the Network framework.
enum FigmaLoginTestTransport: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case platformDefault
    case nio

    static var available: [FigmaLoginTestTransport] {
        #if os(macOS)
        [.platformDefault, .nio]
        #else
        [.platformDefault]
        #endif
    }

    var testDescription: String { rawValue }

    func makeServer(
        reason: FigmaLoginReason = .notSignedIn,
        validate: @escaping FigmaLoginServer.Validator
    ) throws -> FigmaLoginServer {
        switch self {
        case .platformDefault:
            return try FigmaLoginServer(reason: reason, validate: validate)
        case .nio:
            return try FigmaLoginServer(reason: reason, transport: FigmaLoginNIOTransport(), validate: validate)
        }
    }
}

private final class FigmaLoginCallCounter: Sendable {
    private let value = Mutex(0)

    func increment() { value.withLock { $0 += 1 } }
    var count: Int { value.withLock { $0 } }
}

@Suite
struct FigmaLoginServerFlowTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        return URLSession(configuration: configuration)
    }

    private func post(
        port: UInt16,
        fields: String,
        origin: String
    ) async throws -> (status: Int, body: String) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.httpBody = Data(fields.utf8)
        let (data, response) = try await makeSession().data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }



}
