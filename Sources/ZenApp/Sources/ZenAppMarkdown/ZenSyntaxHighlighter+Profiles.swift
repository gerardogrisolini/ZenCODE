//
//  ZenSyntaxHighlighter+Profiles.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Languages of `ZenSyntaxHighlighter`. The fence aliases and the grammars
//  are the shared `CodeLanguage` and `SyntaxGrammar`, the ones the terminal
//  renderer uses.
//

import Foundation
import ZenCODECore

extension ZenSyntaxHighlighter {
    /// Fence names mapped to the canonical language names, as in the terminal UI.
    public static func normalizedLanguage(_ language: String?) -> String? {
        CodeLanguage.canonicalName(language)
    }

    /// Whether `language` has a dedicated grammar (rather than the generic
    /// strings-numbers-comments fallback).
    public static func supportsLanguage(_ language: String?) -> Bool {
        guard let language = normalizedLanguage(language) else {
            return false
        }
        return SyntaxGrammar.dedicated(for: language) != nil
    }
}
