import CoreGraphics
import Foundation
import Testing

@testable import desktop_tools_feature

@Suite
struct DesktopElementReferenceTests {
    private let fingerprint = "fbbf52e3"







    @Test
    func pathDepthAndLengthAreBounded() throws {
        let deepPath = Array(repeating: "0", count: DesktopElementReference.maximumPathDepth + 1).joined(separator: ".")
        #expect(throws: DesktopControlError.self) {
            _ = try DesktopElementReference(parsing: "p1.w2:\(deepPath):AXButton:fbbf52e3")
        }
        let maximumPath = Array(repeating: 0, count: DesktopElementReference.maximumPathDepth)
        let atLimit = DesktopElementReference(pid: 1, window: .windowID(2), path: maximumPath, role: "AXButton", fingerprint: fingerprint)
        #expect(try DesktopElementReference(parsing: try #require(atLimit.encoded)) == atLimit)

        let tooLong = DesktopElementReference(
            pid: 1, window: .windowIndex(0, titlePrefix: String(repeating: "🎬", count: 64)),
            path: Array(repeating: 999_999, count: DesktopElementReference.maximumPathDepth), role: "AXButton",
            fingerprint: fingerprint
        )
        #expect(tooLong.encoded == nil)
        #expect(throws: DesktopControlError.self) {
            _ = try DesktopElementReference(parsing: "p1.w2:0:AXButton:fbbf52e3" + String(repeating: "x", count: 1024))
        }
    }





    // MARK: Fingerprint



}

@Suite
struct DesktopElementPolicyTests {
    private func element(
        _ role: String,
        subrole: String? = nil,
        title: String? = nil,
        description: String? = nil,
        value: String? = nil,
        placeholder: String? = nil,
        identifier: String? = nil,
        roleDescription: String? = nil,
        ref: String? = nil
    ) -> DesktopElementInfo {
        DesktopElementPolicy.makeInfo(
            role: role, subrole: subrole, roleDescription: roleDescription, title: title,
            description: description, value: value, placeholder: placeholder, identifier: identifier, ref: ref
        )
    }











    // MARK: Truncated visits

    @Test
    func truncatedVisitActsOnlyOnASingleExactMatch() {
        // A lone substring match is not enough when the visit was cut short.
        #expect(DesktopElementPolicy.choose([element("AXButton", title: "Save as…")], query: "save", visitIsComplete: false) == .incomplete([0]))
        #expect(DesktopElementPolicy.choose([element("AXButton", title: "Save as…")], query: "save", visitIsComplete: true) == .unique(0))
        // A single exact match still wins.
        #expect(DesktopElementPolicy.choose([element("AXButton", title: "Save")], query: "save", visitIsComplete: false) == .unique(0))
        let mixed = [element("AXButton", title: "Save as…"), element("AXButton", description: "SAVE"), element("AXMenuItem", title: "Autosave")]
        #expect(DesktopElementPolicy.choose(mixed, query: "save", visitIsComplete: false) == .unique(1))
        // Two exact matches, or none among several, stay unresolved, exact first.
        let twoExact = [element("AXButton", title: "OK x"), element("AXButton", title: "ok"), element("AXButton", title: "OK")]
        #expect(DesktopElementPolicy.choose(twoExact, query: "ok", visitIsComplete: false) == .incomplete([1, 2, 0]))
        let noneExact = [element("AXButton", title: "Save as…"), element("AXMenuItem", title: "Autosave")]
        #expect(DesktopElementPolicy.choose(noneExact, query: "save", visitIsComplete: false) == .incomplete([0, 1]))
        #expect(DesktopElementPolicy.choose([], query: "save", visitIsComplete: false) == .noMatch)
    }



    // MARK: set_value



    // MARK: Argument validation








}

@Suite
struct DesktopHostInputPolicyTests {
    private func exact(_ pid: Int32) -> DesktopHostInputPolicy.Selection { .init(pid: pid, isExact: true) }









}

@Suite
struct DesktopKeyboardFocusPolicyTests {




}
