import Foundation

/// Name-based identity of a project, shared by the host's per-project stores and
/// by the features that keep per-project data.
///
/// The key is `<stem>-<first 24 hex of SHA256(name)>`: a readable,
/// filesystem-safe stem of the project name plus a digest of the exact name. The
/// caller supplies the SHA-256, so this module needs no crypto dependency.
public enum FeatureProjectKey {
    public static let hashLength = 24
    private static let maximumStemLength = 64

    /// The project name: the last component of the standardized path, trimmed
    /// and in precomposed (NFC) form, compared case-sensitively. A path
    /// without a usable last component (the filesystem root) is its own name.
    public static func projectName(for workspaceRootURL: URL) -> String {
        let standardized = workspaceRootURL.standardizedFileURL
        let component = standardized.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        guard !component.isEmpty, component != "/" else {
            return standardized.path.precomposedStringWithCanonicalMapping
        }
        return component
    }

    public static func key(forProjectName name: String, sha256Hex: (Data) -> String) -> String {
        "\(stem(for: name))-\(sha256Hex(Data(name.utf8)).prefix(hashLength))"
    }

    /// Readable part of the key: letters, digits, `-`, `_` and `.` are kept,
    /// any other run of characters becomes `_`.
    private static func stem(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        var output = String.UnicodeScalarView()
        var lastWasSeparator = false
        for scalar in name.unicodeScalars {
            let isAllowed = allowed.contains(scalar)
            if isAllowed || !lastWasSeparator { output.append(isAllowed ? scalar : "_") }
            lastWasSeparator = !isAllowed
        }
        let trimmed = String(output.prefix(maximumStemLength)).trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        return trimmed.isEmpty ? "project" : trimmed
    }
}
