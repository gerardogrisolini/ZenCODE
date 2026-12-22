//
//  SystemPromptBuilder+Standalone.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension SystemPromptBuilder {
    static var standaloneLanguageSection: String {
        responseLanguageSection()
    }

    static var standaloneTurnClosingInstruction: String {
        "Once the requested work is complete and no tool call is needed, stop."
    }

    private static func normalized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func joined(_ sections: [String?]) -> String {
        sections
            .compactMap { section in
                guard let section else {
                    return nil
                }

                let normalizedSection = normalized(section)
                return normalizedSection.isEmpty ? nil : normalizedSection
            }
            .joined(separator: "\n\n")
    }
}
