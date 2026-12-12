//
//  VoiceLanguage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The language of Telegram voice-message transcription. It is not a
//  separate setting: it follows the response language chosen in
//  `zen --setup`, else the system language, else English.
//

import Foundation

package enum VoiceLanguage {
    /// The response language, else the system language, else English, as a
    /// lowercased code such as `it`.
    static func resolvedCode(
        responseLanguage: String?,
        systemLanguage: String?
    ) -> String {
        for candidate in [responseLanguage, systemLanguage] {
            if let code = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !code.isEmpty {
                return code
            }
        }
        return "en"
    }

    /// `resolvedCode` for the saved settings and the current system language.
    package static func resolvedCode(manifest: AgentSettingsManifest?) -> String {
        resolvedCode(
            responseLanguage: manifest?.responseLanguage,
            systemLanguage: ResponseLanguageResolver.systemLanguageCode()
        )
    }
}
