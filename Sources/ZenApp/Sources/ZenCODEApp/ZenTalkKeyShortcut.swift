import AppKit
import SwiftUI

/// Takes the walkie-talkie key of one conversation window at the AppKit event
/// level, before the composer's field editor binds F5 to word completion.
/// SwiftUI's `onKeyPress` misses hardware function-key events, so
/// `ZenTalkKeyMonitor` is the reliable path: it forwards press and release to
/// the session and cancels a hold when the key stops being usable or the
/// window resigns key.
struct ZenTalkKeyShortcut: ViewModifier {
    let enabled: Bool
    let setPressed: (Bool) -> Void
    let cancel: () -> Void
    @State private var monitor: ZenTalkKeyMonitor?

    func body(content: Content) -> some View {
        content
            .background {
                ZenWindowAccessor { window in
                    if let monitor, monitor.isAttached(to: window) {
                        monitor.setEnabled { enabled }
                    } else {
                        monitor?.stop()
                        monitor = ZenTalkKeyMonitor(
                            window: window,
                            isEnabled: { enabled },
                            setPressed: setPressed,
                            cancel: cancel
                        )
                    }
                }
            }
            .onChange(of: enabled) { _, enabled in
                if enabled {
                    monitor?.setEnabled { enabled }
                } else {
                    monitor?.cancelHold()
                }
            }
            .onDisappear {
                monitor?.stop()
                monitor = nil
            }
    }
}
