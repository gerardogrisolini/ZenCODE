//
//  ZenDotSeparator.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 01/01/27.
//
//  The dot between two pieces of information on one line, as the app draws it.
//

import Foundation
import ZenCODECore

/// The dot the app draws between pieces of information (`Code  ·  Swift`): the
/// terminal's ` · ` with one more space on each side, since a space of the
/// app's proportional font is narrow.
///
/// It is only for what the app draws in its own font. The text of a message,
/// what macOS draws (tooltips, alerts), and what leaves the app keep ` · `.
public enum ZenDotSeparator {
    /// The separator.
    public static let text = " \(StatusLine.separator) "

    /// `line`, a text shared with the terminal, with its separators as wide as
    /// ``text``. Only for a line not widened yet: it would add spaces again.
    public static func widened(_ line: String) -> String {
        line.replacingOccurrences(of: StatusLine.separator, with: text)
    }
}
