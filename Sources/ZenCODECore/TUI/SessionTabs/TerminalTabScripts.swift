//
//  TerminalTabScripts.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  The scripts for iTerm2 and Terminal.app. They are constant: names and paths
//  reach them only as the arguments of their `run`.
//

/// The scripts `osascript` runs for the terminals of macOS.
enum TerminalTabScripts {
    /// What the `show` and `close` scripts return when the tab is gone.
    static let closed = "closed"
    /// What ``terminalClose`` returns when a program still runs in the tab.
    static let busy = "busy"

    /// AppleScript. Arguments: the line to type. Opens a tab with the default
    /// profile in the current window, types the line into it, selects the tab
    /// that was selected, and returns the ID of the new session.
    static let iTerm2Open = """
    on run argv
        tell application id "com.googlecode.iterm2"
            tell current window
                set previousTab to current tab
                set newTab to (create tab with default profile)
                set newSession to current session of newTab
                tell newSession to write text (item 1 of argv)
                tell previousTab to select
                return id of newSession
            end tell
        end tell
    end run
    """

    /// AppleScript. Arguments: the ID of the session.
    static let iTerm2Show = """
    on run argv
        set wanted to item 1 of argv
        tell application id "com.googlecode.iterm2"
            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    repeat with aSession in sessions of aTab
                        if id of aSession is wanted then
                            tell aWindow to select
                            tell aTab to select
                            tell aSession to select
                            activate
                            return "shown"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "closed"
    end run
    """

    /// JavaScript. Arguments: the folder, and the line to type. Returns the ID
    /// of the new window.
    ///
    /// Terminal cannot be asked for a tab without the Accessibility permission,
    /// but its service "New Terminal Tab at Folder" opens one; the English name
    /// works in every language. Without the service it opens a window. Every
    /// tab is a window with an ID of its own. The pasteboard must not be
    /// released before the tab is there, or none opens.
    static let terminalOpen = """
    ObjC.import('AppKit');
    ObjC.import('CoreGraphics');

    function run(argv) {
        const workspace = $.NSWorkspace.sharedWorkspace, previous = workspace.frontmostApplication;
        const terminal = Application('Terminal');
        const pid = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('com.apple.Terminal')
            .objectAtIndex(0).processIdentifier;
        const onScreen = () => ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1, 0)))
            .filter(w => w.kCGWindowOwnerPID === pid && w.kCGWindowLayer === 0)
            .map(w => w.kCGWindowNumber);
        const ids = () => terminal.windows.id();
        const added = (known) => {
            for (let attempt = 0; attempt < 100; attempt++) {
                const id = ids().find(i => !known.includes(i));
                if (id !== undefined) return id;
                delay(0.05);
            }
        };
        const before = ids(), shown = onScreen().find(i => before.includes(i));
        const restore = () => {
            if (shown) terminal.windows.byId(shown).frontmost = true;
            previous.activateWithOptions(0);
        };

        const pasteboard = $.NSPasteboard.pasteboardWithUniqueName;
        pasteboard.clearContents;
        pasteboard.setStringForType($(argv[0]), $.NSPasteboardTypeString);
        const tab = $.NSPerformService('New Terminal Tab at Folder', pasteboard) ? added(before) : undefined;
        pasteboard.releaseGlobally;
        if (tab !== undefined) {
            restore();
            terminal.doScript(argv[1], { in: terminal.windows.byId(tab) });
            return tab;
        }

        const known = ids();
        terminal.doScript(argv[1]);
        const window = added(known);
        restore();
        if (window === undefined) throw new Error('Terminal opened no window.');
        return window;
    }
    """

    /// JavaScript. Arguments: the ID of the window. Terminal may still list a
    /// window that just closed: then asking for it fails with errAENoSuchObject.
    static let terminalShow = """
    function run(argv) {
        const terminal = Application('Terminal'), id = Number(argv[0]);
        if (!terminal.windows.id().includes(id)) return 'closed';
        try {
            terminal.windows.byId(id).frontmost = true;
        } catch (error) {
            if (error.errorNumber === -1728) return 'closed';
            throw error;
        }
        terminal.activate();
        return 'shown';
    }
    """

    /// AppleScript. Arguments: the ID of the session. Closes it, after a moment
    /// that gives the `zen` that ran there the time to leave.
    static let iTerm2Close = """
    on run argv
        set wanted to item 1 of argv
        delay 1
        tell application id "com.googlecode.iterm2"
            repeat with aWindow in windows
                repeat with aTab in tabs of aWindow
                    repeat with aSession in sessions of aTab
                        if id of aSession is wanted then
                            tell aSession to close
                            return "closed"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "closed"
    end run
    """

    /// JavaScript. Arguments: the ID of the window. Closes it, and only it, not
    /// the other tabs of its group, once its tab is back at the prompt. Returns
    /// "busy" and leaves it open when a program still runs there after 5
    /// seconds.
    static let terminalClose = """
    function run(argv) {
        const terminal = Application('Terminal'), id = Number(argv[0]);
        if (!terminal.windows.id().includes(id)) return 'closed';
        try {
            const window = terminal.windows.byId(id);
            for (let attempt = 0; window.tabs[0].busy(); attempt++) {
                if (attempt === 50) return 'busy';
                delay(0.1);
            }
            window.close();
        } catch (error) {
            if (error.errorNumber !== -1728) throw error;
        }
        return 'closed';
    }
    """
}
