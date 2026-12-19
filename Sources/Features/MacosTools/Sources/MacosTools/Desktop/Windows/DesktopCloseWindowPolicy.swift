import ApplicationServices
import Foundation

/// Pure rules of `close_window`: the timeout of the verification, what stands
/// in the way of a window that stays open, and the texts of the note and of the
/// error. A window counts as closed only when it is gone, never because the
/// press on its close button was accepted: the press can time out on a slow
/// app (`.cannotComplete`) although the window closes. The live reads and the
/// press are in `DesktopController`.
enum DesktopCloseWindowPolicy {
    /// Seconds close_window waits for the window to disappear when `timeout`
    /// is omitted.
    static let defaultTimeout: Double = 5
    static let timeoutRange: ClosedRange<Double> = 0...30
    /// Time between two observations.
    static let pollInterval: Duration = .milliseconds(100)
    /// A dialog title is quoted in the error up to this many characters.
    static let maximumTitleCharacters = 60
    /// Subroles of the windows that an app opens to ask something (for example
    /// whether to save changes).
    static let dialogSubroles: Set<String> = [kAXDialogSubrole, kAXSystemDialogSubrole]

    // MARK: Observation

    /// A window of the app other than the one being closed, as Accessibility
    /// reports it.
    struct AppWindow: Equatable, Sendable {
        let subrole: String?
        let title: String?
    }

    /// What stands in the way of a window that is still open.
    enum Blocker: Equatable, Sendable {
        /// A sheet is attached to the window.
        case sheet
        /// The app has a dialog window of its own, with its bounded title.
        case dialog(title: String?)
        /// Nothing that explains why the window is still open.
        case none
    }

    /// A sheet on the window comes first; then a dialog among the other windows
    /// of the app (one with a title is preferred to one without).
    static func blocker(hasSheet: Bool, otherWindows: [AppWindow]) -> Blocker {
        if hasSheet { return .sheet }
        let dialogs = otherWindows.filter { $0.subrole.map(dialogSubroles.contains) == true }
        guard let first = dialogs.first else { return .none }
        let titled = dialogs.first { boundedTitle($0.title) != nil } ?? first
        return .dialog(title: boundedTitle(titled.title))
    }

    /// The title on one line, trimmed, and cut to `maximumTitleCharacters`;
    /// nil when it is missing or blank.
    static func boundedTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let oneLine = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !oneLine.isEmpty else { return nil }
        return DesktopBatchPolicy.shortened(oneLine, to: maximumTitleCharacters)
    }

    // MARK: Waiting

    /// Observes with `isClosed` until it holds or `timeout` seconds have passed,
    /// and says whether the window was closed. A zero timeout is exactly one
    /// observation, without waiting (`DesktopProbePolicy.isSingleObservation`);
    /// otherwise the last observation is made at or after the deadline.
    nonisolated(nonsending) static func waitUntilClosed(
        timeout: TimeInterval,
        isClosed: () -> Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !isClosed() {
            guard !DesktopProbePolicy.isSingleObservation(timeout: timeout), clock.now < deadline else {
                return false
            }
            try await sleep(pollInterval)
        }
        return true
    }

    // MARK: Texts

    /// The note of a close that succeeded although the press was not confirmed.
    static let unconfirmedPressNote = "The app did not confirm the close press before the Accessibility timeout, but the window is closed."

    /// The error of a window that is still open at the end of the wait.
    /// `pressConfirmed` is false when the press timed out (`.cannotComplete`):
    /// the close request may then still be in progress. `windowID` is the
    /// Quartz id of the window when it is known, for the `wait_for` that checks
    /// the real state.
    static func stillOpenMessage(
        blocker: Blocker, pressConfirmed: Bool, timeout: Double, windowID: UInt32?
    ) -> String {
        var parts: [String] = []
        switch blocker {
        case .sheet:
            parts.append("The close request opened a sheet on the window (for example to save changes); the window is still open. Inspect it with a screenshot and resolve the sheet.")
        case let .dialog(title):
            let named = boundedTitle(title).map { " titled '\($0)'" } ?? ""
            parts.append("The window is still open and the app shows a dialog\(named), probably opened by the close request (for example to save changes). Inspect it with a screenshot and resolve the dialog.")
        case .none:
            parts.append(
                DesktopProbePolicy.isSingleObservation(timeout: timeout)
                    ? "The window was still open when checked right after the close request."
                    : "The window is still open \(DesktopBatchPolicy.seconds(timeout)) s after the close request."
            )
        }
        if !pressConfirmed {
            parts.append("The app did not confirm the close press before the Accessibility timeout, so the request may still be in progress.")
        }
        let selector = windowID.map { "window_id=\($0)" } ?? "the window's title"
        let check = "wait_for with condition=window_absent and \(selector), or list_windows"
        parts.append(blocker == .none
            ? "Check with \(check), before repeating close_window."
            : "Then check with \(check), before repeating close_window.")
        return parts.joined(separator: " ")
    }
}
