//
//  AgentBindingMenuTests+PseudoTerminal.swift
//  ZenCODE
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import ZenCODERuntime
@testable import ZenCODECore

extension AgentBindingMenuTests {
    // MARK: A real terminal

    private struct TerminalUnavailable: Error {}
    private struct TimedOut: Error {}

    /// A pseudo-terminal: the controller, where the test types, and the
    /// terminal, which the menus read. It starts in the normal (canonical)
    /// mode a terminal has while no menu is open. The same `openpty` call on
    /// Darwin and Glibc.
    private static func openPseudoTerminal() throws -> (controller: Int32, terminal: Int32) {
        var controller: Int32 = -1
        var terminal: Int32 = -1
        guard openpty(&controller, &terminal, nil, nil, nil) == 0 else { throw TerminalUnavailable() }
        var attributes = termios()
        guard tcgetattr(terminal, &attributes) == 0 else {
            close(terminal)
            close(controller)
            throw TerminalUnavailable()
        }
        attributes.c_lflag |= tcflag_t(ICANON | ECHO)
        attributes.c_iflag |= tcflag_t(ICRNL)
        guard tcsetattr(terminal, TCSANOW, &attributes) == 0 else {
            close(terminal)
            close(controller)
            throw TerminalUnavailable()
        }
        return (controller, terminal)
    }

    /// What a menu does when it opens: the line being edited becomes readable.
    private static func makeNonCanonical(_ terminal: Int32) throws {
        var attributes = termios()
        guard tcgetattr(terminal, &attributes) == 0 else { throw TerminalUnavailable() }
        attributes.c_lflag &= ~tcflag_t(ICANON | ECHO)
        guard tcsetattr(terminal, TCSANOW, &attributes) == 0 else { throw TerminalUnavailable() }
    }

    private static func type(_ text: String, into controller: Int32) {
        let bytes = Array(text.utf8)
        #expect(bytes.withUnsafeBytes { write(controller, $0.baseAddress, $0.count) } == bytes.count)
    }

    private static func isReadable(_ descriptor: Int32, timeoutMilliseconds: Int32 = 0) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, timeoutMilliseconds) > 0 && entry.revents & Int16(POLLIN) != 0
    }

    private static func readAvailable(from descriptor: Int32) -> [UInt8] {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while isReadable(descriptor), read(descriptor, &byte, 1) == 1 {
            bytes.append(byte)
        }
        return bytes
    }

    private static func waitUntilReadable(_ descriptor: Int32) throws {
        let deadline = Date().addingTimeInterval(30)
        while !isReadable(descriptor, timeoutMilliseconds: 50) {
            guard Date() < deadline else { throw TimedOut() }
        }
    }

    /// Waits until the terminal has echoed an Esc (as `^[`, or as itself):
    /// the line discipline has taken it into the line being edited.
    private static func waitForEchoOfEscape(on controller: Int32) throws {
        let deadline = Date().addingTimeInterval(30)
        var echo: [UInt8] = []
        while !(echo.contains(0x1B) || String(decoding: echo, as: UTF8.self).contains("^[")) {
            guard Date() < deadline else { throw TimedOut() }
            if isReadable(controller, timeoutMilliseconds: 50) {
                echo += readAvailable(from: controller)
            }
        }
    }

    /// Enter and Esc typed while no menu is open: Enter ends a line, the Esc
    /// starts the next one.
    private static func typeEnterAndEscapeWhileWaiting(on pty: (controller: Int32, terminal: Int32)) throws {
        type("\r\u{1B}", into: pty.controller)
        try waitUntilReadable(pty.terminal)
        try waitForEchoOfEscape(on: pty.controller)
    }

    @Test
    func withoutTheDiscardTheNextMenuWouldReadTheKeysTypedWhileWaiting() throws {
        let pty = try Self.openPseudoTerminal()
        defer {
            close(pty.terminal)
            close(pty.controller)
        }
        try Self.typeEnterAndEscapeWhileWaiting(on: pty)

        try Self.makeNonCanonical(pty.terminal)

        // Enter (as a newline) would choose "Done", the Esc would cancel.
        #expect(Self.readAvailable(from: pty.terminal) == [0x0A, 0x1B])
    }

    @Test
    func theDiscardDropsTheKeysTypedWhileWaitingAndKeepsTheLaterOnes() throws {
        let pty = try Self.openPseudoTerminal()
        defer {
            close(pty.terminal)
            close(pty.controller)
        }
        try Self.typeEnterAndEscapeWhileWaiting(on: pty)

        #expect(Runner.discardPendingTerminalInput(fileDescriptor: pty.terminal))
        try Self.makeNonCanonical(pty.terminal)

        #expect(!Self.isReadable(pty.terminal))
        // A key typed once the menu is back reaches it.
        Self.type("\u{1B}", into: pty.controller)
        try Self.waitUntilReadable(pty.terminal)
        #expect(Self.readAvailable(from: pty.terminal) == [0x1B])
    }

    @Test
    func aDescriptorThatIsNotATerminalKeepsItsInput() throws {
        var descriptors: [Int32] = [0, 0]
        try #require(pipe(&descriptors) == 0)
        defer {
            close(descriptors[0])
            close(descriptors[1])
        }
        Self.type("\r", into: descriptors[1])

        #expect(!Runner.discardPendingTerminalInput(fileDescriptor: descriptors[0]))
        #expect(Self.readAvailable(from: descriptors[0]) == [0x0D])
    }
}
