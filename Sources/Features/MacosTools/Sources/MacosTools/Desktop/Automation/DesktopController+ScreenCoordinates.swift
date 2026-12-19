import CoreGraphics

extension DesktopController {
    /// Resolve once per action (including each batch step), before the normal
    /// pointer validation and event posting. Never infer units from the values.
    static func resolvingPointerCoordinates(
        _ input: DesktopRunInput, action: DesktopAction, screenBounds: () throws -> CGRect
    ) throws -> DesktopRunInput {
        guard input.coordinate_space == .screenNormalized else { return input }
        switch action {
        case .moveMouse, .click, .scroll, .drag: break
        default:
            throw DesktopControlError.invalidArgument("coordinate_space", "screen_normalized is only for move_mouse, click, scroll and drag.")
        }
        guard !hasElementSelectors(input), input.display_index == nil else {
            throw DesktopControlError.invalidArgument("coordinate_space", "do not combine screen_normalized with an element selector or display_index.")
        }
        guard action == .drag || (input.to_x == nil && input.to_y == nil) else {
            throw DesktopControlError.invalidArgument("to_x/to_y", "use only for drag.")
        }
        let bounds = try screenBounds()
        guard bounds.origin.x.isFinite, bounds.origin.y.isFinite, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 1, bounds.height >= 1 else {
            throw DesktopControlError.operationFailed("The shared display has no usable bounds.")
        }

        // The maximum edge is outside a Quartz display. Keep 1.0 on the last
        // point of this display, even if a second display touches that edge.
        func coordinate(_ value: Double?, _ name: String, origin: Double, length: Double) throws -> Double {
            guard let value else { throw DesktopControlError.missingArgument(name, action.rawValue) }
            let fraction = try boundedDouble(value, name: name, range: 0...1)
            return origin + min(fraction * length, length - 1)
        }

        var resolved = input
        resolved.coordinate_space = .desktop
        resolved.x = try coordinate(input.x, "x", origin: bounds.minX, length: bounds.width)
        resolved.y = try coordinate(input.y, "y", origin: bounds.minY, length: bounds.height)
        if action == .drag {
            resolved.to_x = try coordinate(input.to_x, "to_x", origin: bounds.minX, length: bounds.width)
            resolved.to_y = try coordinate(input.to_y, "to_y", origin: bounds.minY, length: bounds.height)
        }
        return resolved
    }
}
