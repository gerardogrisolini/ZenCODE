import Foundation
import Testing

@testable import MacosTools

@Suite
struct MacOSInputTests {
    private func decode(_ json: String) throws -> MacOSRunInput {
        try JSONDecoder().decode(MacOSRunInput.self, from: Data(json.utf8))
    }




}

@Suite
struct MacOSActionTests {



    @Test
    func destructiveAndOutboundActionsRequireConfirmation() {
        let confirmed = Set(MacOSAction.allCases.filter(\.requiresConfirmation))
        #expect(confirmed == [
            .calendarDeleteEvent, .remindersDelete, .contactsDelete,
            .mailSend, .mailReply, .mailDelete, .messagesSend, .notesDelete,
        ])
        #expect(MacOSApp.mail.confirmedActionNames == ["send", "reply", "delete"])
        #expect(MacOSApp.permissions.confirmedActionNames.isEmpty)
        #expect(MacOSApp.photos.confirmedActionNames.isEmpty)
    }

    @Test
    func controllerRefusesUnconfirmedDestructiveActionsBeforeTouchingAnyApp() async throws {
        let context = FeatureContextStub.make()
        for app in MacOSApp.allCases {
            for action in app.actions where action.requiresConfirmation {
                for json in [
                    #"{"action": "\#(action.shortName)"}"#,
                    #"{"action": "\#(action.shortName)", "confirm": false}"#,
                    #"{"action": "\#(action.rawValue)"}"#,
                ] {
                    let input = try JSONDecoder().decode(MacOSRunInput.self, from: Data(json.utf8))
                    do {
                        _ = try await MacOSController.execute(app, input, context: context)
                        Issue.record("\(app.toolName) \(action.shortName) ran without confirm=true")
                    } catch let error as MacOSControlError {
                        guard case .confirmationRequired(let name) = error else {
                            Issue.record("unexpected error \(error) for \(app.toolName) \(action.shortName)")
                            continue
                        }
                        #expect(name == action.shortName)
                    }
                }
            }
        }
    }

    @Test
    func controllerRejectsUnknownActionsBeforeTouchingAnyApp() async throws {
        let input = try JSONDecoder().decode(MacOSRunInput.self, from: Data(#"{"action": "explode"}"#.utf8))
        await #expect(throws: MacOSControlError.self) {
            _ = try await MacOSController.execute(.notes, input, context: FeatureContextStub.make())
        }
    }
}
