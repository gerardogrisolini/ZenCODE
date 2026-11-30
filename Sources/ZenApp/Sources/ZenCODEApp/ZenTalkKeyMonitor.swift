//
//  ZenTalkKeyMonitor.swift
//  ZenApp
//
//  Takes the walkie-talkie key (F5, or Fn+F5 on Apple keyboards) of one
//  conversation window at the AppKit event-dispatch level, before the focused
//  field editor binds it to word completion. SwiftUI's `onKeyPress` does not
//  reliably see hardware function-key events, so the key is taken here: a
//  press drops the event and opens the microphone, the release drops it and
//  sends, repeats stay with the hold, and losing the key window cancels it.
//

import AppKit

/// One hold per conversation window, installed and removed by
/// `ZenTalkKeyShortcut`. `NSEvent` local monitors see every key event before
/// the window dispatches it, so this runs ahead of the field editor's word
/// completion, whatever view has focus.
@MainActor
final class ZenTalkKeyMonitor {
    /// The virtual key of F5, the same on every Apple keyboard layout.
    nonisolated static let f5KeyCode: UInt16 = 96
    /// Modifiers that never belong to the walkie-talkie key: `F5` with any of
    /// them keeps its ordinary meaning.
    nonisolated static let excludedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    /// What the monitor does with an F5 event, once the key, the modifiers,
    /// the phase and the current hold are known.
    enum Decision: Equatable {
        case pass
        case press
        case release
        case repeatConsumed
    }

    private weak var window: NSWindow?
    private var monitor: Any?
    private var resignObserver: (any NSObjectProtocol)?
    private var closeObserver: (any NSObjectProtocol)?
    private var held = false
    private var isEnabled: () -> Bool
    private let setPressed: (Bool) -> Void
    private let cancel: () -> Void

    init(
        window: NSWindow,
        isEnabled: @escaping () -> Bool,
        setPressed: @escaping (Bool) -> Void,
        cancel: @escaping () -> Void
    ) {
        self.window = window
        self.isEnabled = isEnabled
        self.setPressed = setPressed
        self.cancel = cancel
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            // AppKit hands over an unannotated handler, though monitors run on
            // the main thread. Only the `Sendable` outcome crosses back out;
            // the event itself stays in this closure.
            let consumed = MainActor.assumeIsolated {
                self.handle(event) == nil
            }
            return consumed ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.cancelHold()
            }
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.stop()
            }
        }
    }

    /// Whether `window` is the window this monitor serves.
    func isAttached(to window: NSWindow) -> Bool {
        self.window === window
    }

    /// Replaces what enables the key, read on every press.
    func setEnabled(_ isEnabled: @escaping () -> Bool) {
        self.isEnabled = isEnabled
    }

    /// Removes the monitor and its observers; safe to call more than once.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        resignObserver = nil
        closeObserver = nil
    }

    /// Ends a hold in progress without sending, e.g. when voice mode pauses
    /// or the key stops being usable.
    func cancelHold() {
        guard held else { return }
        held = false
        cancel()
    }

    /// Consumes the event when it is this window's walkie-talkie key,
    /// otherwise returns it unchanged. Press and release are dropped so the
    /// field editor never sees them.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let window, event.windowNumber == window.windowNumber else {
            return event
        }
        switch Self.decide(event, held: held, isEnabled: isEnabled()) {
        case .pass:
            return event
        case .press:
            held = true
            setPressed(true)
            return nil
        case .release:
            held = false
            setPressed(false)
            return nil
        case .repeatConsumed:
            return nil
        }
    }

    /// The decision for one event, without the window check: the key, the
    /// modifiers, the phase and the current hold decide alone. Kept pure so
    /// the tests exercise it without installing a process-wide monitor.
    nonisolated static func decide(_ event: NSEvent, held: Bool, isEnabled: Bool) -> Decision {
        guard event.keyCode == f5KeyCode,
              event.modifierFlags.intersection(excludedModifiers).isEmpty else {
            return .pass
        }
        if event.type == .keyUp {
            return held ? .release : .pass
        }
        if held {
            return .repeatConsumed
        }
        return isEnabled ? .press : .pass
    }
}
