import Foundation
import ToolCore

/// Builds the CQL sent to the v1 search endpoint.
enum ConfluenceCQL {
    static let maximumLength = 4_000
    static let maximumSpaceKeyLength = 255

    /// `query` (free text) and `cql` are mutually exclusive; `spaceKey`
    /// optionally restricts either to one space.
    static func resolve(query: String?, cql: String?, spaceKey: String?) throws -> String {
        let query = query?.nilIfBlank
        let cql = cql?.nilIfBlank
        let expression: String
        switch (query, cql) {
        case (nil, nil):
            throw ConfluenceToolsError.invalidArgument(
                "Pass query (free text) or cql (a CQL expression) to confluence.search."
            )
        case (.some, .some):
            throw ConfluenceToolsError.invalidArgument("Pass either query or cql, not both.")
        case let (.some(query), nil):
            expression = try textSearch(query)
        case let (nil, .some(cql)):
            expression = try validated(cql)
        }
        guard let spaceKey = spaceKey?.nilIfBlank else { return expression }
        return scoped(expression, toSpace: try validatedSpaceKey(spaceKey))
    }

    /// Free text is searched in the title, body, and labels of pages. It is
    /// always sent as a quoted CQL string literal, so it cannot add clauses.
    static func textSearch(_ query: String) throws -> String {
        let literal = stringLiteral(query)
        guard literal.count > 2 else {
            throw ConfluenceToolsError.invalidArgument("query must contain text to search for.")
        }
        let expression = "type = page AND text ~ \(literal)"
        guard expression.count <= maximumLength else {
            throw ConfluenceToolsError.invalidArgument("query is too long (maximum \(maximumLength) characters).")
        }
        return expression
    }

    /// A CQL string literal: control characters become spaces, and the
    /// backslash and the double quote are escaped.
    static func stringLiteral(_ value: String) -> String {
        var escaped = ""
        for scalar in value.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            switch scalar {
            case "\\":
                escaped += "\\\\"
            case "\"":
                escaped += "\\\""
            default:
                if scalar.properties.generalCategory == .control {
                    escaped += " "
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    static func validated(_ cql: String) throws -> String {
        let trimmed = cql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= maximumLength else {
            throw ConfluenceToolsError.invalidArgument("cql is too long (maximum \(maximumLength) characters).")
        }
        guard !trimmed.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" && $0 != "\r"
        }) else {
            throw ConfluenceToolsError.invalidArgument("cql must not contain control characters.")
        }
        return trimmed
    }

    static func validatedSpaceKey(_ spaceKey: String) throws -> String {
        let trimmed = spaceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumSpaceKeyLength,
              !trimmed.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control || $0.properties.isWhitespace
              }) else {
            throw ConfluenceToolsError.invalidArgument(
                "spaceKey must be a Confluence space key without spaces, for example DOCS (see confluence.spaces)."
            )
        }
        return trimmed
    }

    /// `space = "KEY" AND (<conditions>) [ORDER BY …]`. A trailing `ORDER BY`
    /// clause stays outside the parentheses, where CQL requires it.
    static func scoped(_ expression: String, toSpace spaceKey: String) -> String {
        let (conditions, ordering) = splitOrdering(expression)
        let space = "space = \(stringLiteral(spaceKey))"
        var result = conditions.isEmpty ? space : "\(space) AND (\(conditions))"
        if let ordering {
            result += " \(ordering)"
        }
        return result
    }

    /// Splits a CQL expression at its top-level `ORDER BY`, ignoring the words
    /// inside quoted strings and parentheses.
    static func splitOrdering(_ expression: String) -> (conditions: String, ordering: String?) {
        let characters = Array(expression)
        var quote: Character?
        var depth = 0
        var index = 0
        var orderingStart: Int?
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == "\\" {
                    index += 2
                    continue
                }
                if character == open {
                    quote = nil
                }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth = max(0, depth - 1)
            } else if depth == 0, isOrderBy(characters, at: index) {
                orderingStart = index
                break
            }
            index += 1
        }
        guard let orderingStart else {
            return (expression.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        let conditions = String(characters[..<orderingStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        let ordering = String(characters[orderingStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (conditions, ordering)
    }

    private static func isOrderBy(_ characters: [Character], at index: Int) -> Bool {
        func isBoundary(_ position: Int) -> Bool {
            guard position >= 0, position < characters.count else { return true }
            return characters[position].isWhitespace || characters[position] == ")" || characters[position] == "("
        }
        func matches(_ word: String, at position: Int) -> Bool {
            let end = position + word.count
            guard end <= characters.count else { return false }
            return String(characters[position..<end]).lowercased() == word
        }
        guard isBoundary(index - 1), matches("order", at: index) else { return false }
        var next = index + 5
        guard next < characters.count, characters[next].isWhitespace else { return false }
        while next < characters.count, characters[next].isWhitespace {
            next += 1
        }
        return matches("by", at: next) && isBoundary(next + 2)
    }
}
