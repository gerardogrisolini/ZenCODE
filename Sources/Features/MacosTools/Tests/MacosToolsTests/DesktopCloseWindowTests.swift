import Foundation
import Testing
@testable import MacosTools

struct DesktopCloseWindowTests {
    // MARK: Batch estimate

    @Test
    func batchEstimatesCloseWindowAtItsDefaultTimeout() {
        let step = DesktopRunInput(action: "close_window")
        #expect(DesktopBatchPolicy.estimatedDuration(step) == 5)
        #expect(DesktopCloseWindowPolicy.defaultTimeout == 5)
    }

    @Test
    func batchEstimatesCloseWindowAtItsExplicitTimeout() {
        #expect(DesktopBatchPolicy.estimatedDuration(DesktopRunInput(action: "close_window", timeout: 12)) == 12)
        #expect(DesktopBatchPolicy.estimatedDuration(DesktopRunInput(action: "Close_Window", timeout: 0.5)) == 0.5)
        // A single observation does not wait.
        #expect(DesktopBatchPolicy.estimatedDuration(DesktopRunInput(action: "close_window", timeout: 0)) == 0)
    }

    @Test(arguments: [-1.0, Double.nan, Double.infinity])
    func batchCountsAnInvalidCloseWindowTimeoutAsZero(_ timeout: Double) {
        #expect(DesktopBatchPolicy.estimatedDuration(DesktopRunInput(action: "close_window", timeout: timeout)) == 0)
    }

    @Test
    func batchRefusesACloseWindowStepThatDoesNotFitItsBudget() {
        let refusal = DesktopBatchPolicy.refusal(of: DesktopRunInput(action: "close_window", timeout: 90))
        #expect(refusal?.contains("close_window") == true)
        #expect(DesktopBatchPolicy.refusal(of: DesktopRunInput(action: "close_window")) == nil)
    }

    @Test
    func closeWindowTimeoutRangeMatchesTerminateApp() {
        #expect(DesktopCloseWindowPolicy.timeoutRange == 0...30)
    }

    // MARK: What stands in the way

    @Test
    func aSheetOnTheWindowComesBeforeAnyDialog() {
        let windows = [DesktopCloseWindowPolicy.AppWindow(subrole: "AXDialog", title: "Save?")]
        #expect(DesktopCloseWindowPolicy.blocker(hasSheet: true, otherWindows: windows) == .sheet)
    }

    @Test(arguments: ["AXDialog", "AXSystemDialog"])
    func aDialogWindowOfTheAppIsReportedWithItsTitle(_ subrole: String) {
        let windows = [
            DesktopCloseWindowPolicy.AppWindow(subrole: "AXStandardWindow", title: "Untitled"),
            DesktopCloseWindowPolicy.AppWindow(subrole: subrole, title: "Do you want to save?")
        ]
        #expect(
            DesktopCloseWindowPolicy.blocker(hasSheet: false, otherWindows: windows)
                == .dialog(title: "Do you want to save?")
        )
    }

    @Test
    func otherWindowsAreNotDialogs() {
        let windows = [
            DesktopCloseWindowPolicy.AppWindow(subrole: "AXStandardWindow", title: "Notes"),
            DesktopCloseWindowPolicy.AppWindow(subrole: "AXFloatingWindow", title: "Palette"),
            DesktopCloseWindowPolicy.AppWindow(subrole: nil, title: nil)
        ]
        #expect(DesktopCloseWindowPolicy.blocker(hasSheet: false, otherWindows: windows) == .none)
        #expect(DesktopCloseWindowPolicy.blocker(hasSheet: false, otherWindows: []) == .none)
    }

    @Test
    func aTitledDialogIsPreferredToAnUntitledOne() {
        let windows = [
            DesktopCloseWindowPolicy.AppWindow(subrole: "AXDialog", title: "  "),
            DesktopCloseWindowPolicy.AppWindow(subrole: "AXSystemDialog", title: "Quit?")
        ]
        #expect(DesktopCloseWindowPolicy.blocker(hasSheet: false, otherWindows: windows) == .dialog(title: "Quit?"))
    }

    @Test
    func anUntitledDialogHasNoTitle() {
        let windows = [DesktopCloseWindowPolicy.AppWindow(subrole: "AXDialog", title: nil)]
        #expect(DesktopCloseWindowPolicy.blocker(hasSheet: false, otherWindows: windows) == .dialog(title: nil))
    }

    @Test
    func aDialogTitleIsOnOneLineAndBounded() {
        #expect(DesktopCloseWindowPolicy.boundedTitle("  Save\n changes?\t ") == "Save changes?")
        #expect(DesktopCloseWindowPolicy.boundedTitle(" \n ") == nil)
        #expect(DesktopCloseWindowPolicy.boundedTitle(nil) == nil)

        let long = String(repeating: "a", count: 200)
        let bounded = DesktopCloseWindowPolicy.boundedTitle(long)
        #expect(bounded?.count == DesktopCloseWindowPolicy.maximumTitleCharacters)
        #expect(bounded?.hasSuffix("...") == true)
    }

    // MARK: Error texts

    @Test
    func theSheetErrorSaysTheWindowIsStillOpen() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .sheet, pressConfirmed: true, timeout: 5, windowID: 42
        )
        #expect(message.contains("opened a sheet on the window"))
        #expect(message.contains("still open"))
        #expect(!message.contains("may still be in progress"))
    }

    @Test
    func theDialogErrorQuotesTheTitle() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .dialog(title: "Do you want to save?"), pressConfirmed: true, timeout: 5, windowID: 42
        )
        #expect(message.contains("shows a dialog titled 'Do you want to save?'"))
        #expect(message.contains("still open"))
        #expect(!message.contains("opened a sheet"))
    }

    @Test
    func theDialogErrorBoundsALongTitle() {
        let long = String(repeating: "x", count: 500)
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .dialog(title: long), pressConfirmed: true, timeout: 5, windowID: nil
        )
        #expect(message.count < 600)
        #expect(message.contains("..."))
    }

    @Test
    func theDialogErrorWithoutTitleOmitsIt() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .dialog(title: nil), pressConfirmed: true, timeout: 5, windowID: 42
        )
        #expect(message.contains("shows a dialog, probably"))
        #expect(!message.contains("titled"))
    }

    @Test
    func theGenericErrorSaysHowLongItWaited() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .none, pressConfirmed: true, timeout: 5, windowID: 42
        )
        #expect(message.contains("still open 5 s after the close request"))
        let short = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .none, pressConfirmed: true, timeout: 2.5, windowID: 42
        )
        #expect(short.contains("still open 2.5 s after"))
    }

    @Test
    func aZeroTimeoutErrorSaysItObservedOnce() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .none, pressConfirmed: true, timeout: 0, windowID: 42
        )
        #expect(message.contains("still open when checked right after the close request"))
        #expect(!message.contains(" 0 s"))
    }

    @Test(arguments: [
        DesktopCloseWindowPolicy.Blocker.sheet, .dialog(title: "Save?"), .dialog(title: nil), .none
    ])
    func anUnconfirmedPressSaysTheRequestMayStillBeInProgress(_ blocker: DesktopCloseWindowPolicy.Blocker) {
        let unconfirmed = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: blocker, pressConfirmed: false, timeout: 5, windowID: 42
        )
        #expect(unconfirmed.contains("did not confirm the close press"))
        #expect(unconfirmed.contains("may still be in progress"))

        let confirmed = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: blocker, pressConfirmed: true, timeout: 5, windowID: 42
        )
        #expect(!confirmed.contains("did not confirm"))
        #expect(!confirmed.contains("in progress"))
    }

    @Test(arguments: [
        DesktopCloseWindowPolicy.Blocker.sheet, .dialog(title: "Save?"), .none
    ])
    func everyErrorPointsToWaitForBeforeRepeatingAndNeverToTerminate(_ blocker: DesktopCloseWindowPolicy.Blocker) {
        for confirmed in [true, false] {
            let message = DesktopCloseWindowPolicy.stillOpenMessage(
                blocker: blocker, pressConfirmed: confirmed, timeout: 5, windowID: 42
            )
            #expect(message.contains("wait_for with condition=window_absent and window_id=42"))
            #expect(message.contains("list_windows"))
            #expect(message.contains("before repeating close_window"))
            #expect(!message.contains("terminate_app"))
            #expect(!message.contains("force"))
        }
    }

    @Test
    func withoutAWindowIDTheErrorPointsToTheTitle() {
        let message = DesktopCloseWindowPolicy.stillOpenMessage(
            blocker: .none, pressConfirmed: true, timeout: 5, windowID: nil
        )
        #expect(message.contains("condition=window_absent and the window's title"))
        #expect(!message.contains("window_id="))
    }

    @Test
    func theUnconfirmedPressNoteSaysTheWindowIsClosed() {
        let note = DesktopCloseWindowPolicy.unconfirmedPressNote
        #expect(note.contains("did not confirm the close press"))
        #expect(note.contains("Accessibility timeout"))
        #expect(note.contains("the window is closed"))
    }

    // MARK: Waiting

    @Test
    func waitingStopsAsSoonAsTheWindowIsClosed() async throws {
        var observations = 0
        var sleeps = 0
        let closed = try await DesktopCloseWindowPolicy.waitUntilClosed(
            timeout: 5,
            isClosed: { observations += 1; return observations == 3 },
            sleep: { _ in sleeps += 1 }
        )
        #expect(closed)
        #expect(observations == 3)
        #expect(sleeps == 2)
    }

    @Test
    func aZeroTimeoutObservesExactlyOnceWithoutWaiting() async throws {
        var observations = 0
        var sleeps = 0
        let closed = try await DesktopCloseWindowPolicy.waitUntilClosed(
            timeout: 0,
            isClosed: { observations += 1; return false },
            sleep: { _ in sleeps += 1 }
        )
        #expect(!closed)
        #expect(observations == 1)
        #expect(sleeps == 0)

        let alreadyClosed = try await DesktopCloseWindowPolicy.waitUntilClosed(
            timeout: 0, isClosed: { true }, sleep: { _ in sleeps += 1 }
        )
        #expect(alreadyClosed)
        #expect(sleeps == 0)
    }

    @Test
    func aWindowThatStaysOpenIsObservedAgainUntilTheDeadline() async throws {
        var observations = 0
        let closed = try await DesktopCloseWindowPolicy.waitUntilClosed(
            timeout: 0.05,
            isClosed: { observations += 1; return false },
            sleep: { _ in try await Task.sleep(for: .milliseconds(20)) }
        )
        #expect(!closed)
        #expect(observations >= 2)
    }
}
