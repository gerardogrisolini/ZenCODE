import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import MacosTools

struct DesktopDrawPlanTests {
    private func input(_ json: String) throws -> DrawInput {
        try JSONDecoder().decode(DrawInput.self, from: Data(json.utf8))
    }

    @Test
    func desktopPointsAreKeptAndNeverReadTheDisplay() throws {
        let call = try input(##"{"action":"draw","shapes":[{"type":"arrow","x":10,"y":20,"to_x":110,"to_y":220},{"type":"rectangle","x":-50,"y":5,"width":30,"height":40,"fill":"#FFD60055","line_width":2}]}"##)
        let shapes = try DrawPlan.shapes(call) {
            Issue.record("Desktop points must not need the main display")
            return .zero
        }
        try #require(shapes.count == 2)
        #expect(shapes[0].geometry == .line(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 110, y: 220), arrow: true))
        #expect(shapes[0].stroke == DrawColor.defaultStroke)
        #expect(shapes[0].lineWidth == DrawPlan.defaultLineWidth)
        #expect(shapes[1].geometry == .rectangle(CGRect(x: -50, y: 5, width: 30, height: 40)))
        #expect(shapes[1].fill == DrawColor(red: 1, green: 214.0 / 255, blue: 0, alpha: 85.0 / 255))
        #expect(shapes[1].lineWidth == 2)
    }

    @Test
    func normalizedCoordinatesAreFractionsOfTheMainDisplay() throws {
        let call = try input(#"{"action":"draw","coordinate_space":"screen_normalized","shapes":[{"type":"ellipse","x":0.25,"y":0.5,"width":0.5,"height":0.25},{"type":"path","points":[{"x":0,"y":0},{"x":1,"y":1}]},{"type":"text","x":0.5,"y":0.5,"text":" Here ","color":"white"}]}"#)
        let shapes = try DrawPlan.shapes(call) { CGRect(x: 100, y: 50, width: 1920, height: 1080) }
        try #require(shapes.count == 3)
        #expect(shapes[0].geometry == .ellipse(CGRect(x: 580, y: 590, width: 960, height: 270)))
        #expect(shapes[1].geometry == .path([CGPoint(x: 100, y: 50), CGPoint(x: 2020, y: 1130)]))
        #expect(shapes[2].geometry == .text("Here", at: CGPoint(x: 1060, y: 590), fontSize: DrawPlan.defaultFontSize))
        #expect(shapes[2].stroke == DrawColor.named["white"])
    }

    @Test(arguments: [
        #"{"action":"draw"}"#,
        #"{"action":"draw","shapes":[]}"#,
        #"{"action":"draw","shapes":[{"type":"star","x":1,"y":1}]}"#,
        #"{"action":"draw","shapes":[{"type":"line","x":1,"y":1}]}"#,
        #"{"action":"draw","shapes":[{"type":"rectangle","x":1,"y":1,"width":0,"height":5}]}"#,
        #"{"action":"draw","shapes":[{"type":"path","points":[{"x":1,"y":1}]}]}"#,
        #"{"action":"draw","shapes":[{"type":"text","x":1,"y":1,"text":"  "}]}"#,
        ##"{"action":"draw","shapes":[{"type":"line","x":1,"y":1,"to_x":2,"to_y":2,"color":"#12345"}]}"##,
        #"{"action":"draw","shapes":[{"type":"line","x":1,"y":1,"to_x":2,"to_y":2,"line_width":0}]}"#,
        #"{"action":"draw","coordinate_space":"screen_normalized","shapes":[{"type":"line","x":0.5,"y":0.5,"to_x":400,"to_y":0.5}]}"#
    ])
    func refusesInvalidShapes(_ json: String) throws {
        let call = try input(json)
        #expect(throws: DesktopControlError.self) {
            try DrawPlan.shapes(call) { CGRect(x: 0, y: 0, width: 1920, height: 1080) }
        }
    }

    @Test
    func durationIsOptionalAndLimited() throws {
        #expect(try DrawPlan.duration(try input(#"{"action":"draw"}"#)) == nil)
        #expect(try DrawPlan.duration(try input(#"{"action":"draw","duration":2.5}"#)) == 2.5)
        #expect(throws: DesktopControlError.self) { try DrawPlan.duration(try input(#"{"action":"draw","duration":0}"#)) }
        #expect(throws: DesktopControlError.self) { try DrawPlan.duration(try input(#"{"action":"draw","duration":3601}"#)) }
    }

    @Test
    func shapesSurviveTheTripToTheOverlayProcess() throws {
        let call = try input(#"{"action":"draw","shapes":[{"type":"arrow","x":1,"y":2,"to_x":3,"to_y":4},{"type":"text","x":5,"y":6,"text":"a"},{"type":"path","points":[{"x":0,"y":0},{"x":1,"y":1}],"fill":"blue"}]}"#)
        let shapes = try DrawPlan.shapes(call) { .zero }
        let line = try JSONEncoder().encode(shapes)
        #expect(!line.contains(0x0A))
        #expect(try JSONDecoder().decode([DrawShape].self, from: line) == shapes)
    }

    /// The view of a display at (-500, 30) draws desktop points, y down.
    @MainActor
    @Test
    func theOverlayDrawsAtDesktopPoints() throws {
        let view = DrawOverlayView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.desktopOrigin = CGPoint(x: -500, y: 30)
        view.shapes = [DrawShape(
            geometry: .rectangle(CGRect(x: -490, y: 40, width: 20, height: 20)),
            stroke: DrawColor(red: 0, green: 1, blue: 0, alpha: 1),
            fill: DrawColor(red: 0, green: 1, blue: 0, alpha: 1),
            lineWidth: 2
        )]
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsWide / 200
        // Inside the rectangle: 20 points from the left and from the top.
        let inside = try #require(bitmap.colorAt(x: 20 * scale, y: 20 * scale))
        #expect(inside.alphaComponent > 0.9)
        #expect(inside.greenComponent > 0.8)
        #expect(inside.redComponent < 0.3)
        // The same distance from the bottom, and far from the shape: nothing.
        #expect((bitmap.colorAt(x: 20 * scale, y: 80 * scale)?.alphaComponent ?? 0) < 0.05)
        #expect((bitmap.colorAt(x: 150 * scale, y: 20 * scale)?.alphaComponent ?? 0) < 0.05)
    }
}
