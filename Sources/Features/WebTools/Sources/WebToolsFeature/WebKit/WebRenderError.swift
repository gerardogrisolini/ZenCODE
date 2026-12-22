import Foundation
#if canImport(WebKit)
import WebKit
#endif

/// Failures of the rendered path that send the tool to the raw path.
enum WebRenderError: LocalizedError, Equatable, Sendable {
    /// The main document is not an HTML page (JSON, PDF, text, XML, ...);
    /// WebKit would only show it in a viewer, so the raw path extracts it.
    case nonHTMLContent(mimeType: String, statusCode: Int?)

    var errorDescription: String? {
        switch self {
        case let .nonHTMLContent(mimeType, statusCode):
            let status = statusCode.map { " (HTTP \($0))" } ?? ""
            return "The main document is \(mimeType)\(status), not HTML; it was not rendered in WebKit."
        }
    }
}
