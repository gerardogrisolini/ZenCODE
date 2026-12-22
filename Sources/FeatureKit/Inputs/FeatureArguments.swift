import Foundation
import ToolCore

/// A missing or malformed tool argument.
public enum FeatureArgumentError: LocalizedError, Sendable, Equatable {
    case missing(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case let .missing(name): return "Missing required argument: \(name)."
        case let .invalid(message): return "Invalid argument: \(message)"
        }
    }
}

/// Loosely typed tool arguments: accepts camelCase or snake_case keys and
/// numbers or booleans passed as strings.
public struct FeatureArguments: Decodable, Sendable {
    public let values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) {
        self.values = values
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.values = (try? container.decode([String: JSONValue].self)) ?? [:]
    }

    private static func snakeCase(_ key: String) -> String {
        key.reduce(into: "") { result, character in
            result += character.isUppercase ? "_" + character.lowercased() : String(character)
        }
    }

    public func value(_ key: String) -> JSONValue? {
        let found = values[key] ?? values[Self.snakeCase(key)]
        if case .null? = found { return nil }
        return found
    }

    /// Trimmed, non-empty string.
    public func string(_ key: String) -> String? { value(key)?.flexibleStringValue?.nilIfBlank }
    /// String kept as is, empty included (to clear a field).
    public func text(_ key: String) -> String? { value(key)?.stringValue }
    public func int(_ key: String) -> Int? { value(key)?.intValue }
    public func double(_ key: String) -> Double? { value(key)?.doubleValue }
    public func bool(_ key: String) -> Bool? { value(key)?.flexibleBoolValue }

    /// An array of strings, or a comma-separated string.
    public func strings(_ key: String) -> [String]? {
        guard let value = value(key) else { return nil }
        if let array = value.arrayValue {
            return array.compactMap { $0.flexibleStringValue?.nilIfBlank }
        }
        return value.stringValue?.split(separator: ",").compactMap { String($0).nilIfBlank }
    }

    public func requireString(_ key: String) throws -> String {
        guard let value = string(key) else { throw FeatureArgumentError.missing(key) }
        return value
    }

    public func requirePositiveInt(_ key: String) throws -> Int {
        guard let value = int(key) else { throw FeatureArgumentError.missing(key) }
        guard value > 0 else { throw FeatureArgumentError.invalid("\(key) must be a positive integer.") }
        return value
    }

    /// One of `allowed`, compared after changing the case of the argument.
    public func choice(_ key: String, _ allowed: [String], lowercase: Bool = true) throws -> String? {
        guard let raw = string(key) else { return nil }
        let value = lowercase ? raw.lowercased() : raw.uppercased()
        guard allowed.contains(value) else {
            throw FeatureArgumentError.invalid("\(key) must be one of: \(allowed.joined(separator: ", ")).")
        }
        return value
    }

    /// `limit`, 1-100 with 30 as default, and the 1-based `page`.
    public var limit: Int { FeatureText.clamp(int("limit"), default: 30, in: 1...100) }
    public var page: Int { max(int("page") ?? 1, 1) }
    public var pageQuery: [(name: String, value: String)] {
        [("per_page", String(limit)), ("page", String(page))]
    }
}
