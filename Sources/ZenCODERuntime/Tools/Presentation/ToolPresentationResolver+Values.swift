//
//  ToolPresentationResolver+Values.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension ToolPresentationResolver {
    static func itemCount(_ value: JSONValue) -> Int {
        switch value {
        case let .array(values):
            return values.count
        case let .object(object):
            return object.count
        case let .string(string):
            return string.isEmpty ? 0 : logicalLineCount(string)
        case .null:
            return 0
        case .number, .bool:
            return 1
        }
    }

    static func isEmptyCollection(_ value: JSONValue) -> Bool {
        switch value {
        case let .array(values):
            return values.isEmpty
        case let .object(object):
            return object.isEmpty
        default:
            return false
        }
    }

    static func languageHint(_ rawValue: String) -> String? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let pathExtension = URL(fileURLWithPath: value).pathExtension.lowercased()
        let candidate = pathExtension.isEmpty ? value.lowercased() : pathExtension
        switch candidate {
        case "swift": return "swift"
        case "py", "python": return "python"
        case "js", "javascript", "mjs", "cjs": return "javascript"
        case "ts", "typescript": return "typescript"
        case "json", "jsonl": return "json"
        case "sh", "bash", "zsh", "shell": return "shell"
        case "md", "markdown": return "markdown"
        case "yaml", "yml": return "yaml"
        case "xml": return "xml"
        case "html", "htm": return "html"
        case "css": return "css"
        case "c", "h": return "c"
        case "cc", "cpp", "cxx", "hpp": return "cpp"
        case "m": return "objective-c"
        case "mm": return "objective-cpp"
        case "java": return "java"
        case "kt", "kotlin": return "kotlin"
        case "go": return "go"
        case "rs", "rust": return "rust"
        case "rb", "ruby": return "ruby"
        case "php": return "php"
        case "sql": return "sql"
        case "diff", "patch": return "diff"
        case "txt", "text": return "text"
        default: return candidate
        }
    }

    static func nonBlank(_ value: String?) -> String? {
        guard let value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}
