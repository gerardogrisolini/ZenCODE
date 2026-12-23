import FeatureKit
import Foundation

/// Renders the HTML pages served by the local GitLab browser setup flow, which
/// binds a login to `project`.
struct GitLabSetupPage: Sendable {
    let project: GitLabProjectIdentity

    func form(url: String, error: String?, formToken: String) -> String {
        // Links for the pre-filled instance; the script below keeps them in
        // sync with the URL field. Fall back to gitlab.com when the value is
        // not a valid instance URL.
        let instance = (try? GitLabInstance.parse(url)) ?? .gitlabCom

        return page(
            title: "Connect GitLab",
            body: """
            <h1>Connect GitLab</h1>
            <p class="subtitle">Bind a GitLab login to this ZenCODE project.</p>
            <div class="project">
              <div>Project: <strong>\(escape(project.name))</strong></div>
              <div class="path">\(escape(project.workingDirectory.path))</div>
              <div class="note">The instance URL and the token are saved for this project only \
              (key <code>\(escape(project.key))</code>). Other projects keep their own login.</div>
            </div>
            \(FeatureSetupPage.errorBanner(error))
            <form method="POST" action="/">
              <input type="hidden" name="state" value="\(escape(formToken))">
              <label for="url">GitLab instance URL</label>
              <input id="url" name="url" type="url" value="\(escape(url))" placeholder="https://gitlab.example.com" \
            pattern="[Hh][Tt][Tt][Pp][Ss]://.+" autocomplete="off" spellcheck="false" required>
              <p class="hint">Use <code>https://gitlab.com</code> or the address of your company instance, including a \
              sub-path if it has one (for example <code>https://company.example/gitlab</code>). Only HTTPS is accepted.</p>
              <label for="token">Personal access token</label>
              <input id="token" name="token" type="password" placeholder="Paste your token" autocomplete="off" required autofocus>
              <p class="hint"><a id="token-link" href="\(escape(instance.tokenCreationURL))" target="_blank" \
            rel="noopener noreferrer">Create a personal access token</a> on that instance with the <code>api</code> scope \
              (or <code>read_api</code> for read-only use), then paste it here. On older GitLab versions the page is at \
              <a id="legacy-token-link" href="\(escape(instance.legacyTokenCreationURL))" target="_blank" \
            rel="noopener noreferrer"><code>/-/profile/personal_access_tokens</code></a>.</p>
              <p class="hint">If your company signs in through SSO (SAML or OIDC), the API still uses a personal access \
              token: sign in to GitLab through SSO in the browser first, then create the token.</p>
              <p class="hint">The token is validated against the instance, stored locally with owner-only permissions, \
              and never shown to the model.</p>

              <button type="submit">Connect</button>
            </form>
            <script>
            (function () {
              var field = document.getElementById('url');
              var modern = document.getElementById('token-link');
              var legacy = document.getElementById('legacy-token-link');
              function update() {
                var base = field.value.trim().replace(/\\/+$/, '');
                if (!/^https:\\/\\/[^\\s?#@]+$/i.test(base)) { return; }
                modern.href = base + '/-/user_settings/personal_access_tokens?name=ZenCODE&scopes=api';
                legacy.href = base + '/-/profile/personal_access_tokens?name=ZenCODE&scopes=api';
              }
              field.addEventListener('input', update);
              update();
            })();
            </script>
            """
        )
    }

    func success(accountName: String, instanceURL: String) -> String {
        page(
            title: "GitLab Connected",
            body: """
            <h1>GitLab connected</h1>
            <p class="subtitle">Signed in as \(escape(accountName)) on \(escape(instanceURL)).</p>
            <p>This login is bound to the project <strong>\(escape(project.name))</strong> only.</p>
            <p>You can close this tab and return to ZenCODE.</p>
            """
        )
    }

    private func page(title: String, body: String) -> String {
        FeatureSetupPage.render(title: title, body: body, cardWidth: 460, extraCSS: """
          .subtitle { margin: 0 0 16px; }
          .project {
            border: 1px solid rgba(128,128,128,0.25); border-radius: 8px;
            padding: 10px 12px; font-size: 13px; margin: 0 0 12px;
          }
          .project .path { font-family: ui-monospace, Menlo, monospace; font-size: 12px; opacity: 0.75; word-break: break-all; margin-top: 2px; }
          .project .note { font-size: 12px; opacity: 0.75; margin-top: 6px; }
          code { font-family: ui-monospace, Menlo, monospace; font-size: 0.95em; word-break: break-all; }

        """)
    }

    private func escape(_ value: String) -> String { FeatureSetupPage.escape(value) }
}
