//
//  GeminiLiveContractTests.swift
//  ZenCODE
//
//  The provider semantics of Gemini Live that the rest of the live stack
//  relies on, pinned as a contract on top of the exact-JSON tests of
//  GeminiLiveDialectTests: what every thinking selection puts in the setup and
//  how the setup declares the tools, what the parser reports for a tool turn,
//  and what the user is told when a quota is exhausted. How a close frame
//  becomes a failure is pinned in RealtimeConnectionTests.
//

import Foundation
import Testing
import ToolCore
import ZenCODERuntime

@Suite("Gemini Live provider contract")
struct GeminiLiveContractTests {
    // MARK: - Fixtures

    private static let tools: [RealtimeToolDeclaration] = [
        RealtimeToolDeclaration(
            wireName: "fixture_echo",
            description: "Echoes the text.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "text": .object(["type": .string("string")]),
                    "count": .object(["type": .string("integer")])
                ]),
                "required": .array([.string("text")])
            ])
        ),
        // No parameters at all.
        RealtimeToolDeclaration(wireName: "ping", description: ""),
        // A schema that the Live API subset reduces to nothing.
        RealtimeToolDeclaration(
            wireName: "flag",
            description: "Raises the flag.",
            parameters: .object(["type": .string("object"), "additionalProperties": .bool(false)])
        )
    ]

    private static func configuration(
        thinkingLevel: String?,
        tools: [RealtimeToolDeclaration] = GeminiLiveContractTests.tools,
        modelID: String = "gemini-live",
        instructions: String = "Be brief.",
        voice: String? = nil,
        sampleRate: Int = 24_000,
        resumptionHandle: String? = nil
    ) -> RealtimeSessionConfiguration {
        RealtimeSessionConfiguration(
            modelID: modelID,
            instructions: instructions,
            tools: tools,
            voice: voice,
            sampleRate: sampleRate,
            resumptionHandle: resumptionHandle,
            thinkingLevel: thinkingLevel
        )
    }

    private static func setup(_ configuration: RealtimeSessionConfiguration) throws -> [String: Any] {
        let message = GeminiLiveDialect().configurationMessage(configuration)
        return try #require(message["setup"] as? [String: Any])
    }

    private static func thinkingConfig(of setup: [String: Any]) -> [String: Any]? {
        (setup["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
    }

    private static func declarations(of setup: [String: Any]) throws -> [[String: Any]] {
        let tools = try #require(setup["tools"] as? [[String: Any]])
        return tools.flatMap { $0["functionDeclarations"] as? [[String: Any]] ?? [] }
    }

    private static func parser() -> any RealtimeEventParser {
        GeminiLiveDialect().makeParser()
    }

    /// The failure that a close frame becomes in the production socket, which
    /// hands every frame to a `RealtimeFrameAssembler`.
    private static func assembledCloseFailure(code: UInt16, reason: String?) -> RealtimeFailure? {
        var assembler = RealtimeFrameAssembler()
        do {
            _ = try assembler.append(.close(code: code, reason: reason))
            return nil
        } catch {
            return error as? RealtimeFailure
        }
    }

    /// The failure of an `error` message, `nil` when the message parses
    /// without one.
    private static func thrown(_ message: String) -> RealtimeFailure? {
        var parser = Self.parser()
        do {
            let events = try parser.parse(message)
            for case let .failure(failure) in events {
                return failure
            }
            return nil
        } catch {
            return error as? RealtimeFailure
        }
    }

    // MARK: - Thinking

    /// What a thinking selection means on the wire. The behavior is written out
    /// on every row, not derived from the level, so that a change of the rule
    /// in the dialect fails the test instead of moving the expectation along.
    struct ThinkingContract: Sendable, CustomTestStringConvertible {
        let selection: AgentThinkingSelection
        /// The `thinkingLevel` of the setup; `nil` is the fast mode, which
        /// sends no thinking config at all.
        let level: String?
        /// The behavior of every function. The fast mode declares them
        /// `BLOCKING`, so the client waits for every result before the turn
        /// goes on; a session that thinks reasons in the background, where the
        /// Live API only accepts `NON_BLOCKING`.
        let behavior: String

        var testDescription: String { "\(selection)" }
    }

    static let thinkingContracts: [ThinkingContract] = [
        ThinkingContract(selection: .off, level: nil, behavior: "BLOCKING"),
        ThinkingContract(selection: .enabled, level: nil, behavior: "BLOCKING"),
        ThinkingContract(selection: .minimal, level: nil, behavior: "BLOCKING"),
        ThinkingContract(selection: .low, level: "LOW", behavior: "NON_BLOCKING"),
        ThinkingContract(selection: .medium, level: "MEDIUM", behavior: "NON_BLOCKING"),
        ThinkingContract(selection: .high, level: "HIGH", behavior: "NON_BLOCKING"),
        ThinkingContract(selection: .xhigh, level: "HIGH", behavior: "NON_BLOCKING"),
        ThinkingContract(selection: .max, level: "HIGH", behavior: "NON_BLOCKING"),
        ThinkingContract(selection: .ultra, level: "HIGH", behavior: "NON_BLOCKING")
    ]

    @Test("a thinking selection decides the level, the thoughts, and the behavior of every function", arguments: thinkingContracts)
    func selectionDecidesTheSetup(_ contract: ThinkingContract) throws {
        let level = GeminiLiveDialect().thinkingLevel(for: contract.selection)
        #expect(level == contract.level)

        let message = GeminiLiveDialect().configurationMessage(Self.configuration(thinkingLevel: level))
        let setup = try #require(message["setup"] as? [String: Any])

        if let expectedLevel = contract.level {
            let config = try #require(Self.thinkingConfig(of: setup))
            #expect(Set(config.keys) == ["thinkingLevel", "includeThoughts"])
            #expect(config["thinkingLevel"] as? String == expectedLevel)
            #expect(config["includeThoughts"] as? Bool == true)
        } else {
            let generationConfig = try #require(setup["generationConfig"] as? [String: Any])
            #expect(Set(generationConfig.keys) == ["responseModalities"])
        }
        // Neither a MINIMAL level nor a token budget is ever sent.
        let json = try RealtimeWireJSON.encode(message)
        #expect(!json.contains("MINIMAL"))
        #expect(!json.contains("thinkingBudget"))

        let declarations = try Self.declarations(of: setup)
        #expect(declarations.compactMap { $0["name"] as? String } == Self.tools.map(\.wireName))
        for declaration in declarations {
            // A function without a behavior would be non-blocking on
            // `gemini-4-live`, whatever the thinking level is.
            #expect(declaration["behavior"] as? String == contract.behavior, "\(declaration["name"] ?? "?")")
        }
    }

    // MARK: - Tool declarations

    struct SetupVariant: Sendable, CustomTestStringConvertible {
        let name: String
        let modelID: String
        let instructions: String
        let voice: String?
        let sampleRate: Int
        let resumptionHandle: String?

        var testDescription: String { name }
    }

    static let setupVariants: [SetupVariant] = [
        SetupVariant(
            name: "bare", modelID: "gemini-live", instructions: "",
            voice: nil, sampleRate: 24_000, resumptionHandle: nil
        ),
        SetupVariant(
            name: "voice and instructions", modelID: "gemini-4-live", instructions: "Be brief.",
            voice: "Charon", sampleRate: 24_000, resumptionHandle: nil
        ),
        SetupVariant(
            name: "resumed session", modelID: "models/gemini-4-live", instructions: "Be brief.",
            voice: nil, sampleRate: 16_000, resumptionHandle: "resume-handle"
        )
    ]

    @Test(
        "the level and the behavior follow the thinking selection alone, also when the session is resumed",
        arguments: thinkingContracts, setupVariants
    )
    func levelAndBehaviorDoNotDependOnTheRestOfTheSetup(_ contract: ThinkingContract, _ variant: SetupVariant) throws {
        let configuration = Self.configuration(
            thinkingLevel: contract.level,
            modelID: variant.modelID,
            instructions: variant.instructions,
            voice: variant.voice,
            sampleRate: variant.sampleRate,
            resumptionHandle: variant.resumptionHandle
        )
        let setup = try Self.setup(configuration)

        let behaviors = try Self.declarations(of: setup).map { $0["behavior"] as? String }
        #expect(behaviors == Array(repeating: contract.behavior, count: Self.tools.count))
        #expect(Self.thinkingConfig(of: setup)?["thinkingLevel"] as? String == contract.level)
        if let handle = variant.resumptionHandle {
            let resumption = try #require(setup["sessionResumption"] as? [String: Any])
            #expect(resumption["handle"] as? String == handle)
        }
    }

    @Test("a setup without tools declares no function, whatever the thinking level", arguments: thinkingContracts)
    func noToolsNoDeclarations(_ contract: ThinkingContract) throws {
        let setup = try Self.setup(Self.configuration(thinkingLevel: contract.level, tools: []))

        #expect(setup["tools"] == nil)
    }

    // MARK: - Tool turns

    private static let toolCallMessage = #"""
    {"toolCall":{"functionCalls":[{"id":"call-1","name":"fixture_echo","args":{"text":"hi"}}]}}
    """#
    private static let call = RealtimeToolCall(
        id: "call-1", wireName: "fixture_echo", arguments: ["text": .string("hi")]
    )

    private static func audioMessage(_ bytes: [UInt8]) -> String {
        let data = Data(bytes).base64EncodedString()
        return #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"\#(data)"}}]}}}"#
    }

    /// Gemini Live sends this `turnComplete` right after the call, before the
    /// client has answered it. The parser does not know the thinking mode: the
    /// absence of an interaction status alone makes it a `turnComplete`.
    @Test("without an interaction status, a turnComplete after a tool call is a turnComplete and the next answer starts a response")
    func turnCompleteAfterAToolCallWithoutInteractionStatus() throws {
        var parser = Self.parser()

        let asked = try parser.parse(Self.toolCallMessage)
        let ended = try parser.parse(#"{"serverContent":{"turnComplete":true}}"#)
        let answered = try parser.parse(Self.audioMessage([1]))
        let finished = try parser.parse(#"{"serverContent":{"turnComplete":true}}"#)

        #expect(asked == [.responseStarted, .toolCalls([Self.call])])
        #expect(ended == [.turnComplete])
        #expect(answered == [.responseStarted, .audio(Data([1]))])
        #expect(finished == [.turnComplete])
    }

    // MARK: - Quota

    private static let creditsDepleted = """
    Your prepayment credits are depleted. Please go to AI Studio at https://aistudio.google.com/projects to upgrade.
    """
    /// The standard text of a Gemini 429.
    private static let rateLimitText = "You exceeded your current quota, please check your plan and billing details."

    private static let quotaMessage =
        "Gemini reports that the quota or billing limit has been reached. Check the plan and billing details."
    private static let rateLimitMessage = "Gemini is receiving too many requests. Wait a moment and try again."
    private static let serverErrorMessage = "Gemini reported a server error. Try again shortly."

    @Test("depleted credits that close the socket and a RESOURCE_EXHAUSTED error message give the user the same quota message")
    func quotaMessageIsTheSameOnBothChannels() throws {
        let close = try #require(Self.assembledCloseFailure(code: 1011, reason: Self.creditsDepleted))
        let error = try #require(Self.thrown(#"{"error":{"code":402,"status":"RESOURCE_EXHAUSTED"}}"#))

        #expect(close == RealtimeFailure(.quota, closeCode: 1011))
        #expect(error == RealtimeFailure(.quota, providerCode: 402, providerStatus: "RESOURCE_EXHAUSTED"))
        #expect(close.attributed(to: "Gemini").errorDescription == Self.quotaMessage)
        #expect(error.attributed(to: "Gemini").errorDescription == Self.quotaMessage)
    }

    @Test("a 1011 close that names no quota gives the server error message", arguments: [nil, "Internal error encountered."] as [String?])
    func closeWithoutQuotaIsAServerError(_ reason: String?) throws {
        let close = try #require(Self.assembledCloseFailure(code: 1011, reason: reason))

        #expect(close == RealtimeFailure(.serverError, closeCode: 1011))
        #expect(close.attributed(to: "Gemini").errorDescription == Self.serverErrorMessage)
    }

    /// The trade-off of reading the reason of a close: the error message of a
    /// rate limit carries a code (429) that tells it from a depleted quota, and
    /// a close frame carries free text only. The standard text of a 429 names
    /// the quota, so on a 1011 close it is a quota failure, which tells the user
    /// to check the plan instead of waiting for a moment.
    @Test("the 429 error message is a rate limit, but its text on a 1011 close is a quota failure")
    func aRateLimitOnACloseIsReportedAsAQuota() throws {
        let message = try #require(Self.thrown(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED"}}"#))
        let close = try #require(Self.assembledCloseFailure(code: 1011, reason: Self.rateLimitText))

        #expect(message == RealtimeFailure(.rateLimited, providerCode: 429, providerStatus: "RESOURCE_EXHAUSTED"))
        #expect(message.attributed(to: "Gemini").errorDescription == Self.rateLimitMessage)
        #expect(close == RealtimeFailure(.quota, closeCode: 1011))
        #expect(close.attributed(to: "Gemini").errorDescription == Self.quotaMessage)
    }
}
