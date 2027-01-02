import FeatureKit
import Foundation
import Testing
@testable import GPTLiveTools

/// The JSON `zen` and the feature exchange.
struct LiveCallProtocolTests {
    private func request(_ json: String) throws -> LiveCallRequest {
        try JSONDecoder().decode(LiveCallRequest.self, from: Data(json.utf8))
    }

    @Test
    func requestsAreReadFromTheirArguments() throws {
        #expect(try request(#"{"action":"offer","video":true}"#) == .offer(video: true))
        #expect(try request(#"{"action":"offer"}"#) == .offer(video: false))
        #expect(try request(#"{"action":"answer","sdp":"v=0"}"#) == .answer(sdp: "v=0"))
        #expect(try request(#"{"action":"frame","jpeg":"AQID"}"#) == .frame(jpeg: Data([1, 2, 3])))
        #expect(try request(#"{"action":"frame"}"#) == .frame(jpeg: nil))
        #expect(try request(#"{"action":"playback","enabled":false}"#) == .playback(enabled: false))
        #expect(try request(#"{"action":"close"}"#) == .close)
        #expect(throws: DecodingError.self) { try request(#"{"action":"answer"}"#) }
        #expect(throws: DecodingError.self) { try request(#"{"action":"hangup"}"#) }
    }

    @Test
    func eventsCarryTheirAttributes() {
        func line(_ event: LiveCallEvent) -> [String: [String: String]] {
            [event.persistentEvent.event: event.persistentEvent.attributes]
        }
        #expect(line(.speaking(true)) == ["live.speaking": ["active": "true"]])
        #expect(line(.speaking(false)) == ["live.speaking": ["active": "false"]])
        #expect(line(.ended(.connectionLost)) == ["live.ended": ["reason": "connection_lost"]])
        #expect(line(.ended(.deviceChanged)) == ["live.ended": ["reason": "device_changed"]])
    }

    /// Requests that reach neither the microphone nor the network.
    @Test
    func theServiceAnswersOnlyItsTool() async throws {
        let service = LiveCallService()
        func respond(_ tool: String, _ json: String) async throws -> String {
            String(decoding: try await service.respond(to: FeaturePersistentRequest(
                operation: .invoke, toolName: tool, inputData: Data(json.utf8)
            )), as: UTF8.self)
        }

        #expect(try await respond("gptlive.call", #"{"action":"close"}"#) == "{\"ok\":true,\"output\":{}}\n")
        await #expect(throws: LiveCallError.noCall) {
            try await respond("gptlive.call", #"{"action":"playback","enabled":true}"#)
        }
        await #expect(throws: LiveCallError.invalidArguments) { try await respond("gptlive.call", "{}") }
        await #expect(throws: LiveCallError.unknownTool("gptlive.other")) {
            try await respond("gptlive.other", #"{"action":"close"}"#)
        }
        await #expect(throws: LiveCallError.unknownTool("")) {
            try await service.respond(to: FeaturePersistentRequest(operation: .listTools))
        }
    }
}
