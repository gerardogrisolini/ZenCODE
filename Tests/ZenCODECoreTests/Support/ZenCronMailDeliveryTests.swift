//
//  ZenCronMailDeliveryTests.swift
//  ZenCODE
//

import Testing
import ToolCore
@testable import ZenCODERuntime

/// The mail of a scheduled run. No test sends one or starts a feature.
struct ZenCronMailDeliveryTests {
    @Test
    func deliveryNamesTheSenderAndLeavesTheAddressToTheDefaultAccount() {
        let service = SwiftFeatureHostDeclaration.Service(
            kind: "mail.send",
            tool: "macos.mail",
            arguments: ["action": .string("send"), "confirm": .bool(true)]
        )

        let arguments = ZenCronMailDelivery.sendArguments(
            service: service,
            recipient: "me@example.com",
            subject: "subject",
            body: "body"
        )

        // No `from`: the address stays the default one.
        #expect(arguments == [
            "action": .string("send"),
            "confirm": .bool(true),
            "from_name": .string("ZenCODE"),
            "to": .array([.string("me@example.com")]),
            "subject": .string("subject"),
            "body": .string("body")
        ])
    }
}
