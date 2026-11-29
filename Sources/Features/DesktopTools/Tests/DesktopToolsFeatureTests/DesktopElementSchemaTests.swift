import CoreGraphics
import Foundation
import Testing

@testable import desktop_tools_feature

@Suite
struct DesktopElementSchemaTests {
    private func object(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }





    @Test
    func outputSchemaDescribesElements() throws {
        let root = try object(try #require(DesktopRunTool.outputSchema))
        let properties = try #require(root["properties"] as? [String: Any])
        for name in ["elements", "element", "focused_element", "focus_method"] {
            #expect(properties[name] != nil)
        }
        let defs = try #require(root["$defs"] as? [String: Any])
        let element = try #require(defs["element"] as? [String: Any])
        #expect(element["required"] as? [String] == ["role"])
        let elementProperties = try #require(element["properties"] as? [String: Any])
        let expected = [
            "ref", "role", "subrole", "role_description", "title", "description", "value", "placeholder",
            "identifier", "enabled", "focused", "value_settable", "frame", "center", "actions", "pid",
            "app_name", "window_title", "hosts_zen", "label"
        ]
        #expect(Set(elementProperties.keys) == Set(expected))
        let app = try #require(defs["app"] as? [String: Any])
        let appProperties = try #require(app["properties"] as? [String: Any])
        #expect(appProperties["hosts_zen"] != nil)
    }

    @Test
    func encodedElementKeysMatchTheSchema() throws {
        let info = DesktopElementPolicy.makeInfo(
            role: "AXButton", subrole: "AXCloseButton", roleDescription: "button", title: "Close",
            description: "close", value: "1", placeholder: "p", identifier: "id", enabled: true, focused: false,
            valueSettable: false, frame: CGRect(x: 1, y: 2, width: 3, height: 4), actions: ["AXPress"],
            pid: 9, appName: "App", windowTitle: "Window", hostsZen: true, ref: "p9.w1::AXButton", label: "Close | p"
        )
        let encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(info)) as? [String: Any])
        let root = try object(try #require(DesktopRunTool.outputSchema))
        let defs = try #require(root["$defs"] as? [String: Any])
        let element = try #require(defs["element"] as? [String: Any])
        let schemaKeys = Set(try #require(element["properties"] as? [String: Any]).keys)
        #expect(Set(encoded.keys) == schemaKeys)
    }

}
