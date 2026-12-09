//
//  ZenLineRouteTests.swift
//  ZenAppSessionTests
//

import Foundation
import Testing
import ZenCODECore
@testable import ZenAppSession

@Suite
struct ZenLineRouteTests {
    private let registry = ZenAppCommands.registry

    private func route(
        _ line: String,
        running: Bool,
        queued: Bool = false,
        registry: ChatCommandRegistry? = nil,
        context: ChatCommandContext = []
    ) -> ZenLineRoute {
        ZenLineRoute.route(
            for: line,
            isLineRunning: running,
            hasQueuedLines: queued,
            registry: registry ?? self.registry,
            context: context
        )
    }

    @Test("Nothing runs: every line runs now")
    func idleLinesRun() {
        #expect(route("Hello", running: false) == .run)
        #expect(route("/models", running: false) == .run)
        #expect(route("  /help  ", running: false) == .run)
    }


    @Test("A line runs: a prompt waits in the queue")
    func promptsQueueWhileRunning() {
        #expect(route("Next prompt", running: true) == .queue)
        #expect(route("Next prompt", running: true, queued: true) == .queue)
    }

    @Test("/tools logs only opens the log viewer: it runs beside a line, as in the terminal; the rest of /tools does not")
    func toolLogsRunBeside() {
        for line in ["/tools logs", "/tools LOGS", "  /tools   logs  "] {
            #expect(route(line, running: true) == .runBeside, "\(line)")
            #expect(route(line, running: true, queued: true) == .runBeside, "\(line)")
        }
        let refused = ZenLineRoute.refuse("ZenCODE: command '/tools' is unavailable while a prompt is running.")
        for line in ["/tools", "/tools all", "/tools logs extra", "/tools log"] {
            #expect(route(line, running: true) == refused, "\(line)")
        }
        // Nothing runs: it runs now, or waits for the lines before it.
        #expect(route("/tools logs", running: false) == .run)
        #expect(route("/tools logs", running: false, queued: true) == .queue)
        // A registry that does not name /tools answers as for any unknown command.
        let withoutTools = ChatCommandRegistry(shared: [])
        #expect(route("/tools logs", running: true, registry: withoutTools)
            == .refuse("ZenCODE: unknown command '/tools'."))
    }



    @Test("/stats only reads the statistics: it runs beside a line, as in the terminal")
    func statsRunBeside() {
        for line in ["/stats", "/stats today", "  /stats   all  "] {
            #expect(route(line, running: true) == .runBeside, "\(line)")
            #expect(route(line, running: true, queued: true) == .runBeside, "\(line)")
            #expect(route(line, running: false) == .run, "\(line)")
        }
        #expect(route("/stats", running: false, queued: true) == .queue)
    }

    @Test("A line runs: a hidden command answers as hidden")
    func hiddenCommandsAnswerAsHidden() {
        let registry = ChatCommandRegistry(
            shared: ChatCommandRegistry.sharedDescriptors,
            channel: [(after: "", descriptors: [
                ChatCommandDescriptor(
                    command: "/builder", summary: "b", help: "b",
                    scope: .channel, availability: .builderAgent, hiddenMessage: "Builder only."
                ),
                ChatCommandDescriptor(
                    command: "/secret", summary: "s", help: "s",
                    scope: .channel, availability: .builderAgent
                ),
            ])]
        )
        #expect(route("/builder", running: true, registry: registry)
            == .refuse("ZenCODE: command '/builder' is unavailable while a prompt is running."))
        #expect(route("/secret", running: true, registry: registry)
            == .refuse("ZenCODE: unknown command '/secret'."))
        #expect(route("/secret", running: true, registry: registry, context: .builderAgent)
            == .refuse("ZenCODE: command '/secret' is unavailable while a prompt is running."))
    }





}
