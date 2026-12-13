import Foundation
import ToolCore

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    /// A non-blank string, or an integral number rendered without a fraction.
    /// Confluence returns identifiers as strings in v2 and sometimes as numbers
    /// in older payloads.
    var identifierText: String? {
        switch self {
        case let .string(value):
            return value.nilIfBlank
        case let .number(value):
            guard value.isFinite, value == value.rounded(), abs(value) < 9e15 else { return nil }
            return String(Int64(value))
        default:
            return nil
        }
    }

    /// A non-blank string value.
    var text: String? {
        stringValue?.nilIfBlank
    }
}

/// A tool argument that models send either as a JSON number or as a numeric
/// string. Anything else is kept as `invalid` so the tool can report which
/// argument is wrong instead of failing with a generic decoding error.
enum ConfluenceFlexibleInteger: Decodable, Sendable, Equatable {
    case value(Int)
    case invalid(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let integer = try? container.decode(Int.self) {
            self = .value(integer)
        } else if let double = try? container.decode(Double.self) {
            if double.isFinite, double == double.rounded(), let integer = Int(exactly: double) {
                self = .value(integer)
            } else {
                self = .invalid(String(double))
            }
        } else if let string = try? container.decode(String.self) {
            if let integer = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
                self = .value(integer)
            } else {
                self = .invalid(string)
            }
        } else if let bool = try? container.decode(Bool.self) {
            self = .invalid(bool ? "true" : "false")
        } else {
            self = .invalid("a non-numeric value")
        }
    }
}

/// A tool argument that is a string, or an integral number written without
/// quotes (page identifiers are numeric, so models often send them unquoted).
struct ConfluenceFlexibleString: Decodable, Sendable, Equatable {
    let value: String

    init(_ value: String) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let integer = try? container.decode(Int64.self) {
            value = String(integer)
        } else if let unsigned = try? container.decode(UInt64.self) {
            value = String(unsigned)
        } else {
            value = "\u{0}"
        }
    }
}
