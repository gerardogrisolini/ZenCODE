//
//  ACPTrailingTextFlushTests.swift
//  ZenCODE
//
//  The text the prompt-update buffer holds back reaches the client without
//  waiting for another update.
//

import Testing
@testable import ZenCODECore

struct ACPTrailingTextFlushTests {
    @Test(.timeLimit(.minutes(1)))
    func bufferedTextIsWrittenOnItsOwnAndItsMessageGoesOn() async {
        let transport = ACPWireRecordingTransport()
        let pipeline = ACPPromptUpdatePipeline(
            sessionID: "session",
            writer: ACPWriter(sink: transport.sink),
            buffer: ACPPromptUpdateBuffer()
        )

        // Nothing follows each chunk: only the trailing flush can write it.
        for (index, text) in ["I read ", "`foo.swift`."].enumerated() {
            await pipeline.enqueue(.init(kind: .consume(
                ZenCODEACPBridge.textChunkJSONUpdate(kind: "agent_message_chunk", text: text)
            ))).value
            await transport.wait(until: { transport.sessionUpdates().count > index })
        }

        let updates = transport.sessionUpdates()
        #expect(updates.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }
            == ["I read ", "`foo.swift`."])
        let messageIDs = updates.compactMap { $0["messageId"] as? String }
        #expect(messageIDs.count == 2)
        #expect(Set(messageIDs).count == 1)
    }
}
