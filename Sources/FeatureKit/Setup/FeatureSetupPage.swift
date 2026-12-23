import Foundation

/// HTML shell shared by the local setup pages of the features.
public enum FeatureSetupPage {
    /// Wraps `body` (already HTML) in the page shell. `extraCSS` is appended to
    /// the shared style sheet.
    public static func render(
        title: String,
        body: String,
        cardWidth: Int = 420,
        accent: String = "#2563eb",
        accentHover: String = "#1d4ed8",
        extraCSS: String = ""
    ) -> String {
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
            width: 100%; max-width: \(cardWidth)px;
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
            background: \(accent); color: #fff; cursor: pointer;
          }
          button:hover { background: \(accentHover); }
          .error {
            background: rgba(220,38,38,0.12); color: #dc2626;
            border-radius: 8px; padding: 10px 12px; font-size: 13px; margin: 0 0 12px;
          }
          a { color: \(accent); }
        \(extraCSS)</style>
        </head>
        <body>
        <div class="card">
        \(body)
        </div>
        </body>
        </html>
        """
    }

    public static func errorBanner(_ message: String?) -> String {
        message.map { "<p class=\"error\">\(escape($0))</p>" } ?? ""
    }

    /// The page of a completed setup.
    public static func success(title: String, heading: String, detail: String) -> String {
        render(
            title: title,
            body: """
            <h1>\(escape(heading))</h1>
            <p class="subtitle">\(escape(detail))</p>
            <p>You can close this tab and return to ZenCODE.</p>
            """
        )
    }

    /// The page of a request outside the setup flow, named by `flow`.
    public static func notFound(flow: String) -> String {
        render(
            title: "Not Found",
            body: """
            <h1>Not found</h1>
            <p>This page does not belong to the \(escape(flow)) flow.</p>
            """
        )
    }

    public static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
