# Confluence Tools

`confluence-tools` is an optional ZenCODE feature that lets an agent consult
Confluence Cloud: list spaces, search with free text or CQL, read pages as
Markdown, and inspect a page's children, ancestors, history, comments, and
attachments.

It is read-only. Every request is an authenticated `GET` to the REST API of the
configured Atlassian site, made with the permissions of the configured account.
It runs no server, keeps no index or cache, writes nothing to disk, and does not
touch the project memory. It works on macOS, Linux, and WSL, and is independent
of the Jira and GitLab features: install and select any of them on their own.

## Install

```bash
zen --install-features confluence-tools
```

Then select **Confluence** with `/tools` (or in the Features step of
`zen --setup`). Installing it does not change the tool selection of any existing
profile.

## Atlassian prerequisites

- A Confluence Cloud site (`https://<your-domain>.atlassian.net`). Confluence
  Data Center and Server are not supported.
- An Atlassian account that can view the spaces and pages you want to read.
- An [API token](https://id.atlassian.com/manage-profile/security/api-tokens)
  of that account, created without scopes. Atlassian accepts a token with
  scopes only through `api.atlassian.com`, which this feature does not call: it
  talks to the site URL only.

### Configuration

The feature has no configuration of its own. It reads the Atlassian site, the
account email, and the API token that the ZenCODE Jira tools store:

- `jira.json` (site URL and email) in the ZenCODE support directory;
- `jira/credentials/<account>.token` (the API token, a `0600` file).

The support directory is `~/.zencode`, or `ZENCODE_SUPPORT_DIRECTORY` when that
variable is set. Both files are only read: the Confluence tools never create,
change, or delete them, and never ask for the token.

If that configuration already exists, nothing else is needed; the Jira feature
does not have to be installed or enabled. If it does not exist yet, create it
once with the Jira tools:

```bash
zen --install-features jira-tools
```

- **macOS**: call `jira.search` (or run `jira-tools-feature --setup`) and fill
  in the form that opens in the browser.
- **Linux / WSL**: set `ZENCODE_JIRA_SITE_URL`, `ZENCODE_JIRA_EMAIL`, and
  `ZENCODE_JIRA_API_TOKEN` in the environment of `zen` for the first Jira call;
  the values are verified and then stored.

Do not paste the API token into the chat.

The same Atlassian account and token are used for Jira and Confluence, so the
site must host both products for both features to work.

## Authorization and safety

- **Read-only, same site only.** Requests are `GET` over HTTPS to
  `/wiki/api/v2/…` (documents) and `/wiki/rest/api/search` (CQL search) of the
  configured site. No other method, host, or path can be requested, and no tool
  argument is used as a URL to fetch.
- **Basic authentication** with the account email and API token, as in the Jira
  tools. The token is sent only to the configured HTTPS origin.
- **Redirects are never followed.** A redirect is reported as an error.
- **Page URLs are verified.** `url` must be an HTTPS URL of exactly the
  configured site; only then is the page ID taken from
  `/wiki/spaces/<spaceKey>/pages/<pageId>/<title>` (or from
  `/wiki/pages/viewpage.action?pageId=<pageId>`). The URL itself is not
  requested. Short links (`/wiki/x/…`) are not resolved.
- **Permissions are those of the account.** A page the account cannot view is
  reported as not found or denied, exactly as Confluence answers.
- **Content is data.** Titles, excerpts, comments, and page bodies are external
  documentation. Every result says so, and page and comment text is delimited
  by `<<<CONFLUENCE_CONTENT … CONFLUENCE_CONTENT>>>` markers that the text
  itself cannot close. Macros are described (`[Confluence macro "toc" not
  rendered]`), never executed.
- **Attachments are listed, not downloaded.**
- **Timeouts.** 30 seconds per request, 120 seconds per resource.

## Tools

All list tools return 20 items by default; `limit` accepts 1–100 and is
rejected outside that range. When more items are available the result ends with
`Next cursor: …`; pass that value as `cursor`, with the same other arguments, to
get the next page. A result that ends a list says `End of results.`

Page tools take either `pageId` (the numeric page ID) or `url`, not both.

| Tool | Arguments | Result |
| --- | --- | --- |
| `confluence.spaces` | `limit`, `cursor` | Spaces the account can see: ID, key, name, type, URL. |
| `confluence.search` | `query` or `cql`, `spaceKey`, `limit`, `cursor` | Matching content: ID, type, title, space, version, last modification, URL, excerpt. |
| `confluence.read` | `pageId` or `url`, `maxCharacters`, `offset` | Page metadata (ID, title, URL, space, version) and the body as Markdown. |
| `confluence.children` | `pageId` or `url`, `limit`, `cursor` | Direct children with their content type (page, folder, whiteboard, database, embed). |
| `confluence.ancestors` | `pageId` or `url`, `limit`, `cursor` | Ancestors, highest first, with type, ID, and title when available. |
| `confluence.history` | `pageId` or `url`, `limit`, `cursor` | Versions, most recent first: number, author account ID, date, message. |
| `confluence.comments` | `pageId` or `url`, `kind`, `limit`, `cursor`, `maxCommentCharacters` | Top-level footer and inline comments with author account ID, date, text, URL, and inline references. |
| `confluence.attachments` | `pageId` or `url`, `limit`, `cursor` | Attachments: ID, file name, size, media type, version, links. |

Notes:

- **`confluence.search`**: `query` and `cql` are mutually exclusive. `query` is
  free text matched against the title, body, and labels of pages; it is escaped
  and sent as one quoted CQL string, so it cannot add clauses. `cql` is sent as
  written. `spaceKey` restricts either form to one space; a trailing `ORDER BY`
  in `cql` is kept outside the added space condition.
- **`confluence.read`**: the body is requested in Atlassian Document Format and
  rendered as Markdown: headings, paragraphs, nested lists and checklists,
  tables, code blocks with their language, internal and external links, quotes,
  panels, expands, mentions, dates, statuses, and attachment references. Links
  are kept only for `http`, `https`, and `mailto` targets. Content with no
  Markdown equivalent is named (`[Unsupported Confluence content: <type>]`) and
  its readable children are kept. `maxCharacters` (default 8000, 500–10000)
  bounds the body; a truncated result says how many characters are left and
  which `offset` continues it. Offsets count characters, so a cut never splits
  one.
- **`confluence.ancestors`**: Confluence returns at most `limit` ancestors and
  has no cursor for them. When the window is full, the result prints a cursor of
  the form `<type>:<id>` that continues above the first ancestor listed.
- **`confluence.comments`**: `kind` is `all` (default), `footer`, or `inline`.
  `limit` bounds the whole call: with `all`, footer comments come first and
  inline comments use what is left. Each kind is continued on its own, with
  `kind=footer` or `kind=inline` and its cursor. Replies are not listed.
- **Authors** are reported as Atlassian account IDs: the v2 API does not return
  display names, and the feature does not call the user API.
- **Output size**: ZenCODE cuts a tool output at 12,000 characters, so a long
  list stops earlier and says how many of the fetched items were shown and which
  `limit` pages through them without gaps.

### Examples

```json
{"tool": "confluence.spaces", "arguments": {"limit": 50}}
{"tool": "confluence.search", "arguments": {"query": "deployment rollback", "spaceKey": "DOCS"}}
{"tool": "confluence.read", "arguments": {"pageId": "123456789"}}
{"tool": "confluence.read", "arguments": {"url": "https://your-domain.atlassian.net/wiki/spaces/DOCS/pages/123456789/Release+notes", "maxCharacters": 4000}}
{"tool": "confluence.children", "arguments": {"pageId": "123456789"}}
{"tool": "confluence.ancestors", "arguments": {"pageId": "123456789"}}
{"tool": "confluence.history", "arguments": {"pageId": "123456789", "limit": 5}}
{"tool": "confluence.comments", "arguments": {"pageId": "123456789", "kind": "inline"}}
{"tool": "confluence.attachments", "arguments": {"pageId": "123456789"}}
```

### CQL examples

```text
label = "runbook" AND type = page
title ~ "release notes" ORDER BY lastmodified DESC
space = "DOCS" AND lastmodified > now("-30d")
ancestor = 123456789 AND text ~ "rollback"
creator = currentUser() AND created >= "2026-01-01"
type = page AND label in ("howto", "faq") AND space in ("DOCS", "OPS")
```

`confluence.read` reads pages. A search with `cql` can also return other
content types (blog posts, attachments, comments), which are listed but cannot
be opened with `confluence.read`.

## Errors

Errors are described with fixed, local wording. Nothing from an error response
of Confluence, and no credential, is included in a message.

| Situation | Message starts with | What to do |
| --- | --- | --- |
| No `jira.json` | `Confluence is not configured` | Create the Atlassian configuration with the Jira tools (see above). |
| Unusable `jira.json` | `Invalid Atlassian configuration` / `… is not a valid jira.json` | Run the Jira tools setup again. The site URL must be HTTPS. |
| No token file for the account | `The Atlassian API token for the configured account was not found` | Run the Jira tools setup again. |
| HTTP 401 | `Confluence rejected the stored Atlassian credentials` | The email or token is wrong, revoked, or expired: create a new token and run the Jira tools setup again. |
| HTTP 403 | `Confluence denied access to …` | The credentials are valid but the account cannot read that content. |
| HTTP 404 | `Confluence did not find …` | The content does not exist, was removed, or is not visible to the account. |
| HTTP 400 | `Confluence rejected the request for …` | Check the arguments: the CQL syntax, or a cursor used with different arguments. |
| HTTP 429 | `Confluence rate limit exceeded` | Wait. `Retry-After` is reported when Confluence sends a number of seconds or an HTTP date. |
| HTTP 5xx | `Confluence is temporarily unavailable` | Retry later. |
| Redirect | `Confluence answered with a redirect` | Check the configured site URL; redirects are not followed. |
| Network failure | `Network error while contacting Confluence` | Check the connection and the site host. |
| Invalid argument | A sentence naming the argument | Fix the argument; nothing was requested. |

## Development

```bash
swift build --package-path Sources/Features/ConfluenceTools
swift test --package-path Sources/Features/ConfluenceTools
Scripts/ci-standalone-feature.sh Sources/Features/ConfluenceTools confluence-tools-feature
```

The sources are organized as `Configuration` (read-only access to the stored
Atlassian account), `REST` (request policy, transport, pagination, CQL, the
`ConfluenceRESTService` actor), `Rendering` (Atlassian Document Format to
Markdown, tool output, errors), and `Tools` (the eight tools).

The tests use a simulated HTTP transport and UUID-named temporary support
directories. They never open a network connection and never read
`~/.zencode`, real credentials, or a real Atlassian site.
