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
    /// whitespace, quotes, and metacharacters cannot blur where it ends. With a
    /// character that is not seen, or that changes how the rest is seen, it is in
    /// `$'…'` with that character spelled out: no two arguments look the same.
    public static func quoted(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        if argument.unicodeScalars.allSatisfy(safeCharacters.contains) {
            return argument
        }
        guard argument.unicodeScalars.contains(where: isInvisible) else {
            return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        var quoted = "$'"
        for scalar in argument.unicodeScalars {
            switch scalar {
            case "\n": quoted += "\\n"
            case "\r": quoted += "\\r"
            case "\t": quoted += "\\t"
            case "\\", "'": quoted += "\\" + String(scalar)
            case _ where isInvisible(scalar): quoted += "\\u" + hexadecimal(scalar)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }

    /// A control character, a line or paragraph separator, or a bidirectional
    /// control.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: scalar.properties.isBidiControl
        }
    }

    /// Four digits: every invisible scalar is in the first plane.
    private static func hexadecimal(_ scalar: Unicode.Scalar) -> String {
        let digits = String(scalar.value, radix: 16)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }
}
