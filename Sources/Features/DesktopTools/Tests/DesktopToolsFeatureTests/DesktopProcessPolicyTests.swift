import FeatureKit
import Foundation
import Testing

@testable import desktop_tools_feature

@Suite
struct DesktopProcessPolicyTests {







    @Test
    func timeoutAndEitherTruncatedPipeFailClosed() {
        for flags in [(true, false, false), (false, true, false), (false, false, true)] {
            let result = FeatureProcessResult(
                exitCode: 0, stdoutData: Data("{}".utf8), stderrData: Data(),
                timedOut: flags.0, stdoutWasTruncated: flags.1, stderrWasTruncated: flags.2
            )
            #expect(throws: DesktopControlError.self) { try DesktopProcess.validate(result) }
        }
    }


}
