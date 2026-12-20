//
//  ZenCODESetupRunner+ResponseLanguage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/07/26.
//

import Foundation
import ZenCODERuntime

extension ZenCODESetupRunner {
    /// Prompts for the natural-language response language, defaulting to the
    /// currently configured language or — when none is set — the operating
    /// system language. Does not require a configured provider/model.
    ///
    /// Quick setup (`usesSystemLanguageWithoutAsking`) does not ask when no
    /// language is saved yet and the system language is one of the offered
    /// ones: it uses that one and says so. Otherwise it asks as usual.
    /// `systemLanguageCode`, `write` and `choose` replace the system and the
    /// terminal in tests.
    static func configureResponseLanguage(
        existingManifest manifest: AgentSettingsManifest?,
        usesSystemLanguageWithoutAsking: Bool = false,
        systemLanguageCode systemCode: String? = ResponseLanguageResolver.systemLanguageCode(),
        write: (String) -> Void = { AgentOutput.standardError.writeString($0) },
        choose: (String, [TerminalCheckboxMenuItem<Int>], Int) throws -> Int = {
            try promptMenuChoice(title: $0, items: $1, selected: $2)
        }
    ) throws -> AgentSettingsManifest {
        let languages = ResponseLanguageResolver.selectableLanguages
        if usesSystemLanguageWithoutAsking,
           manifest?.responseLanguage == nil,
           let language = languages.first(where: { $0.code == systemCode }) {
            write(quickSetupLanguageNotice(language.displayName))
            return manifestByUpdatingResponseLanguage(manifest, responseLanguage: language.code)
        }
        let defaultCode = manifest?.responseLanguage ?? systemCode
        let defaultIndex = defaultCode
            .flatMap { code in languages.firstIndex { $0.code == code } }
            ?? 0

        let items = languages.enumerated().map { index, language in
            TerminalCheckboxMenuItem(
                value: index,
                title: language.displayName,
                detail: language.code == systemCode ? "system" : nil
            )
        }
        let selectedIndex = try choose("Response language", items, defaultIndex)
        return manifestByUpdatingResponseLanguage(
            manifest,
            responseLanguage: languages[selectedIndex].code
        )
    }

    static func manifestByUpdatingResponseLanguage(
        _ manifest: AgentSettingsManifest?,
        responseLanguage: String?
    ) -> AgentSettingsManifest {
        AgentSettingsManifest(
            version: manifest?.version ?? AgentSettingsManifest.currentVersion,
            providers: manifest?.providers ?? [],
            models: manifest?.models ?? [],
            selectedModelID: manifest?.selectedModelID,
            selectedThinkingSelection: manifest?.selectedThinkingSelection,
            telegram: manifest?.telegram,
            voice: manifest?.voice,
            remoteAPIKeysByProviderID: manifest?.remoteAPIKeysByProviderID ?? [:],
            localExecAllowedCommands: manifest?.localExecAllowedCommands ?? [],
            chatGPTSubscriptionCredentials: manifest?.chatGPTSubscriptionCredentials,
            anthropicSubscriptionCredentials: manifest?.anthropicSubscriptionCredentials,
            subscriptionAccounts: manifest?.subscriptionAccounts,
            responseLanguage: responseLanguage,
            memoryEmbedding: manifest?.memoryEmbedding,
            usageStatisticsEnabled: manifest?.usageStatisticsEnabled ?? false,
            diagnosticLogLevel: manifest?.diagnosticLogLevel
        )
    }

    static func responseLanguageSetupDetail(
        _ manifest: AgentSettingsManifest?
    ) -> String {
        guard let code = manifest?.responseLanguage else {
            return "system default"
        }
        if let name = ResponseLanguageResolver.displayName(forCode: code) {
            return name
        }
        return code
    }
}
