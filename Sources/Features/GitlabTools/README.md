# gitlab-tools

ZenCODE user feature: control GitLab (gitlab.com or a self-managed instance) through the REST API v4.
Tool namespace: `gitlab.` — 32 tools. Modeled on `github-tools`; the login is **per project**.

## Project identity

The project of a call is the working directory of that call. Its key replicates the host's
`ProjectStorageKey.key(for:)`: `<stem>-<first 24 hex of SHA256(name)>`, where the name is the last
component of the standardized path, trimmed, in NFC form (`Sources/GitlabTools/Project/GitLabProjectKey.swift`).
As in the host, two folders with the same name are the same project and share one binding.

## Binding store

```
<support dir>/gitlab/projects/<project key>/      0700
    config.json                                    0600   instance URL, username, project name, working directory, date
    token                                          0600   the personal access token, nothing else
```

`<support dir>` is `~/.zencode`, or `ZENCODE_SUPPORT_DIRECTORY`. The token is never written to `config.json`.
A binding is the pair of both files: the instance URL is saved with the token, every call of the project uses
that saved URL, and a token without a valid saved URL is not a binding (it is never used; the tools report
the problem instead of falling back).

`config.json`:

```json
{
  "baseURL" : "https://gitlab.example.com",
  "projectName" : "my-project",
  "savedAt" : "2026-12-08T17:00:00Z",
  "schemaVersion" : 1,
  "username" : "anna",
  "workingDirectory" : "/Users/anna/Projects/my-project"
}
```

## Credential resolution

1. The binding of the current project (instance URL + token). Remote and environment cannot change the instance.
2. Environment: `ZENCODE_GITLAB_URL` (default `https://gitlab.com`) with `ZENCODE_GITLAB_TOKEN` or `GITLAB_TOKEN`.
3. Nothing: public, read-only calls on `ZENCODE_GITLAB_URL` or gitlab.com.

There is no `git credential fill` fallback. The token is sent (`Authorization: Bearer`) only to
`https://<host>[:port]<sub-path>/api/…` of the resolved instance; redirects elsewhere never carry it.

## Login

`gitlab.setup` — `action`: `configure` (default), `status`, `clear`.

- macOS: `configure` opens a loopback page with the instance URL and the personal access token. The URL is
  pre-filled from the `url` argument, else the host of the `origin` remote, else `https://gitlab.com`. The page
  names the project the login will be bound to and links to `<base>/-/user_settings/personal_access_tokens?name=ZenCODE&scopes=api`
  (older GitLab: `<base>/-/profile/personal_access_tokens`). With company SSO (SAML/OIDC) the API still needs a
  personal access token.
- URL rules: `https` only; trailing slash removed; sub-paths kept (`https://company.example/gitlab`);
  credentials, query, and fragment refused.
- Validation: `GET <base>/api/v4/user`, then scopes and expiry from `GET /personal_access_tokens/self` when
  available. Nothing is saved unless validation succeeds, and only for the current project.
- Linux: `configure` validates `ZENCODE_GITLAB_URL` + `ZENCODE_GITLAB_TOKEN`/`GITLAB_TOKEN` and binds them to the
  current project. The `url` argument is not used on this path.
- `clear` removes the binding of the current project only.

## Confirmation gate

The 16 mutating tools, and `gitlab.api` with any method other than GET (`POST /graphql` included), require
`confirm=true`; without it they refuse before any network access. This is a cooperative, feature-level
barrier (the model is told to ask the user first), not the host's permission gate.

## Limits

- TLS verification is never disabled and cannot be. An instance with a corporate CA works only when that CA
  is in the system trust store (macOS keychain; on Linux the CA bundle used by Foundation/libcurl).
- Only HTTPS instances.
- Same-named project folders share one binding (host project identity).
- `gitlab.mrMerge autoMerge=true` sends `merge_when_pipeline_succeeds`.
- `gitlab.jobArtifacts` lists artifacts; it does not download them.
- Built and tested on macOS only. The Linux path (`FoundationNetworking`, no browser page) is written for
  Linux but has been neither built nor run there.

## Tests

`swift test` — Swift Testing, no network, temporary UUID directories, never the real `~/.zencode`.
