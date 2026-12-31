import AppKit
import CoreGraphics
import Foundation

/// The process that shows the drawing: this executable started with `flag`.
///
/// The feature process runs no AppKit event loop, and creating an application
/// there would let AppKit stop the run loop the feature lives on. So the
/// windows belong to this helper, which runs a regular event loop. It reads one
/// JSON array of shapes per line on stdin, shows exactly those shapes, and
/// answers each line with `ok <windows>` or `error <reason>` on stdout. It exits
/// when stdin closes (the feature removed the drawing or ended), with
/// `displaysChangedStatus` when the displays change, and with
/// `screenChangedStatus` when the windows on screen are no longer those the
/// drawing was made on.
enum DrawOverlayHelper {
    static let flag = "--desktop-internal-draw-overlay"
    static let displaysChangedStatus: Int32 = 3
    static let screenChangedStatus: Int32 = 4
    static let screenCheckInterval: TimeInterval = 0.5

    static var isRequested: Bool {
        CommandLine.arguments.count == 2 && CommandLine.arguments[1] == flag
    }

    @MainActor
    static func run() -> Never {
        let application = NSApplication.shared
        // An accessory app has no Dock icon and is never activated here, so the
        // user's frontmost app keeps the focus.
        application.setActivationPolicy(.accessory)
        let windows = DrawOverlayWindows()
        // Desktop points no longer mean the same place after a display change.
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in exit(displaysChangedStatus) }

        // The drawing annotates what was on screen when it was made.
        let timer = Timer.scheduledTimer(withTimeInterval: screenCheckInterval, repeats: true) { _ in
            MainActor.assumeIsolated {
                if windows.screenChanged() { exit(screenChangedStatus) }
            }
        }
        timer.tolerance = 0.1

        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) {
                guard let shapes = try? JSONDecoder().decode([DrawShape].self, from: Data(line.utf8)) else {
                    reply("error invalid shapes")
                    continue
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { reply("ok \(windows.show(shapes))") }
                }
            }
            exit(0)
        }
        application.run()
        exit(0)
    }

    private static func reply(_ text: String) {
        try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
    }
}

/// Transparent windows above everything, one per display, that never take the
/// mouse, the keyboard, or the focus.
@MainActor
private final class DrawOverlayWindows {
    private var windows: [NSWindow] = []
    /// The normal windows on screen when the shapes were last shown.
    private var baseline: [String]?

    /// The normal (layer 0) windows on screen, front to back, each with its
    /// bounds: opening, closing, moving, resizing, or raising one changes the
    /// list. The overlay's own windows are on another layer. Reading this needs
    /// no permission; what a window shows inside (a scroll, a new page) is not
    /// part of it.
    static func screenMarks() -> [String] {
        let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let number = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  bounds.width > 1, bounds.height > 1 else {
                return nil
            }
            return "\(number):\(bounds.minX),\(bounds.minY),\(bounds.width),\(bounds.height)"
        }
    }

    func screenChanged() -> Bool {
        guard let baseline else { return false }
        return Self.screenMarks() != baseline
    }

    /// Replaces what is shown with `shapes`; returns the number of windows.
    func show(_ shapes: [DrawShape]) -> Int {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let window = NSWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.animationBehavior = .none
            window.setAccessibilityElement(false)
            let view = DrawOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.shapes = shapes
            view.desktopOrigin = CGDisplayBounds(CGDirectDisplayID(number.uint32Value)).origin
            window.contentView = view
            window.setFrame(screen.frame, display: false)
            window.orderFrontRegardless()
            window.display()
            windows.append(window)
        }
        baseline = windows.isEmpty ? nil : Self.screenMarks()
        return windows.count
    }
}

/// One display's part of the drawing. The view is flipped, so with the display's
/// Quartz origin subtracted its coordinates are global desktop points.
final class DrawOverlayView: NSView {
    var shapes: [DrawShape] = []
    var desktopOrigin: CGPoint = .zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func draw(_: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: -desktopOrigin.x, y: -desktopOrigin.y)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for shape in shapes { draw(shape, in: context) }
        context.restoreGState()
    }

    private func cgColor(_ color: DrawColor) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }

    private func draw(_ shape: DrawShape, in context: CGContext) {
        context.setStrokeColor(cgColor(shape.stroke))
        context.setLineWidth(shape.lineWidth)
        switch shape.geometry {
        case let .line(from, to, arrow):
            let length = hypot(to.x - from.x, to.y - from.y)
            let head = min(max(12, shape.lineWidth * 4), max(length, 1))
            var end = to
            if arrow, length > 0 {
                // The shaft stops inside the head so that the tip stays sharp.
                let inset = head * 0.7 / length
                end = CGPoint(x: to.x - (to.x - from.x) * inset, y: to.y - (to.y - from.y) * inset)
            }
            context.move(to: from)
            context.addLine(to: end)
            context.strokePath()
            guard arrow, length > 0 else { return }
            let angle = atan2(to.y - from.y, to.x - from.x)
            let spread = Double.pi / 7
            context.setFillColor(cgColor(shape.stroke))
            context.move(to: to)
            context.addLine(to: CGPoint(x: to.x - head * cos(angle - spread), y: to.y - head * sin(angle - spread)))
            context.addLine(to: CGPoint(x: to.x - head * cos(angle + spread), y: to.y - head * sin(angle + spread)))
            context.closePath()
            context.fillPath()
        case let .rectangle(rect):
            if let fill = shape.fill {
                context.setFillColor(cgColor(fill))
                context.fill(rect)
            }
            context.stroke(rect)
        case let .ellipse(rect):
            if let fill = shape.fill {
                context.setFillColor(cgColor(fill))
                context.fillEllipse(in: rect)
            }
            context.strokeEllipse(in: rect)
        case let .path(points):
            guard let first = points.first else { return }
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
            if let fill = shape.fill {
                context.setFillColor(cgColor(fill))
                context.drawPath(using: .fillStroke)
            } else {
                context.strokePath()
            }
        case let .text(text, origin, fontSize):
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor(cgColor: cgColor(shape.stroke)) ?? .systemRed
            ])
            let size = string.size()
            let padding = max(4, fontSize * 0.25)
            let background = CGRect(
                x: origin.x - padding, y: origin.y - padding,
                width: size.width + padding * 2, height: size.height + padding * 2
            )
            context.setFillColor(cgColor(shape.fill ?? .textBackground))
            context.addPath(CGPath(
                roundedRect: background, cornerWidth: padding, cornerHeight: padding, transform: nil
            ))
            context.fillPath()
            string.draw(at: origin)
        }
    }
}
