import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ToolCore

extension DesktopController {
    // MARK: Resolution

    /// What a look-up of an element_ref found.
    enum ReferenceLookup {
        case found(ResolvedElement)
        /// The reference leads to no element. `visitIsComplete` is true when
        /// that is certain: its app or window is gone, or a complete search of
        /// its window found no element with its role and fingerprint. It is
        /// false when something could not be read, the search was cut short or
        /// skipped nodes that did not answer, or elements were found that
        /// cannot be taken for the reference's.
        case gone(visitIsComplete: Bool)
    }

    static func resolveReference(_ reference: DesktopElementReference) throws -> ResolvedElement {
        guard case let .found(resolved) = try lookUpReference(reference) else {
            throw DesktopControlError.staleElementReference
        }
        return resolved
    }

    /// Looks the element of a reference up: at its path, else relocated in its
    /// window. Throws when the app does not answer. `visitBudget` is the
    /// seconds the relocation search may take.
    static func lookUpReference(
        _ reference: DesktopElementReference, visitBudget: Double = DesktopElementPolicy.visitTimeBudget
    ) throws -> ReferenceLookup {
        guard let app = NSRunningApplication(processIdentifier: reference.pid), !app.isTerminated else {
            return .gone(visitIsComplete: true)
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "pid \(reference.pid)"
        let application = AXUIElementCreateApplication(reference.pid)
        prepareAXMessaging(application)
        /// Tells a timeout (the app does not answer) apart from a missing value.
        func read(_ element: AXUIElement, _ attribute: String) throws -> CFTypeRef? {
            var raw: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
            if result == .cannotComplete { throw DesktopControlError.applicationNotResponding(appName) }
            return result == .success ? raw : nil
        }

        let window: AXUIElement
        switch reference.window {
        case let .windowID(windowID):
            let selection: AXWindowSelection
            do {
                selection = try selectedAXWindow(DesktopRunInput(action: "list_elements", window_id: windowID))
            } catch let DesktopControlError.accessibilityFailed(_, error) where error == .cannotComplete {
                throw DesktopControlError.applicationNotResponding(appName)
            } catch DesktopControlError.windowNotFound {
                return .gone(visitIsComplete: true)
            } catch {
                return .gone(visitIsComplete: false)
            }
            guard selection.pid == reference.pid else { return .gone(visitIsComplete: true) }
            window = selection.element
        case let .windowIndex(index, titlePrefix):
            guard let windows = try read(application, kAXWindowsAttribute) as? [AXUIElement] else {
                return .gone(visitIsComplete: false)
            }
            let titles = try windows.map { try read($0, kAXTitleAttribute) as? String }
            guard let resolved = DesktopElementReference.resolveWindowIndex(titles: titles, index: index, titlePrefix: titlePrefix) else {
                return .gone(visitIsComplete: true)
            }
            window = windows[resolved]
        }

        // The element may be served by another process than its window's app
        // (web content of Safari or WKWebView, the Open and Save panels): the
        // window's pid is what the reference recorded, and the path from the
        // window and the fingerprint still pin the element down. A window of
        // another process is never searched, so never relocated into.
        guard let windowPID = elementPID(window) else { return .gone(visitIsComplete: false) }
        guard windowPID == reference.pid else { return .gone(visitIsComplete: true) }
        if let resolved = try elementAtPath(of: reference, in: window, read: read, appName: appName) {
            return .found(resolved)
        }
        return relocateReference(reference, in: window, timeBudget: visitBudget)
    }

    /// The element at the reference's path below `window`, nil when the path
    /// no longer leads to it: an index is missing, the element is gone, or its
    /// role or fingerprint differ. Throws when the app does not answer.
    private static func elementAtPath(
        of reference: DesktopElementReference,
        in window: AXUIElement,
        read: (AXUIElement, String) throws -> CFTypeRef?,
        appName: String
    ) throws -> ResolvedElement? {
        var current = window
        for index in reference.path {
            guard let children = try read(current, kAXChildrenAttribute) as? [AXUIElement],
                  children.indices.contains(index) else {
                return nil
            }
            current = children[index]
        }
        let snapshot: AXSnapshot
        switch readAXSnapshot(current) {
        case let .snapshot(read): snapshot = read
        case .gone: return nil
        case .unresponsive: throw DesktopControlError.applicationNotResponding(appName)
        }
        guard snapshot.role == reference.role else { return nil }
        let scope = elementScope(for: AXWindowSelection(element: window, pid: reference.pid, expected: nil)).scope
        let info = makeElementInfo(
            current, snapshot: snapshot, role: reference.role, actions: axActions(current),
            valueSettable: isValueSettable(current), scope: scope, path: reference.path
        )
        // The same path may now lead to another element (siblings inserted or
        // removed, or the element changed): only the recorded one is accepted.
        guard DesktopElementReference.fingerprint(of: info) == reference.fingerprint else { return nil }
        return ResolvedElement(element: current, info: info, scope: scope, path: reference.path)
    }

    /// The element of a reference whose path no longer leads to it, searched
    /// in the same window only, with the usual node and time budgets and
    /// without the interactive filter, among the elements with the reference's
    /// role and fingerprint (`DesktopElementReference.relocation`). The visit
    /// stops at a second match, which makes the reference stale anyway. Without
    /// a relocation the reference is gone only when the visit was complete and
    /// found no element at all with its role and fingerprint.
    private static func relocateReference(
        _ reference: DesktopElementReference, in window: AXUIElement, timeBudget: Double
    ) -> ReferenceLookup {
        let scope = elementScope(for: AXWindowSelection(element: window, pid: reference.pid, expected: nil)).scope
        let visit = visitElements(
            in: scope, maxDepth: DesktopElementReference.maximumPathDepth, interactiveOnly: false,
            roleFilter: nil, query: nil, relocating: reference, timeBudget: timeBudget, limit: 2
        )
        guard case let .relocated(index) = DesktopElementReference.relocation(
            of: reference, candidates: visit.matches.map(\.info), visitIsComplete: visit.isComplete
        ) else {
            return .gone(visitIsComplete: visit.isComplete && visit.matches.isEmpty)
        }
        var match = visit.matches[index]
        match.relocated = true
        return .found(match)
    }

    /// Checks that the selectors of an element action fit the element_ref: no
    /// title or window_index, an app selector that selects the app that owns
    /// it, a window_id that is its window.
    static func validateReference(_ reference: DesktopElementReference, against input: DesktopRunInput) throws {
        try DesktopElementPolicy.validateReferenceSelectors(title: input.title, windowIndex: input.window_index)
        if hasAppSelectors(input) {
            guard let app = matchingRunningApp(input, defaultToFrontmost: false) else { throw DesktopControlError.appNotFound }
            guard app.processIdentifier == reference.pid else {
                throw DesktopControlError.invalidArgument(
                    "pid/bundle_id/app_name", "must select the application that owns element_ref, or be omitted."
                )
            }
        }
        if let windowID = input.window_id {
            guard case let .windowID(anchorID) = reference.window, anchorID == windowID else {
                throw DesktopControlError.invalidArgument("window_id", "must match the window of element_ref, or be omitted.")
            }
        }
    }

    /// Resolves the target of an element action from element_ref, or from
    /// query and identifier (each optional, with an optional role) in the
    /// selected window. A relocated element_ref comes back with `relocated`.
    static func resolveElementTarget(_ input: DesktopRunInput, action: String) throws -> ResolvedElement {
        try requireAccessibility()
        prepareAXMessaging()
        let selectors = try DesktopElementPolicy.validatedElementSelectors(
            elementRef: input.element_ref, query: input.query, identifier: input.identifier
        )

        if let rawReference = selectors.reference {
            let reference = try DesktopElementReference(parsing: rawReference)
            try validateReference(reference, against: input)
            return try resolveReference(reference)
        }

        guard !selectors.isEmpty else { throw DesktopControlError.missingArgument("element_ref, query, or identifier", action) }
        let query = selectors.query
        let identifier = selectors.identifier
        let roleFilter = try DesktopElementPolicy.normalizedRoleFilter(input.role)
        let maxDepth = try boundedInteger(input.max_depth ?? 30, name: "max_depth", range: 1...60)
        let interactiveOnly = input.interactive_only ?? true
        let selection: AXWindowSelection
        do {
            selection = try elementWindowSelection(input)
        } catch let DesktopControlError.accessibilityFailed(_, error) where error == .cannotComplete {
            throw DesktopControlError.applicationNotResponding(selectedApplicationLabel(input))
        }
        let scope = elementScope(for: selection).scope
        let visit = visitElements(
            in: scope, maxDepth: maxDepth, interactiveOnly: interactiveOnly,
            roleFilter: roleFilter, query: query, identifier: identifier, limit: maximumResolutionMatches
        )
        let candidates = visit.matches.map(\.info)
        switch DesktopElementPolicy.choose(candidates, query: query, visitIsComplete: visit.isComplete) {
        case let .unique(index):
            return visit.matches[index]
        case let .ambiguous(indices):
            throw DesktopControlError.operationFailed(DesktopElementPolicy.ambiguityMessage(
                query: query, identifier: identifier, candidates: indices.map { candidates[$0] }, scope: scope.phrase
            ))
        case let .incomplete(indices):
            throw DesktopControlError.operationFailed(
                DesktopElementPolicy.incompleteVisitMessage(
                    query: query, identifier: identifier, candidates: indices.map { candidates[$0] }, scope: scope.phrase,
                    truncation: visit.truncationNote(limit: maximumResolutionMatches, appName: scope.appLabel)
                )
            )
        case .noMatch:
            let message = DesktopElementPolicy.noMatchMessage(
                query: query, identifier: identifier, role: input.role?.nilIfBlank,
                scope: scope.phrase, interactiveOnly: interactiveOnly
            )
            let truncation = visit.isComplete ? "" : " " + visit.truncationNote(limit: maximumResolutionMatches, appName: scope.appLabel)
            throw DesktopControlError.operationFailed(message + truncation)
        }
    }

    // MARK: Live elements (hit test and focus)

    /// The window containing `element` and the child-index path down to it,
    /// climbing kAXParent; the path is nil when an index cannot be verified.
    static func ancestry(of element: AXUIElement) -> (window: AXUIElement?, path: [Int]?) {
        var reversedPath: [Int] = []
        var pathIsValid = true
        var current = element
        for _ in 0...DesktopElementReference.maximumPathDepth {
            let role = copyAXString(current, attribute: kAXRoleAttribute as CFString)
            if role == kAXWindowRole {
                return (current, pathIsValid ? Array(reversedPath.reversed()) : nil)
            }
            if role == kAXApplicationRole { break }
            guard let parent = try? copyAXElement(current, attribute: kAXParentAttribute as CFString, operation: "read parent") else {
                break
            }
            if pathIsValid {
                if let children = copyAXRaw(parent, attribute: kAXChildrenAttribute as CFString) as? [AXUIElement],
                   let index = children.firstIndex(where: { CFEqual($0, current) }) {
                    reversedPath.append(index)
                } else {
                    pathIsValid = false
                }
            }
            current = parent
        }
        let window = try? copyAXElement(element, attribute: kAXWindowAttribute as CFString, operation: "read window")
        return (window, nil)
    }

    /// Describes an element obtained outside a tree visit (hit test, focus),
    /// with a ref when its path from the window can be verified. It belongs to
    /// the app that owns its window, even when another process serves it.
    static func describeLiveElement(_ element: AXUIElement) -> ResolvedElement? {
        guard let snapshot = axSnapshot(element), let role = snapshot.role else { return nil }
        let (window, path) = ancestry(of: element)
        guard let pid = window.flatMap(elementPID) ?? elementPID(element) else { return nil }
        let scope = window.map { elementScope(for: AXWindowSelection(element: $0, pid: pid, expected: nil)).scope }
            ?? appOnlyScope(pid: pid)
        let info = makeElementInfo(
            element, snapshot: snapshot, role: role, actions: axActions(element),
            valueSettable: isValueSettable(element), scope: scope, path: path
        )
        return ResolvedElement(element: element, info: info, scope: scope, path: path)
    }

    /// The element under a desktop point, read before any event is posted.
    static func hitTest(at point: CGPoint) -> ResolvedElement? {
        elementAtPoint(point).flatMap(describeLiveElement)
    }

    /// The raw Accessibility hit test at a desktop point; nil without
    /// Accessibility or when the hit test fails.
    static func elementAtPoint(_ point: CGPoint) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        prepareAXMessaging()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else {
            return nil
        }
        return element
    }

    /// "AXButton 'Save'" from one snapshot read, without the ancestry walk of
    /// `describeLiveElement`; nil when the element cannot be read.
    static func briefDescription(of element: AXUIElement) -> String? {
        guard let snapshot = axSnapshot(element), let role = snapshot.role else { return nil }
        return DesktopElementPolicy.describe(DesktopElementPolicy.makeInfo(
            role: role, subrole: snapshot.subrole, title: snapshot.title, description: snapshot.description,
            placeholder: snapshot.placeholder, identifier: snapshot.identifier
        ))
    }

    static func applicationName(of pid: pid_t) -> String {
        let app = NSRunningApplication(processIdentifier: pid)
        return app?.localizedName ?? app?.bundleIdentifier ?? "pid \(pid)"
    }

    /// The app a window selection refers to, named in errors raised before the
    /// window itself is resolved: the owner of window_id, else the app picked
    /// by pid, bundle_id, or app_name, else the frontmost app (the same order
    /// as `selectedAXWindow`).
    static func selectedApplicationLabel(_ input: DesktopRunInput) -> String {
        let pid = input.window_id != nil
            ? windowRecords(onScreenOnly: false, matching: input).first?.pid
            : matchingRunningApp(input, defaultToFrontmost: true)?.processIdentifier
        return pid.map(applicationName(of:)) ?? "The application"
    }

    /// Whether `element` is `ancestor` or one of its descendants, climbing
    /// kAXParent at most `maximumDepth` levels; a read error counts as no.
    static func isElement(_ element: AXUIElement, sameAsOrBelow ancestor: AXUIElement, maximumDepth: Int = 64) -> Bool {
        var current = element
        for _ in 0..<maximumDepth {
            if CFEqual(current, ancestor) { return true }
            guard let parent = try? copyAXElement(current, attribute: kAXParentAttribute as CFString, operation: "read parent") else {
                return false
            }
            current = parent
        }
        return CFEqual(current, ancestor)
    }

    static func focusedUIElement(of pid: pid_t) -> AXUIElement? {
        try? copyAXElement(AXUIElementCreateApplication(pid), attribute: kAXFocusedUIElementAttribute as CFString, operation: "read focused element")
    }

    static func describeFocusedElement(of pid: pid_t) -> ResolvedElement? {
        guard AXIsProcessTrusted() else { return nil }
        prepareAXMessaging()
        return focusedUIElement(of: pid).flatMap(describeLiveElement)
    }

    static func systemFocusedApplicationPID() -> pid_t? {
        guard let application = try? copyAXElement(
            AXUIElementCreateSystemWide(), attribute: kAXFocusedApplicationAttribute as CFString, operation: "read focused application"
        ) else {
            return nil
        }
        return elementPID(application)
    }

    /// The app that receives keyboard input, from the system-wide focused
    /// application of Accessibility. Unlike `currentFrontmost()`, which reports
    /// the app in front and falls back to NSWorkspace, there is deliberately no
    /// fallback here: NSWorkspace's frontmost app can be stale in this one-shot
    /// worker, so an Accessibility error leaves the focus unknown (nil), which
    /// callers treat as the focus not obtained, or as a reason to stop the input.
    static func keyboardFocusPID() -> pid_t? {
        systemFocusedApplicationPID()
    }

    static func describeSystemFocusedElement() -> ResolvedElement? {
        guard AXIsProcessTrusted() else { return nil }
        prepareAXMessaging()
        guard let element = try? copyAXElement(
            AXUIElementCreateSystemWide(), attribute: kAXFocusedUIElementAttribute as CFString, operation: "read focused element"
        ) else {
            return nil
        }
        return describeLiveElement(element)
    }

    /// True only when the app with the keyboard focus is the target's app and
    /// its focused element is the target or one of its descendants. Any
    /// Accessibility error or timeout on the way counts as not focused.
    static func hasKeyboardFocus(_ target: ResolvedElement) -> Bool {
        guard keyboardFocusPID() == target.pid, let focused = focusedUIElement(of: target.pid) else { return false }
        return isElement(focused, sameAsOrBelow: target.element)
    }

    static func stackedWindows() -> [DesktopElementPolicy.StackedWindow] {
        guard let dictionaries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return dictionaries.compactMap { dictionary in
            guard let pid = (dictionary[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsDictionary = dictionary[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary) else {
                return nil
            }
            return DesktopElementPolicy.StackedWindow(
                pid: pid,
                appName: dictionary[kCGWindowOwnerName as String] as? String,
                bounds: bounds,
                alpha: (dictionary[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                layer: (dictionary[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            )
        }
    }
}
