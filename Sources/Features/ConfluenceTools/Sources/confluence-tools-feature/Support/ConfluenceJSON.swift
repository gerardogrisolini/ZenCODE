import Dispatch
import Foundation
import ToolCore

/// Decodes JSON received from Confluence without trusting its shape.
///
/// `JSONDecoder` recurses once per nesting level with large frames, and tools
/// run on threads with a small stack, so a deeply nested payload — a crafted
/// page body, for instance — would overflow the stack and crash the feature
/// process. The nesting depth is therefore measured on the raw bytes first and
/// anything deeper than `maximumDepth` is refused; what remains is decoded on a
/// thread whose stack is sized for that depth.
enum ConfluenceJSON {
    /// Deepest nesting of objects and arrays accepted. A rendered ADF node
    /// uses two levels (the node object and its `content` array), so this
    /// covers more than the renderer's own nesting limit.
    static let maximumDepth = 128
    /// Payloads at most this deep are decoded on the calling thread.
    static let inlineDepth = 16
    static let decodingStackSize = 8 * 1_024 * 1_024

    /// Deepest nesting of `{` and `[` outside string literals, or `nil` as soon
    /// as it exceeds `limit`.
    static func nestingDepth(of data: Data, limit: Int = maximumDepth) -> Int? {
        var depth = 0
        var deepest = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                if depth > limit { return nil }
                deepest = max(deepest, depth)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
            default:
                break
            }
        }
        return deepest
    }

    /// The decoded value, or `nil` when `data` is not JSON or is nested deeper
    /// than `maximumDepth`.
    static func decode(_ data: Data) -> JSONValue? {
        guard let depth = nestingDepth(of: data) else { return nil }
        if depth <= inlineDepth {
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        }
        let result = DecodingResult()
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.value = try? JSONDecoder().decode(JSONValue.self, from: data)
            finished.signal()
        }
        thread.stackSize = decodingStackSize
        thread.start()
        finished.wait()
        return result.value
    }

    /// Written by the decoding thread before it signals, read by the waiting
    /// caller after the signal.
    private final class DecodingResult: @unchecked Sendable {
        var value: JSONValue?
    }
}
