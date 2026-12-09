import Foundation

/// Renders the HTML pages served by the local GitLab browser setup flow.
enum GitLabSetupPage {
    static func form(context: GitLabSetupPageContext, url: String, error: String?, formToken: String) -> String {
        let errorBanner = error.map { message in
            "<p class=\"error\">\(escape(message))</p>"
        } ?? ""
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
              <div>Project: <strong>\(escape(context.projectName))</strong></div>
              <div class="path">\(escape(context.workingDirectory))</div>
              <div class="note">The instance URL and the token are saved for this project only \
              (key <code>\(escape(context.projectKey))</code>). Other projects keep their own login.</div>
            </div>
            \(errorBanner)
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

    static func success(accountName: String, instanceURL: String, context: GitLabSetupPageContext) -> String {
        page(
            title: "GitLab Connected",
            body: """
            <h1>GitLab connected</h1>
            <p class="subtitle">Signed in as \(escape(accountName)) on \(escape(instanceURL)).</p>
            <p>This login is bound to the project <strong>\(escape(context.projectName))</strong> only.</p>
            <p>You can close this tab and return to ZenCODE.</p>
            """
        )
    }

    static let notFound = page(
        title: "Not Found",
        body: """
        <h1>Not found</h1>
        <p>This page does not belong to the GitLab setup flow.</p>
        """
    )

    private static func page(title: String, body: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
          :root { color-scheme: light dark; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
            margin: 0; padding: 48px 16px;
            display: flex; justify-content: center;
          }
          .card {
            width: 100%; max-width: 460px;
            border: 1px solid rgba(128,128,128,0.25); border-radius: 12px;
            padding: 28px 28px 32px;
          }
          h1 { font-size: 22px; margin: 0 0 8px; }
          .subtitle { margin: 0 0 16px; opacity: 0.75; }
          .project {
            border: 1px solid rgba(128,128,128,0.25); border-radius: 8px;
            padding: 10px 12px; font-size: 13px; margin: 0 0 12px;
          }
          .project .path { font-family: ui-monospace, Menlo, monospace; font-size: 12px; opacity: 0.75; word-break: break-all; margin-top: 2px; }
          .project .note { font-size: 12px; opacity: 0.75; margin-top: 6px; }
          code { font-family: ui-monospace, Menlo, monospace; font-size: 0.95em; word-break: break-all; }
          label { display: block; font-size: 13px; font-weight: 600; margin: 16px 0 6px; }
          input {
            width: 100%; box-sizing: border-box; padding: 10px 12px;
            border: 1px solid rgba(128,128,128,0.4); border-radius: 8px; font-size: 14px;
            background: transparent; color: inherit;
          }
          .hint { font-size: 12px; opacity: 0.75; margin: 8px 0 0; }
          button {
            margin-top: 24px; width: 100%; padding: 12px;
            border: 0; border-radius: 8px; font-size: 15px; font-weight: 600;
            background: #2563eb; color: #fff; cursor: pointer;
          }
          button:hover { background: #1d4ed8; }
          .error {
            background: rgba(220,38,38,0.12); color: #dc2626;
            border-radius: 8px; padding: 10px 12px; font-size: 13px; margin: 0 0 12px;
          }
          a { color: #2563eb; }
        </style>
        </head>
        <body>
        <div class="card">
        \(body)
        </div>
        </body>
        </html>
        """
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
