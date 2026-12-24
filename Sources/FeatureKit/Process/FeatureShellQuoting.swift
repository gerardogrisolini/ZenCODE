import Foundation

/// The quoting of the command lines a user reads before approving them, the
/// same for the host and for the features that describe an operation in a
/// ``FeatureToolPreflight``.
public enum FeatureShellQuoting {
    private static let safeCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-"
    )

    /// `argument` as one shell word: unchanged when it has only characters
    /// without a meaning for the shell, otherwise in single quotes, so that
    /// whitespace, quotes, and metacharacters cannot blur where it ends.
    public static func quoted(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        if argument.unicodeScalars.allSatisfy(safeCharacters.contains) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
