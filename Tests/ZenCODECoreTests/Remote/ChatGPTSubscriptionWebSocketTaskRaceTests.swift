//
//  ChatGPTSubscriptionWebSocketTaskRaceTests.swift
//  ZenCODE
//
//  Focused lifecycle synchronization coverage for the WebSocket task.
//

import Foundation
import Synchronization
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite("ChatGPT WebSocket task lifecycle")
struct ChatGPTSubscriptionWebSocketTaskRaceTests {
    @Test
    func terminalCancellationConsumesConnectedDriverAndClosesItOnce() async {
        let closeCodes = Mutex<[UInt16?]>([])
        let driver = ChatGPTSubscriptionNIOWebSocketDriver(
            maximumQueuedApplicationMessages: 1,
            receiveFrame: {
                throw RemoteTransportError.closed
            },
            sendFrame: { _ in },
            closeConnection: { _, _ in }
        )
        let task = ChatGPTSubscriptionNIOWebSocketTask(
            driverFactory: { driver },
            closeDriver: { driver, closeCode, reason in
                closeCodes.withLock { $0.append(closeCode) }
                Task(name: "ChatGPT WebSocket cancellation test close") {
                    await driver.close(code: closeCode, reason: reason)
                }
            }
        )

        task.resume()
        do {
            _ = try await task.receive()
            Issue.record("A driver failure unexpectedly produced a message.")
        } catch {
            // The failed receive transitions the task to terminal `.completed`.
        }
        #expect(task.state == .completed)

        task.cancel(
            with: ChatGPTSubscriptionWebSocketCloseCode.goingAway,
            reason: nil
        )
        task.cancel(
            with: ChatGPTSubscriptionWebSocketCloseCode.goingAway,
            reason: nil
        )

        #expect(closeCodes.withLock { $0 } == [
            ChatGPTSubscriptionWebSocketCloseCode.goingAway
        ])
    }
}
