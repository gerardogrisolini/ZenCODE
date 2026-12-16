//
//  TextSafety.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation

/// The characters of an untrusted text that a row of the terminal or of the
/// macOS app must not carry through, whatever else the row does with the text.
///
/// Only the predicate is shared: what a front end does with such a character
/// (a space, a picture, a removal) and how it treats line feeds, tabs, and
/// whitespace runs differs by surface and stays with each caller.
public enum TextSafety {
    /// Whether `scalar` is a control character, a bidirectional control, or a
    /// join control: the scalars that can steer a terminal or reorder and
    /// join what a reader sees.
    static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.controlCharacters.contains(scalar)
            || scalar.properties.isBidiControl
            || scalar.properties.isJoinControl
    }

    /// Whether any scalar of `character` is unsafe (``isUnsafe(_:)``). A join
    /// control extends the character before it, so that whole character
    /// counts.
    public static func hasUnsafeScalar(_ character: Character) -> Bool {
        character.unicodeScalars.contains { isUnsafe($0) }
    }
}
