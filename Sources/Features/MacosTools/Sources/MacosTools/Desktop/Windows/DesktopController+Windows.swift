//  Created by Gerardo Grisolini on 30/05/26.
//
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ToolCore

extension DesktopController {
    /// `frontmostPID`, the pid of the frontmost app as the caller read it
    /// (`currentFrontmostApplication`), sets `is_frontmost_app` on its windows;
    /// callers that only pair or look up windows leave it out and save the
    /// Accessibility read.
    static func windowRecords(
        onScreenOnly: Bool, matching input: DesktopRunInput, frontmostPID: pid_t? = nil
    ) -> [DesktopWindowInfo] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.optionAll, .excludeDesktopElements]
        guard let dictionaries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let appsByPID = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let hostPID = DesktopHostApplication.current()?.pid

        return dictionaries.compactMap { dictionary in
            guard let number = (dictionary[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (dictionary[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (dictionary[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let boundsDictionary = dictionary[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  bounds.width > 1,
                  bounds.height > 1 else {
                return nil
            }

            let app = appsByPID[pid]
            let appName = (dictionary[kCGWindowOwnerName as String] as? String) ?? app?.localizedName
            let bundleID = app?.bundleIdentifier
            let title = (dictionary[kCGWindowName as String] as? String)?.nilIfBlank
            let onScreen = (dictionary[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let alpha = (dictionary[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1

            if let selectorPID = input.pid, selectorPID != pid { return nil }
            if let selectorBundle = input.bundle_id?.nilIfBlank,
               bundleID?.caseInsensitiveCompare(selectorBundle) != .orderedSame { return nil }
            if let selectorApp = input.app_name?.nilIfBlank,
               appName?.localizedCaseInsensitiveContains(selectorApp) != true { return nil }
            if let selectorTitle = input.title?.nilIfBlank,
               title?.localizedCaseInsensitiveContains(selectorTitle) != true { return nil }
            if let selectorID = input.window_id, selectorID != number { return nil }

            return DesktopWindowInfo(
                window_id: number,
                pid: pid,
                app_name: appName,
                bundle_id: bundleID,
                title: title,
                bounds: DesktopRect(bounds),
                layer: layer,
                is_on_screen: onScreen,
                alpha: alpha,
                is_focused: nil,
                is_minimized: onScreenOnly ? false : nil,
                is_fullscreen: nil,
                is_frontmost_app: frontmostPID != nil && pid == frontmostPID ? true : nil,
                hosts_zen: pid == hostPID ? true : nil
            )
        }
    }

    // MARK: Accessibility enrichment for list_windows

    struct AXWindowSnapshot {
        let identity: DesktopSafetyPolicy.WindowIdentity
        let attributes: DesktopWindowListing.AXAttributes
        /// The app did not answer within the messaging timeout (`.cannotComplete`).
        var isUnresponsive = false
    }

    /// The attributes read for each window; `axWindowSnapshot(values:)` expects
    /// values in this order.
    static let windowSnapshotAttributes: [String] = [
        kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXSubroleAttribute, kAXMainAttribute, kAXFocusedAttribute, kAXMinimizedAttribute
    ]

    /// Reads a window's identity (title + frame) and descriptive attributes in
    /// one round trip, falling back to single reads when the batch fails. A
    /// window that vanished or an app that does not answer would fail every
    /// single read too (each one waiting for the timeout), so they read as
    /// unknown; an app that does not answer is flagged `isUnresponsive`.
    static func axWindowSnapshot(_ element: AXUIElement) -> AXWindowSnapshot {
        var raw: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element, windowSnapshotAttributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw
        )
        if result == .success, let raw, CFArrayGetCount(raw) == windowSnapshotAttributes.count {
            return axWindowSnapshot(values: (raw as NSArray).map { $0 as AnyObject })
        }
        if result == .cannotComplete {
            var snapshot = axWindowSnapshot(values: [])
            snapshot.isUnresponsive = true
            return snapshot
        }
        if result == .invalidUIElement {
            return axWindowSnapshot(values: [])
        }
        return axWindowSnapshot(values: windowSnapshotAttributes.map { copyAXRaw(element, attribute: $0 as CFString) as AnyObject? })
    }

    /// Decodes raw attribute values (in `windowSnapshotAttributes` order); an
    /// `AXError` placeholder, a missing value, or a wrong type reads as unknown.
    static func axWindowSnapshot(values raw: [AnyObject?]) -> AXWindowSnapshot {
        let values = raw.map { object -> AnyObject? in
            if let object, CFGetTypeID(object) == AXValueGetTypeID(), AXValueGetType(object as! AXValue) == .axError {
                return nil
            }
            return object
        }
        func value(_ index: Int) -> AnyObject? { values.indices.contains(index) ? values[index] : nil }
        func point(_ object: AnyObject?) -> CGPoint? {
            guard let object, CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            return AXValueGetValue(object as! AXValue, .cgPoint, &point) ? point : nil
        }
        func size(_ object: AnyObject?) -> CGSize? {
            guard let object, CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
            var size = CGSize.zero
            return AXValueGetValue(object as! AXValue, .cgSize, &size) ? size : nil
        }
        var frame: CGRect?
        if let origin = point(value(1)), let extent = size(value(2)) {
            frame = CGRect(origin: origin, size: extent)
        }
        return AXWindowSnapshot(
            identity: .init(title: value(0) as? String, frame: frame),
            attributes: .init(
                subrole: value(3) as? String,
                isMain: (value(4) as? NSNumber)?.boolValue,
                isFocused: (value(5) as? NSNumber)?.boolValue,
                isMinimized: (value(6) as? NSNumber)?.boolValue
            )
        )
    }

    /// Adds subrole, is_main, is_focused, and is_minimized from Accessibility to
    /// the windows about to be returned. Skipped without Accessibility trust;
    /// reads `kAXWindowsAttribute` once per owning process; leaves a window
    /// untouched unless it pairs uniquely with an AX window; and stops at an
    /// overall deadline (`DesktopWindowListing.accessibilityBudget`), leaving the
    /// remaining windows without AX fields and reporting `timedOut`.
    ///
    /// - Parameters:
    ///   - returned: the windows that will be reported (after filters and `limit`).
    ///   - candidates: every filtered record, before `limit`, so duplicates that
    ///     the limit cut off still make a pairing ambiguous.
    static func enrichedWithAccessibility(
        _ returned: [DesktopWindowInfo],
        candidates: [DesktopWindowInfo]
    ) -> (windows: [DesktopWindowInfo], timedOut: Bool) {
        guard !returned.isEmpty, AXIsProcessTrusted() else { return (returned, false) }
        prepareAXMessaging()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(DesktopWindowListing.accessibilityBudget))
        var enriched = returned
        var seen = Set<pid_t>()
        for pid in returned.map(\.pid) where seen.insert(pid).inserted {
            guard clock.now < deadline else { return (enriched, true) }
            let application = AXUIElementCreateApplication(pid)
            prepareAXMessaging(application)
            var rawWindows: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
                  let elements = rawWindows as? [AXUIElement], !elements.isEmpty else { continue }

            var snapshots: [AXWindowSnapshot] = []
            var isUnresponsive = false
            for element in elements {
                guard clock.now < deadline else { return (enriched, true) }
                let snapshot = axWindowSnapshot(element)
                if snapshot.isUnresponsive {
                    // The first timeout of an app: skip its remaining windows
                    // (each would wait for the timeout again) and go to the next
                    // app. Pairing needs all of the app's AX windows, so none of
                    // its windows is enriched.
                    isUnresponsive = true
                    break
                }
                snapshots.append(snapshot)
            }
            if isUnresponsive { continue }
            let peers = candidates.filter { $0.pid == pid }
            let pairs = DesktopWindowListing.pairing(
                quartz: peers.map(windowIdentity), ax: snapshots.map(\.identity)
            )
            for index in returned.indices where returned[index].pid == pid {
                guard let peerIndex = peers.firstIndex(where: { $0.window_id == returned[index].window_id }),
                      let axIndex = pairs[peerIndex] else { continue }
                enriched[index] = DesktopWindowListing.applying(snapshots[axIndex].attributes, to: returned[index])
            }
        }
        return (enriched, false)
    }

    static func selectedQuartzWindow(_ input: DesktopRunInput) throws -> DesktopWindowInfo {
        try DesktopSafetyPolicy.validateSelectors(windowID: input.window_id, windowIndex: input.window_index)
        let records: [DesktopWindowInfo]
        if input.window_id != nil
            || input.pid != nil || input.bundle_id?.nilIfBlank != nil || input.app_name?.nilIfBlank != nil || input.title?.nilIfBlank != nil {
            records = windowRecords(onScreenOnly: false, matching: input)
        } else if let frontmost = currentFrontmostApplication() {
            var copy = input
            copy.pid = frontmost.processIdentifier
            records = windowRecords(onScreenOnly: false, matching: copy)
        } else {
            records = []
        }
        let index = try boundedInteger(input.window_index ?? 0, name: "window_index", range: 0...500)
        guard records.indices.contains(index) else { throw DesktopControlError.windowNotFound }
        return records[index]
    }


    struct AXWindowSelection {
        let element: AXUIElement
        let pid: pid_t
        let expected: DesktopWindowInfo?
    }

    struct AXWindowCandidate {
        let element: AXUIElement
        let title: String?
        let frame: CGRect?
        var identity: DesktopSafetyPolicy.WindowIdentity { .init(title: title, frame: frame) }
    }

    static func selectedAXWindow(_ input: DesktopRunInput) throws -> AXWindowSelection {
        try DesktopSafetyPolicy.validateSelectors(windowID: input.window_id, windowIndex: input.window_index)
        try requireAccessibility()

        let expected = input.window_id == nil ? nil : windowRecords(onScreenOnly: false, matching: input).first
        let pid = try DesktopWindowSelectionPolicy.selectedProcessID(
            requestedWindowID: input.window_id,
            matchingWindowPID: expected?.pid,
            fallbackProcessID: {
                matchingRunningApp(input, defaultToFrontmost: true)?.processIdentifier
            }
        )

        let application = AXUIElementCreateApplication(pid)
        var rawWindows: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows)
        guard result == .success else {
            throw DesktopControlError.accessibilityFailed("read application windows", result)
        }
        guard let elements = rawWindows as? [AXUIElement] else {
            throw DesktopControlError.windowNotFound
        }

        var candidates = elements.map { element in
            AXWindowCandidate(element: element, title: copyAXString(element, attribute: kAXTitleAttribute as CFString), frame: axFrame(element))
        }

        if let title = input.title?.nilIfBlank {
            candidates = candidates.filter { $0.title?.localizedCaseInsensitiveContains(title) == true }
        }

        if let expected {
            let identity = windowIdentity(expected)
            let index = try DesktopSafetyPolicy.uniqueMatch(candidates.map(\.identity), expected: identity)
            // Check the reverse association too: one AX element can otherwise
            // appear unique when Quartz exposes two indistinguishable windows.
            let quartz = windowRecords(onScreenOnly: false, matching: DesktopRunInput(action: "list_windows", pid: pid))
            let quartzIndex = try DesktopSafetyPolicy.uniqueMatch(quartz.map(windowIdentity), expected: candidates[index].identity)
            guard quartz[quartzIndex].window_id == expected.window_id else {
                throw DesktopControlError.windowNotFound
            }
            return AXWindowSelection(element: candidates[index].element, pid: pid, expected: expected)
        }

        let index = try boundedInteger(input.window_index ?? 0, name: "window_index", range: 0...500)
        guard candidates.indices.contains(index) else { throw DesktopControlError.windowNotFound }
        return AXWindowSelection(element: candidates[index].element, pid: pid, expected: expected)
    }

    static func windowIdentity(_ window: DesktopWindowInfo) -> DesktopSafetyPolicy.WindowIdentity {
        .init(title: window.title, frame: CGRect(x: window.bounds.x, y: window.bounds.y,
                                               width: window.bounds.width, height: window.bounds.height))
    }

    static func axWindowInfo(_ selection: AXWindowSelection) -> DesktopWindowInfo {
        let frame = axFrame(selection.element) ?? .zero
        let app = NSRunningApplication(processIdentifier: selection.pid)
        let title = copyAXString(selection.element, attribute: kAXTitleAttribute as CFString)
        let records = windowRecords(
            onScreenOnly: false,
            matching: DesktopRunInput(action: "list_windows", pid: selection.pid)
        )
        let index = try? DesktopSafetyPolicy.uniqueMatch(
            records.map(windowIdentity), expected: .init(title: title, frame: axFrame(selection.element))
        )
        let matchedWindow = index.map { records[$0] }
        var verifiedWindowID: UInt32?
        if let matchedWindow {
            let application = AXUIElementCreateApplication(selection.pid)
            var rawWindows: CFTypeRef?
            if AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
               let elements = rawWindows as? [AXUIElement] {
                let identities = elements.map {
                    DesktopSafetyPolicy.WindowIdentity(title: copyAXString($0, attribute: kAXTitleAttribute as CFString), frame: axFrame($0))
                }
                if let axIndex = try? DesktopSafetyPolicy.uniqueMatch(identities, expected: windowIdentity(matchedWindow)),
                   CFEqual(elements[axIndex], selection.element) {
                    verifiedWindowID = matchedWindow.window_id
                }
            }
        }

        return DesktopWindowInfo(
            window_id: verifiedWindowID,
            pid: selection.pid,
            app_name: app?.localizedName ?? matchedWindow?.app_name,
            bundle_id: app?.bundleIdentifier ?? matchedWindow?.bundle_id,
            title: title ?? matchedWindow?.title,
            bounds: DesktopRect(frame),
            layer: matchedWindow?.layer ?? 0,
            is_on_screen: matchedWindow?.is_on_screen ?? !(copyAXBoolean(selection.element, attribute: kAXMinimizedAttribute as CFString) ?? false),
            alpha: matchedWindow?.alpha ?? 1,
            is_focused: copyAXBoolean(selection.element, attribute: kAXFocusedAttribute as CFString),
            is_minimized: copyAXBoolean(selection.element, attribute: kAXMinimizedAttribute as CFString),
            is_fullscreen: copyAXBoolean(selection.element, attribute: axFullScreenAttribute),
            is_frontmost_app: currentFrontmostApplication()?.processIdentifier == selection.pid ? true : nil,
            hosts_zen: DesktopHostApplication.current()?.pid == selection.pid ? true : nil
        )
    }

    static func axFrame(_ element: AXUIElement) -> CGRect? {
        guard let point = copyAXPoint(element, attribute: kAXPositionAttribute as CFString),
              let size = copyAXSize(element, attribute: kAXSizeAttribute as CFString) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    static func copyAXRaw(_ element: AXUIElement, attribute: CFString) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute, &raw) == .success ? raw : nil
    }

    static func copyAXString(_ element: AXUIElement, attribute: CFString) -> String? {
        copyAXRaw(element, attribute: attribute) as? String
    }

    static func copyAXBoolean(_ element: AXUIElement, attribute: CFString) -> Bool? {
        (copyAXRaw(element, attribute: attribute) as? NSNumber)?.boolValue
    }

    static func copyAXValue(_ element: AXUIElement, attribute: CFString, type: AXValueType) -> AXValue? {
        guard let raw = copyAXRaw(element, attribute: attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        return AXValueGetType(value) == type ? value : nil
    }

    static func copyAXPoint(_ element: AXUIElement, attribute: CFString) -> CGPoint? {
        var point = CGPoint.zero
        guard let value = copyAXValue(element, attribute: attribute, type: .cgPoint) else { return nil }
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    static func copyAXSize(_ element: AXUIElement, attribute: CFString) -> CGSize? {
        var size = CGSize.zero
        guard let value = copyAXValue(element, attribute: attribute, type: .cgSize) else { return nil }
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    static func copyAXElement(_ element: AXUIElement, attribute: CFString, operation: String) throws -> AXUIElement {
        var raw: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &raw)
        guard result == .success else {
            throw DesktopControlError.accessibilityFailed(operation, result)
        }
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            throw DesktopControlError.operationFailed("Accessibility did not return a usable element for '\(operation)'.")
        }
        return raw as! AXUIElement
    }

    static func setAXValue(
        _ element: AXUIElement, attribute: CFString, encoded: AXValue?, what: String, operation: String
    ) throws {
        guard let encoded else {
            throw DesktopControlError.operationFailed("Could not encode the requested window \(what).")
        }
        let result = AXUIElementSetAttributeValue(element, attribute, encoded)
        guard result == .success else { throw DesktopControlError.accessibilityFailed(operation, result) }
    }

    static func setAXBoolean(_ element: AXUIElement, attribute: CFString, value: Bool, operation: String) throws {
        let result = AXUIElementSetAttributeValue(element, attribute, value ? kCFBooleanTrue : kCFBooleanFalse)
        guard result == .success else { throw DesktopControlError.accessibilityFailed(operation, result) }
    }

    /// Polls a boolean AX attribute every 100 ms until it reads `expected`, then
    /// best-effort waits (within the remaining budget) for the frame to settle.
    static func waitForAXBoolean(
        _ element: AXUIElement, attribute: CFString, expected: Bool, budget: TimeInterval, failure: String
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(budget))
        while copyAXBoolean(element, attribute: attribute) != expected {
            guard clock.now < deadline else { throw DesktopControlError.operationFailed(failure) }
            try await Task.sleep(for: .milliseconds(100))
        }
        var previous = axFrame(element)
        while clock.now.advanced(by: .milliseconds(100)) < deadline {
            try await Task.sleep(for: .milliseconds(100))
            let current = axFrame(element)
            if current == previous { return }
            previous = current
        }
    }

    static func isWindowGone(_ selection: AXWindowSelection) -> Bool {
        var role: CFTypeRef?
        if AXUIElementCopyAttributeValue(selection.element, kAXRoleAttribute as CFString, &role) == .invalidUIElement {
            return true
        }
        let application = AXUIElementCreateApplication(selection.pid)
        var rawWindows: CFTypeRef?
        if AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
           let elements = rawWindows as? [AXUIElement],
           !elements.contains(where: { CFEqual($0, selection.element) }) {
            return true
        }
        if let windowID = selection.expected?.window_id,
           windowRecords(onScreenOnly: false, matching: DesktopRunInput(action: "list_windows", window_id: windowID)).isEmpty {
            return true
        }
        return false
    }

    /// Waits up to `timeout` seconds (0: one observation) until the window is
    /// gone, and otherwise fails with what stands in the way. `pressConfirmed`
    /// is false when the press on the close button timed out; `windowID` is the
    /// window's Quartz id when it is known.
    static func waitForWindowClosed(
        _ selection: AXWindowSelection, timeout: TimeInterval, pressConfirmed: Bool, windowID: UInt32?
    ) async throws {
        let closed = try await DesktopCloseWindowPolicy.waitUntilClosed(
            timeout: timeout, isClosed: { isWindowGone(selection) }
        )
        guard closed else {
            throw DesktopControlError.operationFailed(
                DesktopCloseWindowPolicy.stillOpenMessage(
                    blocker: closeWindowBlocker(selection), pressConfirmed: pressConfirmed,
                    timeout: timeout, windowID: windowID
                )
            )
        }
    }

    /// Reads what stands in the way of a window that is still open: a sheet
    /// among its children, or else a dialog window (AXDialog, AXSystemDialog)
    /// of the same app other than the window itself. What cannot be read
    /// counts as nothing.
    static func closeWindowBlocker(_ selection: AXWindowSelection) -> DesktopCloseWindowPolicy.Blocker {
        let children = copyAXRaw(selection.element, attribute: kAXChildrenAttribute as CFString) as? [AXUIElement] ?? []
        let hasSheet = children.contains { copyAXString($0, attribute: kAXRoleAttribute as CFString) == kAXSheetRole }
        var others: [DesktopCloseWindowPolicy.AppWindow] = []
        if !hasSheet {
            let application = AXUIElementCreateApplication(selection.pid)
            let windows = copyAXRaw(application, attribute: kAXWindowsAttribute as CFString) as? [AXUIElement] ?? []
            others = windows.filter { !CFEqual($0, selection.element) }.map {
                DesktopCloseWindowPolicy.AppWindow(
                    subrole: copyAXString($0, attribute: kAXSubroleAttribute as CFString),
                    title: copyAXString($0, attribute: kAXTitleAttribute as CFString)
                )
            }
        }
        return DesktopCloseWindowPolicy.blocker(hasSheet: hasSheet, otherWindows: others)
    }
}
