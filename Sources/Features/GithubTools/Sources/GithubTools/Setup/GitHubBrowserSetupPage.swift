import Foundation

/// Renders the HTML pages served by the local GitHub browser setup flow.
enum GitHubSetupPage {
    private static let tokenURL = "https://github.com/settings/personal-access-tokens"
    private static let classicTokenURL = "https://github.com/settings/tokens"

    static func form(reason: GitHubAuthenticationReason, error: String?, formToken: String) -> String {
        let errorBanner = error.map { message in
            "<p class=\"error\">\(escape(message))</p>"
        } ?? ""

        return page(
            title: "Connect GitHub",
            body: """
            <h1>Connect GitHub</h1>
            <p class="subtitle">\(escape(reason.message))</p>
            \(errorBanner)
            <form method="POST" action="/">
              <input type="hidden" name="state" value="\(escape(formToken))">
              <label for="token">GitHub personal access token</label>
              <input id="token" name="token" type="password" placeholder="Paste your token" autocomplete="off" required autofocus>
              <p class="hint">Create a <a href="\(tokenURL)" target="_blank" rel="noopener">fine-grained token</a> \
              (repository permissions: Contents, Pull requests, Issues, Actions, Workflows as needed) or a \
              <a href="\(classicTokenURL)" target="_blank" rel="noopener">classic token</a> with the <code>repo</code> \
              and <code>workflow</code> scopes, then paste it here. The token is stored locally with owner-only \
              permissions and is never shown to the model.</p>

              <button type="submit">Connect</button>
            </form>
            """
        )
    }

    static func success(accountName: String) -> String {
        page(
            title: "GitHub Connected",
            body: """
            <h1>GitHub connected</h1>
            <p class="subtitle">Signed in as \(escape(accountName)).</p>
            <p>You can close this tab and return to ZenCODE.</p>
            """
        )
    }

    static let notFound = page(
        title: "Not Found",
        body: """
        <h1>Not found</h1>
        <p>This page does not belong to the GitHub setup flow.</p>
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
            width: 100%; max-width: 420px;
            border: 1px solid rgba(128,128,128,0.25); border-radius: 12px;
            padding: 28px 28px 32px;
          }
          h1 { font-size: 22px; margin: 0 0 8px; }
          .subtitle { margin: 0 0 20px; opacity: 0.75; }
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

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
