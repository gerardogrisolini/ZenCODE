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
