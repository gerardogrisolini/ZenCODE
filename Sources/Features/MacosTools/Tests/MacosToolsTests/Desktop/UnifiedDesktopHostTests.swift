import FeatureKit
import Foundation
import Testing
@testable import MacosTools

@Suite
struct UnifiedDesktopHostTests {
    @Test
    func legacyHostCannotDispatchEvenWithAGateNameInToolArguments() async throws {
        let input = try JSONDecoder().decode(DesktopRunInput.self, from: Data(#"{"action":"wait","duration":0,"hostGatedToolName":"macos.run"}"#.utf8))
        for name: String? in [nil, "desktop.run"] {
            do {
                _ = try await DesktopRunTool().run(input, context: FeatureContext(hostGatedToolName: name))
                Issue.record("Desktop dispatch without the matching host gate")
            } catch DesktopControlError.permissionRequired { }
        }
    }
}
