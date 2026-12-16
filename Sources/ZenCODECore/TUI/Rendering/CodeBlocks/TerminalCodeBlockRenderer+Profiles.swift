//
//  TerminalCodeBlockRenderer+Profiles.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 28/05/26.
//

import ZenCODERuntime

extension TerminalCodeBlockRenderer {
    /// The grammar of a canonical language; a language without one of its own
    /// is highlighted with the generic keyword profile.
    static func grammar(for language: String?) -> SyntaxGrammar {
        SyntaxGrammar(language: language, fallback: .genericWithKeywords)
    }
}
