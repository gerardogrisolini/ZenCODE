import Foundation
@testable import BrowserToolsFeature
import FeatureKit
import Testing
import ToolCore

extension BrowserToolsFeatureTests {








    @Test
    func browserToolCatalogContainsLegacyAndPersistentPageTools() throws {
        let descriptors = BrowserToolsFeatureRunner.tools().map(\.descriptor)
        let expectedNames: Set<String> = [
            "browser.google_search",
            "browser.visit_page",
            "browser.open",
            "browser.pages",
            "browser.goto",
            "browser.read",
            "browser.viewport",
            "browser.reset_state",
            "browser.wait",
            "browser.assert",
            "browser.snapshot",
            "browser.inspect",
            "browser.wait_element",
            "browser.assert_element",
            "browser.console",
            "browser.network",
            "browser.screenshot",
            "browser.compare_screenshots",
            "browser.print_pdf",
            "browser.performance",
            "browser.act",
            "browser.dialog",
            "browser.close_page",
            "browser.login",
        ]

        #expect(Set(descriptors.map(\.name)) == expectedNames)
        for descriptor in descriptors {
            let data = try JSONEncoder().encode(descriptor)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(object?["name"] as? String == descriptor.name)
            #expect(object?["inputSchema"] as? String != nil)
        }
    }

}
