import CoreGraphics
import Foundation
import Testing
@testable import MacosTools

@MainActor
struct DesktopScreenCoordinateTests {
    private let desktop = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    @Test(arguments: [DesktopAction.moveMouse, .click, .scroll])
    func mapsTheWholeFrameToLogicalPoints(_ action: DesktopAction) throws {
        // A 768×432 JPEG from a 1920×1080-point Retina display. Neither the
        // JPEG dimensions nor the backing pixel scale belongs in the mapping.
        let input = DesktopRunInput(
            action: action.rawValue, coordinate_space: .screenNormalized,
            x: 400.0 / 768, y: 200.0 / 432, delta_y: -3
        )
        let result = try DesktopController.resolvingPointerCoordinates(input, action: action) { desktop }
        let x = try #require(result.x)
        let y = try #require(result.y)
        #expect(abs(x - 1000) < 1e-9)
        #expect(abs(y - 500) < 1e-9)
        #expect(result.delta_y == -3)
        #expect(result.coordinate_space == .desktop)
    }

    @Test
    func dragKeepsBothEndpointsInsideTheDisplay() throws {
        let input = DesktopRunInput(action: "drag", coordinate_space: .screenNormalized, x: 0, y: 0, to_x: 1, to_y: 1)
        let result = try DesktopController.resolvingPointerCoordinates(input, action: .drag) {
            CGRect(x: -1440, y: 20, width: 1440, height: 900)
        }
        #expect(result.x == -1440)
        #expect(result.y == 20)
        #expect(result.to_x == -1)
        #expect(result.to_y == 919)
    }

    @Test
    func onlyExplicitlyNormalizedStepsUseTheShare() throws {
        let json = #"{"action":"batch","steps":[{"action":"click","x":0.5,"y":1},{"action":"click","coordinate_space":"screen_normalized","x":0.5,"y":0.5}]}"#
        let batch = try JSONDecoder().decode(DesktopRunInput.self, from: Data(json.utf8))
        let steps = try DesktopBatchPolicy.plan(batch)
        try #require(steps.count == 2)
        let plain = try DesktopController.resolvingPointerCoordinates(steps[0], action: .click) {
            Issue.record("Desktop points must not need a screen share")
            return .zero
        }
        #expect(plain.x == 0.5)
        #expect(plain.y == 1)
        let normalized = try DesktopController.resolvingPointerCoordinates(steps[1], action: .click) { desktop }
        #expect(normalized.x == 960)
        #expect(normalized.y == 540)
    }

    @Test
    func refusesInvalidCoordinatesAndAmbiguousTargets() throws {
        let bad: [DesktopRunInput] = [
            .init(action: "click", coordinate_space: .screenNormalized, x: -0.01, y: 0),
            .init(action: "move_mouse", coordinate_space: .screenNormalized, x: 1, y: 1.01),
            .init(action: "scroll", coordinate_space: .screenNormalized, x: .nan, y: 1),
            .init(action: "click", coordinate_space: .screenNormalized, x: 0.3),
            .init(action: "drag", coordinate_space: .screenNormalized, x: 0.3, y: 0.4, to_x: 1),
            .init(action: "drag", coordinate_space: .screenNormalized, x: 0, y: 0, to_x: 1, to_y: .infinity),
            .init(action: "click", coordinate_space: .screenNormalized, x: 0, y: 0, element_ref: "button"),
            .init(action: "zoom", coordinate_space: .screenNormalized, x: 0, y: 0),
            .init(action: "batch", coordinate_space: .screenNormalized)
        ]
        for input in bad {
            let action = try #require(DesktopAction(rawValue: input.action))
            #expect(throws: DesktopControlError.self) {
                try DesktopController.resolvingPointerCoordinates(input, action: action) { desktop }
            }
        }
    }

    @Test
    func neverFallsBackToTheCurrentDisplay() {
        let input = DesktopRunInput(action: "click", coordinate_space: .screenNormalized, x: 0.5, y: 0.5)
        #expect(throws: DesktopControlError.self) {
            try DesktopController.resolvingPointerCoordinates(input, action: .click) { .zero }
        }
        #expect(throws: DesktopControlError.self) {
            try DesktopController.resolvingPointerCoordinates(input, action: .click) {
                try ScreenController().pointerBounds(captureID: UUID())
            }
        }
    }
}
