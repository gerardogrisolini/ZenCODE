import CoreFoundation
import CoreGraphics
import Foundation
import ToolCore

/// Refuses input that would land in the app hosting this zen session unless
/// the caller selected that app explicitly and exactly: by pid, by bundle_id,
/// or by its whole app_name (case-insensitive). A partial app_name, element_ref,
/// query, title, and window_id never authorize the host.
enum DesktopHostInputPolicy {
    enum Decision: Equatable {
        case allow
        case refuse
        /// The selectors reach the host only through a partial app_name.
        case refuseInexactSelection
    }

    enum Kind: Equatable {
        case typeText
        case pressKey
        case pressElement
        case focusElement
        case setValue
        /// type_text aimed at an element through element_ref or query.
        case typeIntoElement
        /// click aimed at an element through element_ref or query.
        case clickElement
        /// close_window on a window of the host.
        case closeWindow
    }

    /// The app chosen by pid, bundle_id, or app_name, and whether the
    /// selectors name it exactly (`isExactSelection`).
    struct Selection: Equatable {
        let pid: Int32
        let isExact: Bool
    }

    static func decide(targetPID: Int32?, hostPID: Int32?, selection: Selection?) -> Decision {
        guard let hostPID, let targetPID, targetPID == hostPID else { return .allow }
        guard let selection, selection.pid == hostPID else { return .refuse }
        return selection.isExact ? .allow : .refuseInexactSelection
    }

    /// Whether the selectors name the app exactly, with the precedence of
    /// `matchingRunningApp`: the pid, else the bundle_id compared without case,
    /// else the whole app_name compared without case. A partial name never counts.
    static func isExactSelection(
        pid: Int32?, bundleID: String?, appName: String?,
        appPID: Int32, appBundleID: String?, appLocalizedName: String?
    ) -> Bool {
        if let pid { return pid == appPID }
        if let bundleID = bundleID?.nilIfBlank {
            return appBundleID?.caseInsensitiveCompare(bundleID) == .orderedSame
        }
        if let appName = appName?.nilIfBlank {
            return appLocalizedName?.caseInsensitiveCompare(appName) == .orderedSame
        }
        return false
    }

    private static func elementVerb(_ kind: Kind) -> String? {
        switch kind {
        case .pressElement: return "press"
        case .focusElement: return "focus"
        case .setValue: return "set the value of"
        case .typeIntoElement: return "type into"
        case .clickElement: return "click"
        case .typeText, .pressKey, .closeWindow: return nil
        }
    }

    /// "type", "press keys", "click the element", "close the window".
    private static func refusedAction(_ kind: Kind) -> String {
        switch kind {
        case .typeText: return "type"
        case .pressKey: return "press keys"
        case .closeWindow: return "close the window"
        default: return "\(elementVerb(kind) ?? "use") the element"
        }
    }

    static func refusalMessage(_ kind: Kind, appName: String) -> String {
        let hosting = "\(appName), the application hosting this zen session, so the input would go into zen itself."
        let onPurpose = "pass its exact app_name, its bundle_id, or its pid."
        switch kind {
        case .typeText:
            return "Refusing to type: keyboard focus is in \(hosting) Activate the target app first (activate_app, focus_window, or pass app_name/bundle_id/pid, element_ref, or query), then retry. To type into \(appName) on purpose, \(onPurpose)"
        case .pressKey:
            return "Refusing to press keys: keyboard focus is in \(hosting) Activate the target app first (activate_app, focus_window, focus_element, or pass app_name/bundle_id/pid), then retry; to switch apps, use activate_app rather than a shortcut such as command+tab. To press keys in \(appName) on purpose, \(onPurpose)"
        case .closeWindow:
            return "Refusing to close the window: it belongs to \(appName), the application hosting this zen session, so closing it could end zen itself. To close another app's window, select it with window_id from list_windows (hosts_zen marks the host's windows). To close a window of \(appName) on purpose, \(onPurpose)"
        case .pressElement, .focusElement, .setValue, .typeIntoElement, .clickElement:
            let verb = elementVerb(kind) ?? "use"
            return "Refusing to \(verb) the element: it belongs to \(hosting) Select the target app's window first (list_elements or query with app_name/bundle_id/pid or window_id), then retry with its element_ref. To \(verb) an element of \(appName) on purpose, \(onPurpose)"
        }
    }

    /// The refusal when app_name reaches the host only as a partial match.
    static func inexactSelectionMessage(_ kind: Kind, appName: String, selector: String) -> String {
        "Refusing to \(refusedAction(kind)): app_name '\(selector)' matches \(appName), the application hosting this zen session, only partially. To act on \(appName) on purpose, pass its exact app_name ('\(appName)'), its bundle_id, or its pid; to target another app, pass that app's exact name."
    }

    enum LandingEvent: String {
        case click
        case scroll
        case drag
    }

    /// The note added (without refusing) when a coordinate click, a scroll, or
    /// the end of a drag lands on the app hosting zen.
    static func landingNote(_ event: LandingEvent, appName: String) -> String {
        let landed = event == .drag ? "The drag ended on" : "The \(event.rawValue) landed on"
        return "\(landed) \(appName), which hosts this zen session; the intended window may be behind it. Activate the target app or use list_elements."
    }
}
