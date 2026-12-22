import Foundation

/// Rendering density requested by a presentation consumer. The definition is
/// terminal-independent; consumers remain responsible for layout and styling.
public nonisolated enum ToolPresentationMode: String, Codable, Hashable, Sendable {
    case compact
    case expanded
}

/// High-level intent of a tool call. This is presentation metadata only and
/// must never be used as an authorization or mutation-safety signal.
public nonisolated enum ToolPresentationKind: String, Codable, Hashable, Sendable {
    case read
    case search
    case create
    case edit
    case delete
    case move
    case execute
    case inspect
    case communicate
    case manage
    case other
}

/// Selects the payload from which a semantic presentation value is resolved.
public nonisolated enum ToolPresentationValueSource: String, Codable, Hashable, Sendable {
    /// The complete argument object, optionally narrowed by `keyPaths`.
    case arguments
    case resultOutput
    case resultSummary
    case toolName
    case literal
    /// A value assembled from other declarative value definitions.
    case composite
}

public nonisolated enum ToolPresentationValueSelection: String, Codable, Hashable, Sendable {
    /// Uses the first key path that resolves to a value.
    case first
    /// Collects and flattens values from every matching key path.
    case collect
    /// Selects the first matching `itemKeyPaths` value for each element in the
    /// first array resolved by `keyPaths`.
    case perItemFirst
}

public nonisolated enum ToolPresentationValueComposition: String, Codable, Hashable, Sendable {
    case firstAvailable
    case joined
    case collected
}

/// Describes a data-level transformation. It does not imply terminal layout,
/// truncation, coloring, or sanitization.
public nonisolated enum ToolPresentationValueFormat: String, Codable, Hashable, Sendable {
    case automatic
    case text
    case path
    case command
    case url
    case json
    case stringList
    case firstLine
    case lineCount
    case itemCount
    case languageHint
    /// Extracts normalized file paths from an apply-patch/unified-diff payload.
    case patchPaths
}
