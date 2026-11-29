import Foundation
import Testing
@testable import swift_tools_feature

private func outline(_ source: String, maxEntries: Int = 100) -> [String] {
    let lines = source.components(separatedBy: .newlines)
    return SwiftToolsSupport.swiftOutlineEntries(in: lines, maxEntries: maxEntries).entries
        .map { "\($0.line) \($0.depth) \($0.kind) \($0.name)" }
}

@Suite("SwiftTools outline")
struct SwiftOutlineTests {
    @Test func declarationsAreNestedAndQualified() {
        let source = """
        import Foundation

        // MARK: - Models

        public struct Point: Equatable {
            let x: Int
            var y: Int = 0

            init(x: Int) { self.x = x }

            mutating func move(by delta: Int) {
                let local = delta // not reported: nested in a function body
            }

            enum Kind {
                case origin
                case other(Int)
            }
        }

        extension Point {
            static func zero() -> Point { Point(x: 0) }
        }

        @MainActor final class Controller {
            class func make() -> Controller { Controller() }
            subscript(index: Int) -> Int { index }
        }

        protocol Shape {
            func area() -> Double
        }
        actor Counter {
            func increment() {}
        }
        """
        #expect(outline(source) == [
            "3 0 mark - Models",
            "5 0 struct Point",
            "6 1 let Point.x",
            "7 1 var Point.y",
            "9 1 init Point.init",
            "11 1 func Point.move",
            "15 1 enum Kind",
            "16 2 case origin",
            "17 2 case other",
            "21 0 extension Point",
            "22 1 func Point.zero",
            "25 0 class Controller",
            "26 1 func Controller.make",
            "27 1 subscript Controller.subscript",
            "30 0 protocol Shape",
            "31 1 func Shape.area",
            "33 0 actor Counter",
            "34 1 func Counter.increment",
        ])
    }





}
