import Foundation

/// Makes text of external origin (titles, excerpts, messages of a version)
/// safe to show on one result line: bounded and without control characters.
enum ConfluenceDiagnostics {
    /// Collapses whitespace and control characters into single spaces and cuts
    /// the result at `limit` characters (never inside a character).
    static func singleLine(_ text: String, limit: Int) -> String {
        var result = ""
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            let isSeparator = scalar.properties.isWhitespace
                || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .lineSeparator
                || scalar.properties.generalCategory == .paragraphSeparator
            if isSeparator {
                // Zero-width joiners keep emoji sequences intact.
                if scalar.value == 0x200D {
                    result.unicodeScalars.append(scalar)
                    continue
                }
                pendingSpace = !result.isEmpty
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.unicodeScalars.append(scalar)
            }
        }
        guard limit >= 0, result.count > limit else { return result }
        return String(result.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
