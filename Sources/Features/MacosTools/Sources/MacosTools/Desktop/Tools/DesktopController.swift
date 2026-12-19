//  Created by Gerardo Grisolini on 30/05/26.
//
import AppKit
import ApplicationServices
import CoreGraphics
import FeatureKit
import Foundation

@MainActor
enum DesktopController {
    static let maximumTextLength = 10_000
    static let maximumArtifacts = 50
    static let maximumZoomLongEdge = 2000
    static let axFullScreenAttribute = "AXFullScreen" as CFString

    static func execute(_ input: DesktopRunInput, context: FeatureContext) async throws -> DesktopRunOutput {
        let normalized = DesktopAction.normalizedName(input.action)
        guard !normalized.isEmpty else {
            throw DesktopControlError.invalidArgument("action", "must not be empty.")
        }
        guard let parsedAction = DesktopAction(rawValue: normalized) else {
            throw DesktopControlError.invalidAction(normalized)
        }
        let action = parsedAction.rawValue
        if parsedAction != .batch, input.steps != nil {
            throw DesktopControlError.invalidArgument("steps", "is used only by action batch.")
        }

        let input = try resolvingPointerCoordinates(input, action: parsedAction) {
            try ScreenController.shared.pointerBounds(captureID: context.eventStreamID)
        }
        switch parsedAction {
        case .permissions:
            return DesktopRunOutput(action: action, summary: "Read macOS automation permissions.", permissions: permissions())

        case .requestPermissions:
            requestPermissions()
            return DesktopRunOutput(
                action: action,
                summary: "Requested macOS automation permissions.",
                permissions: permissions(),
                note: "Approve any macOS prompts for \(DesktopHostApplication.subject()). macOS may require quitting and reopening \(DesktopHostApplication.currentName() ?? "that app") before a permission change takes effect."
            )

        case .systemInfo:
            let info = DesktopSystemInfo(
                os_version: ProcessInfo.processInfo.operatingSystemVersionString,
                architecture: architectureName,
                process_id: ProcessInfo.processInfo.processIdentifier,
                displays: displays(),
                pointer: pointer(),
                frontmost_app: currentFrontmost().map { appInfo($0) }
            )
            return DesktopRunOutput(action: action, summary: "Read macOS system, display, pointer, and frontmost-app state.", permissions: permissions(), system: info)

        case .listApps:
            return try listApps(input, action: action)

        case .listWindows:
            let (limit, offset) = try DesktopListPaging.validated(limit: input.limit, offset: input.offset)
            // Read once, so that is_frontmost_app and the summary name the same app.
            let frontmost = currentFrontmostApplication()
            let windows = windowRecords(
                onScreenOnly: input.on_screen_only ?? false, matching: input, frontmostPID: frontmost?.processIdentifier
            )
            let slice = Array(windows.dropFirst(offset).prefix(limit))
            let enrichment = enrichedWithAccessibility(slice, candidates: windows)
            // Accessibility fields make windows longer, so the size budget cuts the enriched page.
            let page = DesktopListPaging.page(
                enrichment.windows, offset: offset, limit: limit, moreAvailable: windows.count > offset + slice.count
            )
            let result = page.entries.map(DesktopWindowListing.projected)
            let text = DesktopWindowListing.text(
                windows: result,
                frontmostAppName: DesktopWindowListing.outputText(
                    frontmost?.localizedName ?? frontmost?.bundleIdentifier,
                    cap: DesktopWindowListing.maximumOutputAppNameCharacters
                ),
                hostAppName: DesktopWindowListing.outputText(
                    DesktopHostApplication.currentName(),
                    cap: DesktopWindowListing.maximumOutputAppNameCharacters
                ),
                screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                accessibilityTimedOut: enrichment.timedOut,
                offset: offset,
                nextOffset: page.nextOffset
            )
            return DesktopRunOutput(
                action: action,
                summary: text.summary,
                windows: result,
                count: result.count,
                next_offset: page.nextOffset,
                note: DesktopListPaging.joined([
                    DesktopListPaging.note(page, limit: limit, noun: "windows", narrowedBy: "app_name, title, or on_screen_only"),
                    text.note
                ])
            )

        case .screenshot:
            return try await screenshot(input, context: context, action: action)

        case .listElements:
            return try listElements(input, action: action)

        case .readText:
            return try readText(input, action: action)

        case .pressElement:
            return try await pressElement(input, action: action)

        case .focusElement:
            return try await focusElementAction(input, action: action)

        case .setValue:
            return try await setElementValue(input, action: action)

        case .zoom:
            return try await zoom(input, context: context, action: action)

        case .moveMouse:
            try DesktopElementPolicy.validatePointerAction(
                action, elementRef: input.element_ref, query: input.query, identifier: input.identifier
            )
            try requireEventPosting()
            let destination = try moveToRequestedPoint(input, action: action)
            return DesktopRunOutput(action: action, summary: "Moved the pointer to (\(format(destination.x)), \(format(destination.y))).", pointer: pointer())

        case .click:
            return try await clickAction(input, action: action)

        case .drag:
            return try dragAction(input, action: action)

        case .scroll:
            return try scrollAction(input, action: action)

        case .typeText:
            return try await typeTextAction(input, action: action)

        case .pressKey:
            return try await pressKeyAction(input, action: action)

        case .launchApp:
            let app = try await launchApp(input, context: context)
            return DesktopRunOutput(action: action, summary: "Launched \(app.localizedName ?? app.bundleIdentifier ?? "application").", app: appInfo(app))

        case .activateApp:
            let timeout = try boundedDouble(
                input.timeout ?? DesktopActivationPolicy.defaultTimeout, name: "timeout", range: DesktopActivationPolicy.timeoutRange
            )
            var app = matchingRunningApp(input, defaultToFrontmost: false)
            if app == nil, input.launch_if_needed ?? false {
                app = try await launchApp(input, context: context)
            }
            guard let app else { throw DesktopControlError.appNotFound }
            return try await activateAppAndConfirm(app, timeout: timeout, action: action)

        case .hideApp, .unhideApp:
            let hide = parsedAction == .hideApp
            let app = try selectedRunningApp(input)
            let initialProbe = try await applicationProbe(pid: app.processIdentifier)
            if initialProbe.is_hidden != hide {
                _ = hide ? app.hide() : app.unhide()
            }
            guard let probe = try await waitForApplicationProbe(
                pid: app.processIdentifier,
                timeout: 2,
                where: { $0.exists && $0.is_hidden == hide }
            ) else {
                throw DesktopControlError.operationFailed("The selected application did not become \(hide ? "hidden" : "visible") before timeout.")
            }
            return DesktopRunOutput(action: action, summary: "\(hide ? "Hid" : "Unhid") \(app.localizedName ?? "application").", app: appInfo(app, probe: probe))

        case .terminateApp:
            let app = try selectedRunningApp(input, allowPartialName: false)
            let name = app.localizedName ?? app.bundleIdentifier ?? "application"
            let timeout = try boundedDouble(input.timeout ?? 5, name: "timeout", range: 0...30)
            let forced = input.force ?? false
            let accepted = forced ? app.forceTerminate() : app.terminate()
            guard accepted else {
                throw DesktopControlError.operationFailed("macOS refused to terminate the selected application.")
            }
            guard let finalProbe = try await waitForApplicationExit(pid: app.processIdentifier, timeout: timeout) else {
                throw DesktopControlError.operationFailed(
                    "Requested termination of \(name), but it is still running after \(format(timeout)) s; it may be asking to save changes or to confirm quitting. Take a screenshot to inspect it."
                )
            }
            return DesktopRunOutput(
                action: action,
                summary: forced ? "Force-terminated \(name)." : "Terminated \(name).",
                app: appInfo(app, probe: finalProbe)
            )

        case .focusWindow:
            let selection = try selectedAXWindow(input)
            if let app = NSRunningApplication(processIdentifier: selection.pid) {
                do { _ = try await activateApplication(app) } catch is CancellationError { throw CancellationError() } catch {}
            }
            let raiseResult = AXUIElementPerformAction(selection.element, kAXRaiseAction as CFString)
            guard raiseResult == .success else {
                throw DesktopControlError.accessibilityFailed("raise window", raiseResult)
            }
            _ = AXUIElementSetAttributeValue(selection.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(selection.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let window = axWindowInfo(selection)
            return DesktopRunOutput(action: action, summary: "Focused the selected window.", window: window)

        case .moveWindow:
            let selection = try selectedAXWindow(input)
            var point = try requiredPoint(x: input.x, y: input.y, action: action)
            try setAXValue(selection.element, attribute: kAXPositionAttribute as CFString, encoded: AXValueCreate(.cgPoint, &point), what: "position", operation: "move window")
            let window = axWindowInfo(selection)
            return DesktopRunOutput(action: action, summary: "Moved the selected window.", window: window)

        case .resizeWindow:
            let selection = try selectedAXWindow(input)
            let width = try positiveFinite(input.width, name: "width", action: action)
            let height = try positiveFinite(input.height, name: "height", action: action)
            var size = CGSize(width: width, height: height)
            try setAXValue(selection.element, attribute: kAXSizeAttribute as CFString, encoded: AXValueCreate(.cgSize, &size), what: "size", operation: "resize window")
            let window = axWindowInfo(selection)
            return DesktopRunOutput(action: action, summary: "Resized the selected window.", window: window)

        case .minimizeWindow, .setFullscreen:
            let selection = try selectedAXWindow(input)
            guard let state = input.state else {
                throw DesktopControlError.missingArgument("state", action)
            }
            let minimize = parsedAction == .minimizeWindow
            try setAXBoolean(
                selection.element,
                attribute: minimize ? kAXMinimizedAttribute as CFString : axFullScreenAttribute,
                value: state,
                operation: minimize ? "set minimized state" : "set fullscreen state"
            )
            try await waitForAXBoolean(
                selection.element,
                attribute: minimize ? kAXMinimizedAttribute as CFString : axFullScreenAttribute,
                expected: state,
                budget: minimize ? 2 : 3,
                failure: "The window did not reach the requested \(minimize ? (state ? "minimized" : "restored") : (state ? "fullscreen" : "windowed")) state before timeout."
            )
            let summary = minimize
                ? (state ? "Minimized the selected window." : "Restored the selected window.")
                : (state ? "Entered fullscreen for the selected window." : "Exited fullscreen for the selected window.")
            return DesktopRunOutput(action: action, summary: summary, window: axWindowInfo(selection))

        case .closeWindow:
            let timeout = try boundedDouble(
                input.timeout ?? DesktopCloseWindowPolicy.defaultTimeout, name: "timeout", range: DesktopCloseWindowPolicy.timeoutRange
            )
            let selection = try selectedAXWindow(input)
            // Closing a window of the host could end this zen session.
            try enforceHostPolicy(targetPID: selection.pid, input: input, kind: .closeWindow)
            let before = axWindowInfo(selection)
            let closeButton = try copyAXElement(selection.element, attribute: kAXCloseButtonAttribute as CFString, operation: "read close button")
            let result = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
            // A slow app, or one that opens a dialog, answers the press after the
            // Accessibility timeout (.cannotComplete) although it is closing the
            // window: not an error, the window itself says whether it closed.
            switch result {
            case .success, .cannotComplete:
                break
            default:
                throw DesktopControlError.accessibilityFailed("close window", result)
            }
            let pressConfirmed = result == .success
            try await waitForWindowClosed(selection, timeout: timeout, pressConfirmed: pressConfirmed, windowID: before.window_id)
            return DesktopRunOutput(
                action: action,
                summary: "Closed the selected window.",
                window: before,
                note: pressConfirmed ? nil : DesktopCloseWindowPolicy.unconfirmedPressNote
            )

        case .readClipboard:
            let value = NSPasteboard.general.string(forType: .string)
            let bounded = value.map { DesktopSafetyPolicy.boundedClipboardText($0) }
            return DesktopRunOutput(
                action: action,
                summary: value == nil ? "The clipboard does not contain plain text." : "Read \(value?.count ?? 0) character(s) from the clipboard.",
                clipboard_text: bounded?.text,
                count: value?.count ?? 0,
                note: (bounded?.omittedCharacters ?? 0) > 0
                    ? "clipboard_text was truncated to \(DesktopSafetyPolicy.maximumClipboardTextCharacters) characters; \(bounded?.omittedCharacters ?? 0) character(s) were omitted."
                    : nil
            )

        case .writeClipboard:
            let text = try boundedText(input.text, action: action)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                throw DesktopControlError.operationFailed("macOS refused to write plain text to the clipboard.")
            }
            return DesktopRunOutput(action: action, summary: "Wrote \(text.count) character(s) to the clipboard.", count: text.count)

        case .open:
            try await openTarget(input, context: context)
            return DesktopRunOutput(action: action, summary: "Opened the requested URL or file.")

        case .wait:
            let duration = try boundedDouble(
                input.duration ?? { throw DesktopControlError.missingArgument("duration", action) }(),
                name: "duration",
                range: 0...30
            )
            let started = Date()
            try await Task.sleep(for: .seconds(duration))
            let elapsed = Int(Date().timeIntervalSince(started) * 1_000)
            return DesktopRunOutput(action: action, summary: "Waited \(format(duration)) second(s).", elapsed_ms: elapsed)

        case .waitFor:
            return try await waitFor(input, action: action)

        case .batch:
            return try await runBatch(input, context: context, action: action)
        }
    }
}
