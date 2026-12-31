import Testing
@testable import MacosTools

/// The sender name goes in front of `<address>`: nothing in it may bring in
/// another address. No test drives Mail.
struct MailSenderNameTests {
    @Test
    func senderNameKeepsNothingThatCanCarryAnAddress() {
        #expect(
            MailController.senderDisplayName(" \"Zen\" <eve@example.com>,\r\nBcc: x\u{0}\u{2028} ")
                == "Zen eve@example.comBcc: x"
        )
    }
}
