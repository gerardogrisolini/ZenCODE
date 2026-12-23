import CoreFoundation
import CoreGraphics
import Foundation

extension DesktopElementPolicy {
    // MARK: Window stacking

    /// Before refusing a click as covered, the hit test is repeated: a window
    /// still animating or a tooltip may be passing over the element.
    static let topmostAttempts = 3
    static let topmostRetryDelay: Duration = .milliseconds(100)

    struct StackedWindow: Equatable {
        let pid: Int32
        let appName: String?
        let bounds: CGRect
        let alpha: Double
        let layer: Int
    }

    /// The front-most visible normal window (layer 0) containing `point`, given
    /// windows in front-to-back order. Windows on other layers (overlays, the
    /// menu bar, floating panels) are ignored to avoid false positives.
    static func topmostWindow(at point: CGPoint, in windows: [StackedWindow]) -> StackedWindow? {
        windows.first { $0.layer == 0 && $0.alpha > 0 && $0.bounds.contains(point) }
    }

    /// The error when the element at a click point is not the target or one of
    /// its descendants.
    static func coveredMessage(target: String, point: String, cover: String, coverApp: String, targetApp: String) -> String {
        "The center of \(target) at \(point) is covered by \(cover) of \(coverApp); no click was sent. Bring \(targetApp) to the front with activate_app or focus_window, close what covers the element, or scroll it into view, then retry."
    }
}
