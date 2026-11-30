import AppKit
import Testing

@testable import ZenCODEApp

@Suite(.serialized)
@MainActor
struct ZenTalkKeyMonitorTests {
    private func keyEvent(
        _ type: NSEvent.EventType,
        flags: NSEvent.ModifierFlags = [],
        windowNumber: Int = 0,
        keyCode: UInt16,
        characters: String = "\u{F708}"
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @Test("F5 press and release are taken while enabled")
    func decisionTakesPressAndRelease() throws {
        let down = try keyEvent(.keyDown, flags: [.function], keyCode: ZenTalkKeyMonitor.f5KeyCode)
        #expect(ZenTalkKeyMonitor.decide(down, held: false, isEnabled: true) == .press)
        #expect(ZenTalkKeyMonitor.decide(down, held: true, isEnabled: true) == .repeatConsumed)
        let up = try keyEvent(.keyUp, keyCode: ZenTalkKeyMonitor.f5KeyCode)
        #expect(ZenTalkKeyMonitor.decide(up, held: true, isEnabled: true) == .release)
        #expect(ZenTalkKeyMonitor.decide(up, held: false, isEnabled: true) == .pass)
    }

    @Test("only unmodified F5 is taken")
    func decisionIgnoresOtherKeysAndModifiers() throws {
        let other = try keyEvent(.keyDown, flags: [.function], keyCode: 7, characters: "x")
        #expect(ZenTalkKeyMonitor.decide(other, held: false, isEnabled: true) == .pass)
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            let down = try keyEvent(.keyDown, flags: flags.union(.function), keyCode: ZenTalkKeyMonitor.f5KeyCode)
            #expect(ZenTalkKeyMonitor.decide(down, held: false, isEnabled: true) == .pass)
        }
        let disabled = try keyEvent(.keyDown, flags: [.function], keyCode: ZenTalkKeyMonitor.f5KeyCode)
        #expect(ZenTalkKeyMonitor.decide(disabled, held: false, isEnabled: false) == .pass)
    }

    @Test("the monitor consumes Fn+F5 before the field editor")
    func monitorConsumesFnF5BeforeWordCompletion() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 160),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.orderFront(nil)
        window.makeKey()
        defer {
            window.resignKey()
            window.orderOut(nil)
        }

        let field = NSTextField(frame: NSRect(x: 20, y: 60, width: 440, height: 24))
        window.contentView = field
        field.stringValue = "typed draft"
        field.selectText(nil)
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isEditable)

        var edges: [Bool] = []
        var cancellations = 0
        let monitor = ZenTalkKeyMonitor(
            window: window,
            isEnabled: { true },
            setPressed: { edges.append($0) },
            cancel: { cancellations += 1 }
        )
        defer { monitor.stop() }

        func send(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = [.function]) throws {
            let event = try keyEvent(
                type,
                flags: flags,
                windowNumber: window.windowNumber,
                keyCode: ZenTalkKeyMonitor.f5KeyCode
            )
            NSApplication.shared.sendEvent(event)
        }

        // An ordinary character still reaches the field editor.
        let x = try keyEvent(.keyDown, windowNumber: window.windowNumber, keyCode: 7, characters: "x")
        NSApplication.shared.sendEvent(x)
        try #require(editor.string.contains("x"))
        let before = editor.string

        try send(.keyDown)
        try send(.keyDown) // repeat of the hold
        #expect(edges == [true])
        try send(.keyUp, flags: [])
        #expect(edges == [true, false])
        #expect(cancellations == 0)
        #expect(editor.string == before)
    }
}
