//
//  TerminalInputLifecycleTests.swift
//  ZenCODE
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore

/// Covers the lifecycle of the blocking terminal readers: panel ownership
/// hand-over, cancellation-aware line/menu reads, and the ESC stop monitor.
///
/// Ordering is expressed with signals and state predicates rather than sleeps:
/// these tests are about interleavings, and a sleep-based test silently stops
/// covering its interleaving when the machine is loaded.
@Suite(.timeLimit(.minutes(1)))
struct TerminalInputLifecycleTests {
    /// A pipe whose write end stays open, so reads block exactly like an idle
    /// terminal instead of reporting end-of-input.
    private func makeIdleInput() -> (pipe: Pipe, rawInput: TerminalRawInput) {
        let pipe = Pipe()
        let rawInput = TerminalRawInput(
            fileDescriptor: pipe.fileHandleForReading.fileDescriptor
        )
        return (pipe, rawInput)
    }

    @Test
    func cancellingALineReadUnblocksItOnAnIdleTerminal() async {
        let input = makeIdleInput()
        defer {
            input.pipe.fileHandleForWriting.closeFile()
            input.pipe.fileHandleForReading.closeFile()
        }
        let reader = TerminalInteractiveLineReader(rawInput: input.rawInput)
        let didStartReading = TerminalTestSignal()

        let task = Task {
            didStartReading.signal()
            return await TerminalChat.readLineOffActor(reader: reader, prompt: "")
        }
        // Cancel only once the read has been entered, so the test covers an
        // in-flight read rather than the bridge's entry guard.
        await didStartReading.wait()
        task.cancel()

        // Without cancellation support this would hang until a key arrives.
        #expect(await task.value == nil)
    }

    @Test
    func aStartIsNotAdmittedWhileAStopIsStillUnwinding() async {
        // The ownership invariant: a stop is finished when it has awaited the
        // loop task *and* restored raw mode, not when it clears `panelTask`. A
        // start admitted in between would acquire a terminal that the
        // predecessor's `restoreRawMode()` is about to reset under it.
        let reader = TerminalInteractiveLineReader()
        let statusBar = TerminalStatusBar(isEnabled: false)

        // Simulate a teardown in flight: the stop has claimed the panel and is
        // suspended before `finishPanelStop`.
        let claim = await reader.claimPanelForStop()
        #expect(claim.task == nil)

        let admission = Mutex<TerminalInteractiveLineReader.PanelStartAdmission?>(nil)
        let start = Task {
            let result = await reader.admitPanelStart(
                statusBar: statusBar,
                commandSuggestions: [],
                preservingState: false
            )
            admission.withLock { $0 = result }
        }

        // The panel is `stopping`, so the start must park instead of claiming
        // the terminal. Its synchronous probe reports exactly that.
        await terminalWaitUntil {
            reader.withPanelLock { !$0.panelLifecycle.transitionWaiters.isEmpty }
        }
        #expect(admission.withLock { $0 } == nil)

        // Completing the stop is what releases the start.
        reader.finishPanelStop(clearPanel: true)
        await start.value
        #expect(admission.withLock { $0 } == .admitted)

        reader.abandonPanelStart()
    }

    @Test
    func panelReadStandsDownWhileConsentOwnsTheTerminal() async {
        let input = makeIdleInput()
        defer {
            input.pipe.fileHandleForWriting.closeFile()
            input.pipe.fileHandleForReading.closeFile()
        }
        let ownership = TerminalConsentInputOwnership()
        let reader = TerminalInteractiveLineReader(
            rawInput: input.rawInput,
            consentInputOwnership: ownership
        )

        await ownership.beginConsent()
        defer { ownership.endConsent() }

        let token = TerminalBlockingReadToken()
        // A byte is available, but the panel must not consume it: it belongs to
        // the consent prompt that currently owns the terminal.
        input.pipe.fileHandleForWriting.write(Data([0x72]))
        let result = TerminalInteractiveLineReader.readPanelKeyResult(
            reader: reader,
            token: token
        )
        #expect(result == .timedOut)
    }
}
