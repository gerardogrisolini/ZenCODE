import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ToolCore

/// Live Accessibility reads for element actions. Everything here only gathers
/// attributes; filtering, matching, and refs are decided by the pure
/// `DesktopElementPolicy` and `DesktopElementReference` types.
extension DesktopController {
    static let elementMessagingTimeout: Float = 1
    static let elementNodeBudget = DesktopElementPolicy.visitNodeBudget
    static let maximumResolutionMatches = 500
    static let maximumActionNames = 32

    /// The app and window that own a set of elements, plus the anchor used to
    /// encode refs (nil when the window cannot be anchored).
    struct ElementScope {
        let pid: pid_t
        let appName: String?
        let window: AXUIElement?
        let windowTitle: String?
        let anchor: DesktopElementReference.WindowAnchor?
        let hostsZen: Bool

        var appLabel: String { appName ?? "pid \(pid)" }

        /// "window 'Project' of Final Cut Pro".
        var phrase: String {
            if let windowTitle { return "window '\(windowTitle)' of \(appLabel)" }
            return window == nil ? appLabel : "the untitled window of \(appLabel)"
        }
    }

    struct ResolvedElement {
        let element: AXUIElement
        let info: DesktopElementInfo
        let scope: ElementScope
        let path: [Int]?
        /// True when an element_ref was relocated in its window
        /// (`relocateReference`): `info.ref` is the new reference.
        var relocated = false
        var pid: pid_t { scope.pid }
        var phrase: String { DesktopElementPolicy.locationPhrase(info) }
        var relocationNote: String? { relocated ? DesktopElementReference.relocationNote : nil }
    }

    struct ElementVisit {
        var matches: [ResolvedElement] = []
        var visited = 0
        /// Nodes skipped because the app did not answer (`.cannotComplete`).
        var unresponsiveNodes = 0
        var stoppedByNodeBudget = false
        var stoppedByTimeBudget = false
        var stoppedByLimit = false

        /// False when the visit stopped early (node or time budget, match
        /// limit) or skipped nodes that did not answer.
        var isComplete: Bool {
            !stoppedByNodeBudget && !stoppedByTimeBudget && !stoppedByLimit && unresponsiveNodes == 0
        }

        var budgetNote: String? {
            if stoppedByTimeBudget {
                return "The Accessibility tree visit stopped at the \(Int(DesktopElementPolicy.visitTimeBudget))-second time budget after \(visited) node(s), so results may be incomplete; narrow it with query, role, or max_depth."
            }
            if stoppedByNodeBudget {
                return "The Accessibility tree visit stopped at the \(DesktopElementPolicy.visitNodeBudget)-node budget, so results may be incomplete; narrow it with query, role, or max_depth."
            }
            return nil
        }

        /// Why the visit of a query is incomplete, for resolution errors.
        func truncationNote(limit: Int, appName: String) -> String {
            var notes: [String] = []
            if let budgetNote { notes.append(budgetNote) }
            if stoppedByLimit { notes.append("The visit stopped after \(limit) matching elements.") }
            if unresponsiveNodes > 0 {
                notes.append(DesktopElementPolicy.unresponsiveNote(appName: appName, nodes: unresponsiveNodes))
            }
            return notes.joined(separator: " ")
        }
    }

    struct AXSnapshot {
        var role: String?
        var subrole: String?
        var roleDescription: String?
        var title: String?
        var description: String?
        var placeholder: String?
        var identifier: String?
        var enabled: Bool?
        var focused: Bool?
        var frame: CGRect?
        var children: [AXUIElement] = []
    }

    enum AXSnapshotRead {
        case snapshot(AXSnapshot)
        /// The element no longer exists (`.invalidUIElement`).
        case gone
        /// The app did not answer within the messaging timeout (`.cannotComplete`).
        case unresponsive
    }

    private static let snapshotAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXTitleAttribute,
        kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute,
        kAXEnabledAttribute, kAXFocusedAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXChildrenAttribute
    ]

    // MARK: Attribute reads

    /// Bounds every AX request of this one-shot worker so a slow or hung app
    /// cannot stall the call: globally (system-wide element) and for `application`.
    static func prepareAXMessaging(_ application: AXUIElement? = nil) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), elementMessagingTimeout)
        if let application {
            AXUIElementSetMessagingTimeout(application, elementMessagingTimeout)
        }
    }

    /// Reads the descriptive attributes of an element in one round trip; nil
    /// when it no longer exists or does not answer.
    static func axSnapshot(_ element: AXUIElement) -> AXSnapshot? {
        guard case let .snapshot(snapshot) = readAXSnapshot(element) else { return nil }
        return snapshot
    }

    /// Reads the descriptive attributes of an element in one round trip,
    /// telling a vanished element apart from one whose app does not answer.
    static func readAXSnapshot(_ element: AXUIElement) -> AXSnapshotRead {
        var raw: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element, snapshotAttributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw
        )
        var values: [AnyObject?]
        if result == .success, let raw, CFArrayGetCount(raw) == snapshotAttributes.count {
            values = (raw as NSArray).map { item -> AnyObject? in
                let object = item as AnyObject
                if CFGetTypeID(object) == AXValueGetTypeID(), AXValueGetType(object as! AXValue) == .axError {
                    return nil
                }
                return object
            }
        } else if result == .invalidUIElement {
            return .gone
        } else if result == .cannotComplete {
            return .unresponsive
        } else {
            values = snapshotAttributes.map { copyAXRaw(element, attribute: $0 as CFString) as AnyObject? }
        }
        var snapshot = AXSnapshot()
        snapshot.role = values[0] as? String
        snapshot.subrole = values[1] as? String
        snapshot.roleDescription = DesktopElementPolicy.textValue(values[2])
        snapshot.title = DesktopElementPolicy.textValue(values[3])
        snapshot.description = DesktopElementPolicy.textValue(values[4])
        snapshot.placeholder = DesktopElementPolicy.textValue(values[5])
        snapshot.identifier = DesktopElementPolicy.textValue(values[6])
        snapshot.enabled = (values[7] as? NSNumber)?.boolValue
        snapshot.focused = (values[8] as? NSNumber)?.boolValue
        if let origin = axPoint(values[9]), let extent = axSize(values[10]) {
            snapshot.frame = CGRect(origin: origin, size: extent)
        }
        snapshot.children = values[11] as? [AXUIElement] ?? []
        return .snapshot(snapshot)
    }

    static func axActions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let names = names as? [String] else { return [] }
        return Array(names.prefix(maximumActionNames))
    }

    static func isValueSettable(_ element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    /// The element's value as text, never for secure fields. Long text areas
    /// (a terminal scrollback, a document) are read only up to the reported
    /// bound; `limit` is the characters kept (200 for list_elements, one more
    /// than a text for read_text).
    static func axDisplayValue(
        _ element: AXUIElement, role: String, subrole: String?, limit: Int = DesktopElementPolicy.maximumValueCharacters
    ) -> String? {
        guard !DesktopElementPolicy.isSecure(role: role, subrole: subrole) else { return nil }
        if role == kAXTextAreaRole,
           let length = (copyAXRaw(element, attribute: kAXNumberOfCharactersAttribute as CFString) as? NSNumber)?.intValue,
           length > 4 * limit {
            var range = CFRange(location: 0, length: limit + 1)
            guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
            var raw: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &raw
            ) == .success else {
                return nil
            }
            return DesktopElementPolicy.textValue(raw)
        }
        return DesktopElementPolicy.textValue(copyAXRaw(element, attribute: kAXValueAttribute as CFString))
    }

    static func elementPID(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid > 0 ? pid : nil
    }

    static func makeElementInfo(
        _ element: AXUIElement,
        snapshot: AXSnapshot,
        role: String,
        actions: [String],
        valueSettable: Bool,
        scope: ElementScope,
        path: [Int]?,
        valueLimit: Int = DesktopElementPolicy.maximumValueCharacters
    ) -> DesktopElementInfo {
        var info = DesktopElementPolicy.makeInfo(
            role: role,
            subrole: snapshot.subrole,
            roleDescription: snapshot.roleDescription,
            title: snapshot.title,
            description: snapshot.description,
            value: axDisplayValue(element, role: role, subrole: snapshot.subrole, limit: valueLimit),
            placeholder: snapshot.placeholder,
            identifier: snapshot.identifier,
            enabled: snapshot.enabled,
            focused: snapshot.focused,
            valueSettable: valueSettable,
            frame: snapshot.frame,
            actions: actions,
            pid: scope.pid,
            appName: scope.appName,
            windowTitle: scope.windowTitle,
            hostsZen: scope.hostsZen,
            valueLimit: valueLimit
        )
        if let path, let anchor = scope.anchor {
            info.ref = DesktopElementReference(
                pid: scope.pid, window: anchor, path: path, role: role,
                fingerprint: DesktopElementReference.fingerprint(of: info)
            ).encoded
        }
        return info
    }

    /// Re-reads an element; nil once it no longer exists.
    static func describeElement(_ element: AXUIElement, scope: ElementScope, path: [Int]?) -> DesktopElementInfo? {
        guard let snapshot = axSnapshot(element), let role = snapshot.role else { return nil }
        return makeElementInfo(
            element, snapshot: snapshot, role: role, actions: axActions(element),
            valueSettable: isValueSettable(element), scope: scope, path: path
        )
    }

    // MARK: Windows and scopes

    static func hasAppSelectors(_ input: DesktopRunInput) -> Bool {
        input.pid != nil || input.bundle_id?.nilIfBlank != nil || input.app_name?.nilIfBlank != nil
    }

    static func hasWindowSelectors(_ input: DesktopRunInput) -> Bool {
        input.window_id != nil || input.window_index != nil || input.title?.nilIfBlank != nil
    }

    static func hasElementSelectors(_ input: DesktopRunInput) -> Bool {
        input.element_ref?.nilIfBlank != nil || input.query?.nilIfBlank != nil || input.identifier?.nilIfBlank != nil
    }

    /// The window searched by list_elements and query: the window selectors of
    /// the window actions when present, otherwise the focused, main, or first
    /// window of the frontmost app.
    static func elementWindowSelection(_ input: DesktopRunInput) throws -> AXWindowSelection {
        try requireAccessibility()
        if hasAppSelectors(input) || hasWindowSelectors(input) {
            let selection = try selectedAXWindow(input)
            prepareAXMessaging(AXUIElementCreateApplication(selection.pid))
            return selection
        }
        guard let frontmost = currentFrontmostApplication() else { throw DesktopControlError.appNotFound }
        let pid = frontmost.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        prepareAXMessaging(application)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            do {
                return try AXWindowSelection(
                    element: copyAXElement(application, attribute: attribute as CFString, operation: "read window"),
                    pid: pid, expected: nil
                )
            } catch let DesktopControlError.accessibilityFailed(operation, error) {
                switch error {
                case .noValue, .attributeUnsupported, .invalidUIElement:
                    continue
                case .cannotComplete:
                    throw DesktopControlError.applicationNotResponding(
                        frontmost.localizedName ?? frontmost.bundleIdentifier ?? "pid \(pid)"
                    )
                default:
                    throw DesktopControlError.accessibilityFailed(operation, error)
                }
            }
        }
        var rawWindows: CFTypeRef?
        switch AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) {
        case .success:
            if let first = (rawWindows as? [AXUIElement])?.first {
                return AXWindowSelection(element: first, pid: pid, expected: nil)
            }
        case .noValue, .attributeUnsupported:
            break
        case .cannotComplete:
            throw DesktopControlError.applicationNotResponding(
                frontmost.localizedName ?? frontmost.bundleIdentifier ?? "pid \(pid)"
            )
        case let error:
            throw DesktopControlError.accessibilityFailed("read windows", error)
        }
        throw DesktopControlError.windowNotFound
    }

    static func axWindowIndex(_ window: AXUIElement, pid: pid_t) -> Int? {
        guard let windows = copyAXRaw(AXUIElementCreateApplication(pid), attribute: kAXWindowsAttribute as CFString) as? [AXUIElement],
              let index = windows.firstIndex(where: { CFEqual($0, window) }),
              index <= DesktopElementReference.maximumWindowIndex else {
            return nil
        }
        return index
    }

    /// Reads a title, telling a failed read (timeout or AX error) from a window
    /// that has no title (`.noValue`, `.attributeUnsupported`).
    static func readAXTitle(_ element: AXUIElement) -> (title: String?, failed: Bool) {
        var raw: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &raw) {
        case .success: return (raw as? String, false)
        case .noValue, .attributeUnsupported: return (nil, false)
        default: return (nil, true)
        }
    }

    static func elementScope(for selection: AXWindowSelection) -> (scope: ElementScope, window: DesktopWindowInfo) {
        let windowInfo = axWindowInfo(selection)
        let anchor: DesktopElementReference.WindowAnchor?
        if let windowID = windowInfo.window_id {
            anchor = .windowID(windowID)
        } else if let index = axWindowIndex(selection.element, pid: selection.pid) {
            // A title that could not be read leaves the window unanchored (no
            // refs) instead of claiming that it is untitled.
            let read = readAXTitle(selection.element)
            anchor = DesktopElementReference.indexAnchor(index: index, title: read.title, titleReadFailed: read.failed)
        } else {
            anchor = nil
        }
        let scope = ElementScope(
            pid: selection.pid,
            appName: NSRunningApplication(processIdentifier: selection.pid)?.localizedName ?? windowInfo.app_name,
            window: selection.element,
            windowTitle: windowInfo.title,
            anchor: anchor,
            hostsZen: DesktopHostApplication.current()?.pid == selection.pid
        )
        return (scope, windowInfo)
    }

    static func appOnlyScope(pid: pid_t) -> ElementScope {
        ElementScope(
            pid: pid,
            appName: NSRunningApplication(processIdentifier: pid)?.localizedName,
            window: nil,
            windowTitle: nil,
            anchor: nil,
            hostsZen: DesktopHostApplication.current()?.pid == pid
        )
    }

    // MARK: Tree visit

    /// Depth-first, in child order, below the scope's window. Bounded by
    /// `maxDepth`, the node budget, the time budget, and `limit` matches.
    /// `identifier` keeps only the elements whose AXIdentifier is exactly it.
    /// `relocating` keeps only the elements with the role and fingerprint of
    /// that reference, and also those without an on-screen frame, so that a
    /// relocation counts every element that could be the reference's.
    /// `includeFrameless` also keeps elements without a positive on-screen frame
    /// (read_text, whose text remains useful off screen or when AX has no frame).
    /// `timeBudget` is the seconds the visit may take; wait_for shortens it to
    /// the time it has left. `valueLimit` is the characters kept of each returned
    /// value (read_text reads more than the 200 of list_elements); query matching
    /// reads the full AX value separately, so the output cap cannot hide a match.
    static func visitElements(
        in scope: ElementScope,
        maxDepth: Int,
        interactiveOnly: Bool,
        roleFilter: String?,
        query: String?,
        identifier: String? = nil,
        relocating reference: DesktopElementReference? = nil,
        timeBudget: Double = DesktopElementPolicy.visitTimeBudget,
        valueLimit: Int = DesktopElementPolicy.maximumValueCharacters,
        includeFrameless: Bool = false,
        limit: Int
    ) -> ElementVisit {
        var visit = ElementVisit()
        guard let window = scope.window else { return visit }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeBudget))
        var stack: [(element: AXUIElement, path: [Int], depth: Int)] = []
        func push(_ children: [AXUIElement], parentPath: [Int], depth: Int) {
            for (index, child) in children.enumerated().reversed() where index <= DesktopElementReference.maximumChildIndex {
                stack.append((child, parentPath + [index], depth))
            }
        }
        var rootChildren: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &rootChildren) == .cannotComplete {
            visit.unresponsiveNodes += 1
        }
        push(rootChildren as? [AXUIElement] ?? [], parentPath: [], depth: 1)

        while let node = stack.popLast() {
            if visit.visited >= elementNodeBudget { visit.stoppedByNodeBudget = true; break }
            if clock.now >= deadline { visit.stoppedByTimeBudget = true; break }
            visit.visited += 1
            let snapshot: AXSnapshot
            switch readAXSnapshot(node.element) {
            case let .snapshot(read): snapshot = read
            case .gone: continue
            case .unresponsive:
                visit.unresponsiveNodes += 1
                continue
            }
            if node.depth < maxDepth {
                push(snapshot.children, parentPath: node.path, depth: node.depth + 1)
            }
            guard let role = snapshot.role else { continue }
            if let reference {
                // The fingerprint of the snapshot equals that of its element
                // info: blank texts count as absent in both.
                guard role == reference.role,
                      DesktopElementReference.fingerprint(
                          role: role, subrole: snapshot.subrole, title: snapshot.title,
                          description: snapshot.description, identifier: snapshot.identifier
                      ) == reference.fingerprint else { continue }
            } else if !includeFrameless {
                guard let frame = snapshot.frame, DesktopElementPolicy.isPositive(frame) else { continue }
            }
            if let roleFilter, !DesktopElementPolicy.roleMatches(roleFilter, role: role, subrole: snapshot.subrole) { continue }
            // Checked on the snapshot, before the actions are read: the info
            // keeps a non-blank AXIdentifier unchanged.
            if let identifier, !DesktopElementPolicy.identifierMatches(identifier, candidate: snapshot.identifier) { continue }
            let actions = axActions(node.element)
            let settable = isValueSettable(node.element)
            if interactiveOnly,
               !DesktopElementPolicy.isInteractive(role: role, subrole: snapshot.subrole, actions: actions, valueSettable: settable) {
                continue
            }
            let info = makeElementInfo(
                node.element, snapshot: snapshot, role: role, actions: actions,
                valueSettable: settable, scope: scope, path: node.path, valueLimit: valueLimit
            )
            if let query {
                var matchInfo = info
                // Matching uses the full AX value, while the returned info keeps
                // its bounded value. Otherwise text beyond the output cap would
                // be invisible and element_absent could be confirmed incorrectly.
                if !DesktopElementPolicy.isSecure(role: role, subrole: snapshot.subrole),
                   let fullValue = DesktopElementPolicy.textValue(
                       copyAXRaw(node.element, attribute: kAXValueAttribute as CFString)
                   ) {
                    matchInfo.value = fullValue
                }
                guard DesktopElementPolicy.matchesQuery(query, element: matchInfo) else { continue }
            }
            visit.matches.append(ResolvedElement(element: node.element, info: info, scope: scope, path: node.path))
            if visit.matches.count >= limit {
                visit.stoppedByLimit = !stack.isEmpty
                break
            }
        }
        return visit
    }
}
