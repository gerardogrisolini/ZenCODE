//
//  FigmaLoginPage.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  HTML pages of the local Figma sign-in flow.
//

import FeatureKit
import Foundation

enum FigmaLoginPage {
    /// Figma account settings, where personal access tokens are generated.
    static let tokenSettingsURL = "https://www.figma.com/settings"
    static let requiredScopes = ["current_user:read", "file_content:read"]
    static let optionalScopes = ["file_metadata:read", "file_variables:read"]

    static func form(reason: FigmaLoginReason, error: String?, formToken: String) -> String {
        let escape = FeatureSetupPage.escape
        let required = requiredScopes.map { "<code>\(escape($0))</code>" }.joined(separator: ", ")
        let optional = optionalScopes.map { "<code>\(escape($0))</code>" }.joined(separator: ", ")
        return FeatureSetupPage.render(
            title: "Sign in to Figma",
            body: """
            <h1>Sign in to Figma</h1>
            <p class="subtitle">\(escape(reason.message))</p>
            \(FeatureSetupPage.errorBanner(error))
            <ol>
              <li>Open <a href="\(tokenSettingsURL)" target="_blank" rel="noopener noreferrer">Figma settings</a>, tab <strong>Security</strong>, section <strong>Personal access tokens</strong>, and click <strong>Generate new token</strong>.</li>
              <li>Grant at least \(required) (\(optional) are optional; variables need an Enterprise plan).</li>
              <li>Paste the token below. ZenCODE verifies it with Figma and keeps it in its private login store.</li>
            </ol>
            <form method="POST" action="/">
              <input type="hidden" name="state" value="\(escape(formToken))">
              <label for="token">Figma access token</label>
              <input id="token" name="token" type="password" placeholder="figd_…" autocomplete="off" spellcheck="false" required autofocus>
              <button type="submit">Sign in</button>
            </form>
            """,
            cardWidth: 460,
            accent: "#0d99ff",
            accentHover: "#0b85de",
            extraCSS: """
              ol { padding-left: 20px; font-size: 14px; line-height: 1.5; }
              li { margin-bottom: 8px; }
              code { font-size: 12px; }

            """
        )
    }
}
