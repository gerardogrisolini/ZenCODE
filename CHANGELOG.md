# Changelog

All notable changes to ZenCODE are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Release tags follow the strict `vX.Y.Z` contract described in
[Docs/release.md](Docs/release.md) and must match `ZenPackageMetadata.version`.

## [Unreleased]

### Breaking

- **`git-tools` only reads.** `git.add`, `git.restore`, `git.commit`,
  `git.push`, `git.fetch`, `git.pull`, `git.stash`, `git.switch`, `git.branch`,
  `git.remote`, `git.lsFiles`, and `git.grep` are removed. `git.status`,
  `git.diff`, `git.log`, `git.show`, and `git.blame` remain. Run the other Git
  commands with `local.exec`: an **Always** given to `git` there covers every Git
  command, `git push` included. The recommended `Developer`, `Builder`, and
  `Tester` profiles no longer have `git-tools`; the profiles you already saved do
  not change. **Update the installed feature with `zen --setup`:** until then the
  earlier copy keeps serving every tool.

### Security

- Per `local.exec`, un’autorizzazione **Always** per eseguibile non copre più
  i comandi in cui la shell può rivalutare come espressione aritmetica il
  valore di una variabile o l’output di un altro comando. In questi casi
  **Always** vale per il comando esatto, anche per i contatori dei cicli.
- Se non trova un token nell’archivio o nelle variabili d’ambiente,
  `github-tools` esegue `git credential fill` dalla radice del filesystem,
  senza ereditare le variabili `GIT_*` e usando solo directory assolute del
  `PATH`. Il repository non sceglie più l’helper. Restano disponibili gli
  helper Git di sistema e dell’utente nelle posizioni standard. Per aggiornare
  la feature installata, usa `zen --setup` con la versione corretta.
- The `git.*` tools, which run outside the sandbox and without consent, no
  longer start the programs that the configuration or the files of a repository
  choose: file system monitor, hooks (also those defined in the configuration),
  external diff, diff drivers, text conversions, signature verification,
  filters, git-lfs extensions, the fetches of a partial clone, and programs
  found through an empty or relative entry of `PATH`. A command in the sandbox
  can write `.git/config`, so a read could run such a program outside it. As a
  result, the filters of a repository are not applied, even when you have a
  filter of the same name, so a file they cover can show as modified; a
  repository that defines git-lfs extensions also turns the `lfs` filter off.
  External diffs and text conversions are not used, yours included. Changes in
  the working tree of a submodule are not reported, and a partial clone
  downloads nothing, so a call that needs a missing object fails. Your own
  filters, such as git-lfs, still apply. Filters and configured hooks are read
  from the configuration before each call, so this does not stop a process that
  rewrites it during the call. Update the installed feature with `zen --setup`.
  The git commands ZenCODE runs by itself have the same protection: the status
  bar of the terminal and of the app, the summary of changed files, and the check
  of memory notes. They do not run when the git configuration cannot be read.
  The summary of changed files leaves out a file covered by a filter of the
  repository that was clean when the turn began, and a file of `HEAD` whose
  content a partial clone has not downloaded, so what a shell command, a
  sub-agent, or an MCP tool does to them is not listed and `/undo` does not
  restore them. `FeatureKit` adds `FeatureReadOnlyGit`.
- The socket of a session link, and on macOS the files of a run that cron
  started, are now in the support directory (`~/.zencode/links` and
  `~/.zencode/cron`) instead of the temporary directory. A command in the sandbox
  could replace them there, and so answer the consent requests of the guided
  session, or start a job in your login session.
- The GitHub and GitLab tools that change remote state, and `github.api` and
  `gitlab.api` with a method other than GET, now ask for your approval before
  they run, like `git.push`. Until now `confirm=true`, which the model sets
  itself, was enough. **Update your installed features with `zen --setup`:** one
  that is not updated still runs these calls without asking. A tool of a feature
  of your own declared with `mutating: true` asks too, once you rebuild it.
- `/cron add` now refuses a folder whose path contains a line break. Such a path
  would have added lines to your crontab.
- A `zen` installed with the `curl` installer no longer looks for its sources in
  the temporary checkout it was built in. A command in the sandbox could put a
  package there, and installing a feature would have compiled it.
- **Always** for a shell command no longer covers files that the shell writes. A
  command with a redirection to a file, such as `echo x >> notes.txt`, now needs
  its own approval, for that exact text. Without one it runs in the sandbox.
  `/dev/null` and `2>&1` do not count.
- ZenCODE now asks for your approval before `debug.start` attaches to a process,
  runs a custom adapter, or passes options that run another program, and before
  the `macos.*` tools send mail or messages, or delete events, reminders,
  contacts, notes, or mail. Until now `confirm=true`, which the model sets
  itself, was enough. Update your installed features with `zen --setup`. For
  these `macos.*` actions the assistant no longer asks in the chat first: the
  request of ZenCODE is the only one. An existing Assistant profile keeps its
  old instructions, and so asks twice, until you choose **Use recommended
  instructions** for it in `zen --setup` > Agents.
- Read-only agents now ask for your permission before `sessions.open`,
  `sessions.send`, `sessions.message`, and `sessions.answer`. Before, they could
  make another session do what they are not allowed to do.
- Terminal chat: control characters in the model's text, including ones written
  as Markdown entities, no longer reach your terminal. Only `http` and `https`
  links are clickable.

### Added

- **`/live`: talk with GPT-Live about your session.** On a Mac with a ChatGPT
  subscription, in the terminal and in the app, GPT-Live hears you, answers by
  voice, and can see the shared screen, while the session's model (of any
  provider, but not a live one) keeps doing the work in the chat. What you ask
  for by voice goes to the session, also to a turn that is running; consents are
  still given on screen only. The microphone, the recent chat, what the session
  writes during the call, and the shared screen are sent to OpenAI.
  **Install the `GPT Live` feature** with `zen --setup` > Features. It uses a
  route that is not a public API, which OpenAI can change or refuse. See
  [Docs/live.md](Docs/live.md). For host apps, the requests add
  `ChatSpokenRequest`, `ChatSpokenRequestOutcome`,
  `ChatTurnRequest.spokenRequest`, `VoiceModeSessionHost.voiceModeSubmit(_:)`,
  `ChatSessionObserver.spokenRequestWasNotRead(_:outcome:)`, on
  `ChatSessionController` `submitSpokenRequest(_:enqueue:)`,
  `spokenRequestRefusal()`, `spokenRequestWasRefused(_:reason:)`, and
  `spokenRequestLineDidEnd(_:)`, and
  `deliverSharedChatMessage(_:instruction:to:rootSessionID:messageID:)` with
  `takeBackSharedChatMessage(id:rootSessionID:)` (see
  [Docs/embedding.md](Docs/embedding.md#live-calls)).
- `git.diff` and `git.show` take `stat` to return only the per-file summary.
- `git.log` takes `file` to list the history of one file or folder. Its `path`
  argument now means that file or folder, no longer the repository directory,
  which is `workingDirectory`.
- The **Features** row in the main menu of `zen --setup` also counts the
  installed features that have an update, for example
  `12 enabled, 13 available, 2 to update`. Before, you saw them only by opening
  the section.

### Changed

- The recommended `Planner` profile now answers a request to change a plan with
  the whole updated plan (in a sequence, with each changed `Piano N/M` section in
  full), never only the changed points or a reference to the previous version. A
  profile you already saved is updated with `zen --setup` and
  `Use recommended instructions`.
- **macOS app:** the status bar has the size of the conversation, 14 points
  instead of 13, as in the terminal. The composer's key hint above it stays at 12.
  The gauge of the context window is twice as wide and three times as high.
- **macOS app:** Full Access (⌃G) applies only to the session in which you turn it
  on, as the terminal's Ctrl+G does. Before, it applied to every session, also to
  those opened later and to the one Telegram drives. Now a session opened later,
  also by another session, starts in the default mode.

### Fixed

- Linux: the programs that ZenCODE and its features start no longer inherit
  SIGTERM, SIGINT, SIGHUP, and most other signals as blocked. With SIGTERM
  blocked, a timeout or a cancellation had no effect until the later SIGKILL,
  and `kill` inside a command could leave its processes running. Update your
  installed features with `zen --setup`.
- Linux: Ctrl+C, SIGTERM, and SIGHUP keep working after the first command or
  menu. The terminal chat and `zen --setup` then discarded them, and the
  programs started afterwards inherited them as ignored. The menus of
  `zen --setup` also keep following the size of the window. A signal already
  ignored at launch, as SIGHUP under `nohup`, stays ignored.
- Ending `zen --setup` with Ctrl+C, SIGTERM, or SIGHUP while a menu is open no
  longer leaves the terminal on the alternate screen.
- `/plan save` saves the latest complete version of the plan in the conversation.
  With an active plan it saved that plan again and ignored the revisions written
  after it; without one it took the last reply, even a comment, a single
  `Piano N/M` section, or a plan after an introduction, with the change request as
  goal. A revision now replaces the saved copy and keeps its id and goal, a
  different plan is saved beside it, replies that are not a complete plan are
  reported, and an approved plan that is not completed stays active. Headings in
  bold are recognized as plan headings.
- Linux: setup downloads the speech recognition model of Telegram voice messages
  again. The Parakeet TDT 0.6B v3 archive was replaced upstream (from 487,211,443
  to 488,140,948 bytes), so the pinned size and SHA-256 no longer matched and the
  download was refused. To complete the installation, run `zen --setup` >
  Telegram remote control > Download voice-message files.
- Claude no longer stops halfway through a task and reports `Done.` after a
  response with only reasoning: ZenCODE asks it to continue, up to three times.
  When a turn ends without an answer, the terminal and Telegram now say why:
  a refusal (also after partial text, whose tool calls are not run), the output
  limit, a full context window, or a turn the model closed without an answer. A
  sub-agent whose request is refused now fails with that reason.
- `zen --setup` no longer stops with `Subscription catalog HTTP 401` when ChatGPT
  rejects a saved sign-in before its local expiry. Setup opens the ChatGPT login in
  the browser once and loads the model list again. A second rejection, or
  credentials supplied by the environment, still fails with that error, without a
  new login.

## [13.0.0] - 2027-01-01

### Breaking

- **The local DS4 runtime is removed, with no migration.** `zen` no longer runs a
  DS4 model in its own process. **Before you update, remove by hand from
  `settings.json` the DS4 provider (`"id": "ds4"`) and its models
  (`"providerID": "ds4"`):** otherwise the whole file can no longer be read. Also
  delete the `.ds4kv` files in the session folders
  (`~/.zencode/sessions/<project key>/`), which `zen` would otherwise read whole
  when it lists the sessions, and the `~/.zencode/ds4` folder. The `tok/s` counter
  of the status bar, in the terminal and in the macOS app, and the preview of a
  tool call while the model writes it are gone too, since only DS4 fed them.
  **Embedders:** the public Swift APIs that served DS4 and these two features are
  removed.
- **A command of `local.exec` that you did not approve now runs in a sandbox of
  the operating system, without asking you.** Before, it asked for your consent.
  The same holds for its background jobs.
  - In the sandbox a command reads what your user can read and has no network. It
    writes only in the session's workspace, the Git directory it uses, the
    temporary directories, and the caches of the build tools. So **it can change
    or delete anything in the workspace with nobody asked.**
  - This holds also with nobody to answer, as in `zen -p` and scheduled prompts,
    where such a command was refused, and in ACP editors, which get no request for
    it.
  - A command that you approved, also with an **Always** that you saved in an
    earlier version, and every command in Full access run outside the sandbox, as
    before.
  - What needs the network, such as `git fetch` and `npm install`, or writes
    elsewhere, such as `brew install`, fails in the sandbox, and so do
    `swift build` and `xcodebuild` on macOS. The model can then ask you to run the
    command outside of it.
  - Where the sandbox cannot be used, a command that is not approved asks for
    your consent, as before. Linux needs version 6.2 or later with Landlock
    enabled, unprivileged user and network namespaces, and an arm64 or x86_64
    processor; on macOS `zen` must not run already in another sandbox.

  To keep the consent request for every command that is not approved, without the
  sandbox, set `"commandSandboxEnabled": false` in `settings.json`. Feature tools,
  local MCP servers, and `zen` or the app itself stay outside the sandbox, and it
  is not a boundary against a hostile command. See "Command Sandbox" in
  `Docs/zen.md` for the writable paths and the limits.

### Added

- `local.exec` takes `unsandboxed: true`, with which the model asks to run a
  command outside the sandbox. When a command fails in the sandbox, its output
  tells the model so.
- **Embedders:** `CommandSandboxHelper`. A program that uses `local.exec` has the
  sandbox only if it calls `CommandSandboxHelper.runIfRequested()` first in its
  `main`; without the call nothing changes. With the sandbox, the authorization
  handler is first asked whether a command is already approved
  (`AgentToolAuthorizationContext.preapprovalCheck`, an
  `AgentToolPreapprovalCheck`), and an approval of a handler that does not answer
  this check, also an automatic one, runs the command outside the sandbox.
  `AgentSettingsManifest.commandSandboxEnabled` is the setting, and
  `DirectExecJobRuntime.startBackgroundJob` never confines its job. See "Command
  Sandbox" in `Docs/embedding.md`.
- `/stats bindings` says whether the capability of each model binding is too high
  or too low, from the sub-agent results the coordinator accepted or rejected
  when closing them with `agent.close`, with or without a task. The judgments are
  recorded only while **Usage statistics** is on, in the monthly files, with no
  task text; no binding is changed for you.
- API keys and sign-ins are no longer saved in plain text in `settings.json`
  where the system can keep them: in the login keychain on macOS, and in
  `settings.json.secrets`, encrypted with `systemd-creds --user`, on Linux and
  WSL with systemd 256 or later. They move there by themselves at the first
  start. A store that does not take them yet leaves them in the file, with a
  warning, and `zen` tries again at every start and save; once moved, they never
  go back to the file. Older Linux systems, such as Ubuntu 24.04, keep them in
  plain text as before, and `zen --doctor` says so. **Backups made with Export
  backup are still not encrypted and hold your tokens in plain text: protect
  them.** Limits:
  - on Linux, another program that runs as your user can decrypt the file;
  - on a Mac over SSH the keychain is locked: run `security unlock-keychain`;
  - after you move or rename the support directory on a Mac the secrets are not
    found: put it back, or export a backup first and import it afterwards;
  - on Linux, a missing system key, or a change of Secure Boot with a TPM2 chip
    and systemd 256 or 257, can make the file unreadable: `zen --setup` says how
    to recover, and offers to start over;
  - a backup exported by an earlier `zen` after the move does not hold the API
    keys and sign-ins.

  See "Saved API Keys and Sign-ins" in `Docs/zen.md`.
- In the results of tools, and in the output of the background processes that
  ACP clients show, the saved API keys, sign-ins, and Telegram bot token, and
  the keys and tokens that ZenCODE takes from environment variables, are
  replaced with `[redacted by ZenCODE]`, so that they do not reach the model or
  the saved sessions. A command written to hide a value, for example by printing
  it in parts or in hexadecimal, gets around this filter.
- **macOS:** `Scripts/install.sh` signs `zen` with a certificate that it creates
  in your login keychain, so that the Keychain and the privacy permissions
  recognize every update. At each installation macOS asks to use its key: choose
  **Allow**, not **Always Allow**. The certificate is used again only when your
  user cannot write the installed `zen` or its folder. Over SSH, in CI, without
  an answer, or when your user can write the installation folder, for example a
  `/usr/local/bin` that Homebrew made yours, `zen` is signed ad hoc, and macOS
  may ask again for permissions after each update. See "Code Signing on macOS"
  in `Docs/zen.md`.
- **Embedders:** `AgentSettingsManifestStore.prepareSecrets(operatorIsPresent:warningSink:)`
  and `AgentSettingsSecretsError`. A host that uses the saved settings calls it
  before it reads them. See "Saved API Keys and Sign-ins" in `Docs/embedding.md`.
- **macOS app:** **Remove Project…**, in the context menu of a project's header
  in the sidebar, removes a project. It takes the folder out of
  `<support>/projects` and never deletes the folder, its saved sessions, or its
  memory. The agents and subscription accounts chosen for the project stay when
  `<support>/projects` lists another folder with the same name, also one that
  does not exist now, or when its `project.json` cannot be read. Otherwise they
  are forgotten, also in the terminal and for any other folder of that name that
  the app does not list. See "Projects" in `Docs/app.md`.
- **Terminal:** the agent can open other sessions, each in a new tab of your
  terminal, and guide them while you keep using any of them. Select the
  **Sessions** tool group in `/tools` or in an agent profile; it is off by
  default, except in the recommended `Assistant` profile. When the work it sent
  ends, or a session asks it something, the agent starts a turn by itself, which
  uses tokens also when you are away. Only you
  approve permissions and folder access; with voice on, the agent also says
  aloud when a session waits for you there. What the agent reads in the other
  sessions goes to the provider of its model. It works in Terminal.app, iTerm2,
  tmux, WezTerm, and kitty. Your chat reader (`Ctrl+Y`) also shows the shared
  chats of those sessions, whole, and in them the agent reads and writes for
  you. It closes one of them, with its tab, when you ask for it, after the work
  ahead of it, and when your chat ends while sessions it opened are still open,
  it asks whether to close them too; nothing is saved either way. See "Sessions
  in Other Tabs" in `Docs/zen.md`.
- **macOS app:** a session with the **Sessions** tool group can open the other
  sessions of the window and guide them, as in the terminal, also those already
  open. When the work it sent ends, or a session asks it something, the agent
  starts a turn by itself, which uses tokens also when you are away. Only you
  approve consents; with voice on, the agent also says aloud when a session waits
  for you. With a live model you guide them by voice: live voice stays on that
  session while you look at the others. The sidebar marks the guided sessions and
  where live voice listens. What the agent reads in the other sessions goes to
  the provider of its model. The guide's chat panel also shows the shared chats
  of the sessions it guides, whole, and in them it reads and writes for you. It
  closes one of them when you ask for it, after the work ahead of it. Your
  `/exit` in a session that opened sessions which are still open asks whether to
  close them too; nothing is saved either way. See "Sessions That Guide Others"
  in `Docs/app.md`.
- **Telegram:** while Telegram drives a session that guides others, in the
  terminal or in the macOS app, the turns that tell of those sessions start in
  the chat. For the work the agent sent, the chat also asks what only you decide
  there: tool permissions, the folder access that a new session asks for, and
  the **Open tasks from previous sessions** menu, each naming its session. Reply
  `/allow`, `/always`, or `/deny`, or tap the menu: the first answer counts, in
  the chat or in the session. A permission without a reply within 10 minutes is
  denied. What the chat cannot ask, such as files to attach, you still decide in
  its session. See "Sessions in Other Tabs" in `Docs/zen.md`.
- The `Tasks` section shows a completion percentage for each task and one for
  the whole graph: in the terminal, in Telegram, in the `/tasks` text over ACP,
  and in the macOS app's card. Everywhere they are badges, one after each task
  and one next to the graph's state in the header (`[ACTIVE · 28%]`), and in the
  terminal the badges and the glyphs of the tasks have the color of their
  status. An agent reports the progress of a running task with `percentComplete`
  in `tasks.update`: a number, or a numeric string that may end in `%`, rounded
  to an integer from 0 to 100. Another value is refused, while a checkpoint that
  holds a value that is not an integer still opens. Only a completed task counts
  100.
- **macOS:** the agent can draw on your screen with `macos.draw`, to point at
  what it is talking about: arrows, lines, rectangles, ellipses, paths, and short
  text labels. The drawing is a transparent overlay that takes no clicks or keys,
  and it asks no approval. It stays until the screen changes (a window is opened,
  closed, moved, resized, or brought to the front, or the displays change) or
  until it is cleared, and it ends with the session; a change inside a window,
  such as scrolling, does not remove it. A duration, after which it disappears by
  itself, is optional. The tool is part of the `macos-tools` feature, so it is
  for macOS only.
- **Embedders:** `TaskRecord` and `TaskUpdate` have `percentComplete`, and
  `TaskRecord` also `percentCompleteRange` and `clampedPercentComplete(_:)`.
  `TaskPresentation` has `completionPercent(of:)`, `overallPercent(of:)`, and
  `role(for:)` for a `TaskGraphState`, and `XTermPalette` has `thinkingAccent`
  and `thinkingCode`.
  `ProjectAgentSelectionStore.withExclusiveLock(supportDirectoryURL:operation:)`
  runs a change of a project's files under the lock its `save` takes.
  `ChatSessionRuntimeFactory.makeSessionRunner` and `ChatSlotDescriptor` take a
  `sessionToolHost`; a slot with one runs on a dedicated runner built with it.
  With a `SessionToolHost`, the app runs the `sessions.*` tools of the
  `sessions` tool group (`TerminalToolSelectionCatalog.sessionsKey`), which ask
  no consent and which delegated agents do not have. `SessionToolHost` also
  takes a `surface` and the `instructions` for the system prompt.
  `SessionToolAnswer`, `SessionToolPrompt`, `SessionToolReply`,
  `SessionToolSurface`, `SessionToolTargets`, `SessionToolFacts`, and
  `SessionToolText` hold what such a host shares, and `SessionToolWatch`,
  `SessionToolNews`, `SessionToolEvent`, `SessionToolNotices`, and
  `SessionToolNoticeText` tell what is news of a session it guides.
  `ChatSessionController` has `offersSessionTools`, and its `awaitsReply()` is
  public. For the shared chats of guided sessions, `SessionToolNews` reports
  each message as a `SessionToolChatMessage`, and `SharedChatReadingBuffer`
  gains `append(_:guidedRoute:isReaderVisible:)`,
  `route(for:participantMap:timeZone:)`, `roomMessages`, and
  `keepOnlyGuidedMessages()`. See "Session Tools" in `Docs/embedding.md`.
- **Embedders:** for a guide that Telegram drives, `ChatSessionHost` has
  `addGuidedRequest(_:of:named:in:answer:)`, `removeGuidedRequest(_:in:)`,
  `removeGuidedRequests(of:in:)`, `removeGuidedRequests(in:)`,
  `setNoticeSource(_:in:)`, and `noticesAreReady(in:)`, with
  `SessionToolNoticeSource`, `SessionToolUserRequest`
  (`SessionToolEvent.userRequest`), and `SessionToolUserAnswer`.
  `ChatChoiceItem` is `Codable`. The Telegram channel now asks a menu that comes
  while another waits after it, instead of answering `nil`. See "Session Tools"
  in `Docs/embedding.md`.
- **Live voice:** two new settings of each live model, in `zen --setup` >
  Providers and models: the seconds of silence before the answer (0.2 to 10;
  not for xAI) and the minutes without speech after which live voice pauses
  itself (5 by default, 0 never). See "Voice and settings" in `Docs/voice.md`.

### Changed

- **Breaking:** where the system has a secret store, `settings.json` no longer
  holds API keys or sign-ins. It stays at version 15, with a new
  `secretsGeneration` key. An earlier `zen`, or another program that reads the
  file, finds none: if you go back to an earlier version, enter the keys and sign
  in again.
- Scheduled prompts run `zen` itself. On macOS a `zen` that cron started, for a
  scheduled prompt, `--telegram`, `--acp`, or a chat that reads a pipe, moves
  into your login session, so **you must be logged in to the Mac**, and the
  crontab of root does not work. `/cron` and `zen --setup` convert the lines that
  ran ZenCRON, changing only the program; lines that you edited, or wrote outside
  the ZenCODE block, stay as they are. macOS asks for the privacy permissions
  once more, for `zen`: grant Full Disk Access, if you need it, to `zen`.
  `/cron add` no longer needs anything to be built first.
- **macOS app:** `zen --ui` signs `ZenCODE.app` with the certificate of `zen`,
  so it keeps its permissions from one build to the next. macOS asks to use the
  key (choose **Allow**), and may ask for the keychain password the first time the
  app reads your saved keys.
- Scheduled prompt mail sent through Mail.app comes from **ZenCODE**. Update both
  `zen` and `macos-tools` (`zen --setup` > **Features**, Update installed).
  `macos.mail` has a new `from_name` argument for the display name of the sender.
- **Breaking:** the `Assistant` behaves like every other agent. `agent.create`
  delegates by profile name in every session, with `profile`, `model`,
  `taskID`, `prompt`, `name`, and `workingDirectory`. The Assistant reads the
  roster of its project and the task graph and collaboration policies, sees the
  `tasks.*` tools, uses `/goal`, `/plan`, and `/review`, appears in the rosters,
  and can be delegated to like any profile associated with the project. The
  `generic` role has no runtime effect. Every sub-agent is a child of the root
  session, which always owns its task graph.
- **Breaking:** the memory of the `Assistant` is the memory of its working
  directory, no longer one global graph, with the same author rule, automatic
  learning, verification, and annotations as for every profile. A
  `<support>/memory/global/` folder made by an earlier version is no longer
  read, and is not migrated or deleted: **Clean memory** lists it as `global`,
  where you can clean or delete it, and **Rebuild memory embeddings** skips it.
  The recommended instructions of the Assistant no longer mention a global
  memory or a delegated coordinator. An installed `Assistant` keeps its old
  instructions until you choose `zen --setup` > **Agents** >
  `Use recommended instructions`.
- The recommended `Assistant` gets project work done in other sessions. It has
  the **Sessions** tool group (`sessions`, now in
  `AgentProfileStore.genericToolNames`): in the terminal chat and in the macOS
  app it opens a session in the project and passes the work on to it. It uses
  sub-agents only for in-depth research and for quick, read-only checks in its
  working directory; without the `sessions.*` tools it delegates to them what is
  in that directory. Its recommended instructions also have it ask for an
  explicit yes before it changes something in a macOS app, not only before it
  sends or deletes. An installed `Assistant` does not change by itself: in
  `zen --setup` > **Agents**, edit it, add **Sessions** to its tools, and choose
  `Use recommended instructions`, which replaces only the instructions. See
  "Assistant" in `Docs/agents.md`.
- **macOS app:** the app is all in Nunito instead of the system fonts: the
  conversation with its code, diffs, and tool output, the composer, the status
  bar, the sidebars, the popovers, and the dialogs. The fonts are included in the
  app, with their license (SIL Open Font License 1.1). The characters are a
  little further apart than the font has them, except in the text you type.
  Nothing is monospaced any more, so code and output in columns no longer line up
  as in a terminal; the line numbers and the markers of a diff still do. What
  macOS draws, such as the menus and the alerts, keeps its own font.
- **macOS app:** the conversation has one text size, 14 points, for everything it
  shows: prompts, answers with their headings, code, tool calls, cards, labels,
  and the composer. The text of the reasoning, the command or file of a tool
  call, and its details have 13; the `Thinking` title and the name of the tool do
  not, and both are bold. The sidebars, the popovers, and the dialogs use the
  same size, with 13 points for their secondary lines. The status bar has 13, and
  the composer's key hint above it 12. The line numbers of code and diffs are two
  points smaller than the code beside them. What macOS draws keeps its own size.
- **macOS app:** the dots that separate pieces of information have one more space
  on each side: in the status bar, the composer's key hint, the chat reader, the
  sidebars, the cards, the headers of code blocks, the choice popovers, and the
  consent sheet.
- The status bar, in the terminal and in the macOS app, shows the context window
  with a space around the slash: `0.0k / 1.0m`.
- **macOS app:** on a dark background the primary text is a light gray, as in the
  terminal, no longer pure white.
- **macOS app:** the reasoning in a `Thinking` block has the muted colors of the
  terminal for inline code, headings, links, and code blocks, instead of one
  gray, and is no longer in italics, here and in the sub-agent card.
- **macOS app:** the preview of a closed `Thinking` block is as far from its title
  as the command or file of a tool call is from the name of the tool, and the
  two titles start at the same point.
- **macOS app:** a task in the `Tasks` card no longer repeats its open
  dependencies after `waits for`: `depends on` already lists them.
- **macOS app:** the tasks of a session show in the sidebar on the right, no
  longer in the conversation. The **Tasks** button, now beside **Chat**, shows
  and hides it, as do **Session > Tasks** and `/tasks`, and its badge counts the
  task changes you have not seen. See "Tasks sidebar" in `Docs/app.md`.
- **macOS app:** the border of an artifact you have not opened yet is the soft
  orange of the composer's border, no longer the full accent color.
- **macOS app:** the folder icon of a project in the sidebar is orange, the
  app's accent color, no longer blue.
- **macOS app:** a session in a ZenCODE worktree is in the sidebar group of its
  repository, and its row reads `Worktree NAME`, no longer in a group of its
  own.
- In the terminal, the `Summary` of file changes and `/changes` have a rounded
  gray border, as in the macOS app, in line with the left border of the
  composer.

### Removed

- **Breaking:** ZenCRON, the program that cron ran for scheduled prompts, with
  its package `Sources/ZenCRON` and the **Scheduled prompts (ZenCRON)** section of
  `zen --setup`. **Clean support directory** deletes `bin/ZenCRON` and
  `zencron/` once no line of your crontab names ZenCRON.
- **Breaking:** the delegated coordinator. No sub-agent creates, waits for, or
  closes other sub-agents, and `agent.create` has no `coordinator` or
  `profileRole`, in its schema or in the runtime: a call that still passes one
  of them (or `profile_role`) fails with an error that points to `profile`. The
  rows of `agent.list` and `agent.get` have no `coordinator=true` or `parent=`,
  and in ACP the parent of every child session is the root session.
- **Breaking:** public Swift API. `MemoryGraphTarget`,
  `AgentCoreSessionConfiguration.memoryGraphTarget`, and
  `ChatMemoryBrowser.graphTarget` are removed. The `MemoryService` methods
  (`readEntries`, `searchEntries`, `entry`, `writeEntry`, `updateEntry`,
  `setArchived`, `deleteEntry`) and `MemoryToolContext` take
  `workspaceRootURL: URL?` instead of `target` and `graphTarget`. Nine methods
  of `DirectSubAgentRuntime` now require `rootSessionID:` (see "Fixed"):
  `listAgents`, `getAgents`, `waitForAgents`, `closeAgent(arguments:)`,
  `resolveInspectableAgents`, `resolveMessageTargetIDs`,
  `resolveWaitTargetIDs`, `resolveCloseTargetID`, and `agentID(matching:)`.
  `closeAgentAssigned(to:rootSessionID:)` also requires `graphID:`.
  Also removed:
  - `isAssistant` of `AgentProfile`, `AgentProfileStore`, and
    `ToolExecutionContext`;
  - `isDelegatedCoordinator` of `ToolExecutionContext`,
    `AgentRuntimeConfiguration` (with `withDelegatedCoordinator(_:)`), and
    `DirectSubAgentRuntime.BackendContext`;
  - `parentAgentID` and `isDelegatedCoordinator` of
    `DirectSubAgentRuntime.AgentSnapshot`, and `profileRole` and
    `isCoordinator` of `DirectSubAgentRuntime.RequestedAgentPayload`;
  - `DirectSubAgentRuntime.profileCatalogProvider`,
    `liveProfileCatalogProvider()`, `parentProfileRole`,
    `coordinatorPromptSections`, the `coordinatorSections:` argument of
    `systemPrompt`, the `actingAgentID:` argument of `waitForAgents`,
    `DirectSubAgentProfileCatalogProvider`, and
    `DirectSubAgentRuntimeError.agentProfileRoleNotAvailableForProject`;
  - `SessionTaskOrchestrator.delegatedCoordinatorSessionID(forRootSessionID:)`;
  - `SystemPromptBuilder.delegatedCoordinatorHandoffSection`, the
    `includesTaskOrchestration:` argument of `standalonePromptSections`, and the
    `selectedAgentRole:` and `selectedAgentIsAssistant:` arguments of
    `AgentStandaloneSystemPrompt.promptSections`.

### Fixed

- Terminal: a tool still running when the height of the window changes, for
  example because a tab bar appears, is no longer shown twice.
- A sub-agent whose task graph is no longer the current one now concludes its
  task attempt when it finishes, fails, is cancelled, or is closed with
  `agent.close`. Before, those steps failed and left the attempt active.
- Terminal: the `Artifacts` badge of the composer shows the whole number past
  99. It read `99+`.
- Terminal: in the `/subagent` and `/artifacts` details, tables and code blocks use
  the whole width of the panel. They left the last column empty.
- `macos.mail` refuses an attachment that it cannot read before it creates the
  message, which Mail would keep as a draft.
- `agent.list`, `agent.get`, `agent.wait`, `agent.close`, and the recipients of
  `agent.message` reach only the agents of the calling root session. Several ACP
  sessions could see, wait for, message, and close each other's agents.
- When one agent of an `agent.create` call cannot be created, none of the others
  starts to work. The first ones could already call their model or run a tool.
- `tasks.cancel` with a `graphID` closes only the agent that works on the task of
  that graph. It closed the agent of another graph of the session that has a
  task with the same id.
- **Clean memory** goes on with the other graphs you ticked when one cannot be
  opened, cleaned, or deleted, and says which one failed. It stopped there.
- A tab or a line break in a file name no longer breaks the rows of the file
  changes `Summary` and of `/changes`.
- **macOS app:** VoiceOver reads the state and the last error of a sub-agent in
  its card, no longer only its name.
- **Live voice:** a typed prompt whose answer calls a tool no longer stops live
  voice with `the session ended`, nor cuts off the answer being spoken, and the
  provider keeps the conversation. The same holds for a prompt stopped while a
  tool runs, and for one that fails because a voice answer is still running.
- **Live voice:** the first typed prompt of a session no longer stops live voice.
- Live models are now told to call a tool in the same turn in which they say what
  they are about to do. Before, they could announce an action, end the turn, and
  do it only when asked again.
- **Live voice:** `/tools` no longer switches live voice off, in the terminal and
  in the macOS app, so you no longer need `/voice on` after it. The live session
  takes the new tools, and only its connection to the provider opens again.
- **macOS app:** closing the active session while live voice runs moves live voice
  to the next session also when that one uses the same live model. It stayed off
  until `/voice on`.
- **macOS app:** the placeholder of the filter fields (the sessions, the memory,
  and the menus) is dark gray, no longer nearly the color of typed text.
- **macOS app:** in the artifacts and memory sidebars the cards and the headers
  are 12 points from the edges, as the memory's search field is. The cards were
  at 20. In the sessions sidebar the filter has the margins of the list, 16
  points, no longer 12.
- **macOS app:** selecting a sub-agent tab while the composer has the focus, or
  pressing Return in the name of a new worktree, no longer disables the field
  while it is edited, which could freeze the app for good.

## [12.1.0] - 2026-12-27

### Added

- **macOS app:** the window works on several projects. The sidebar has a group
  for each project, with its open and saved sessions and a **+** for a new
  session there, so it can hold sessions of different folders. The **+** opens
  a menu with **New Session** and **New Session with Worktree**, which makes the
  worktree from the repository of that folder. The projects are the folders in
  which the app opened a session or that you added, and those whose agents you
  chose with `/agents`. See "Projects" and "Sessions" in `Docs/app.md`.
- **macOS app:** the **Add Project** button adds a project folder to the window.
  It is in the sidebar's part of the toolbar and in a window with no session.

### Changed

- **macOS app:** **macOS asks for the app's permissions again.** `zen --ui` now
  opens `ZenCODE.app`, so macOS asks for the microphone, Calendar, Automation,
  protected folders, and the other permissions for `ZenCODE`, no longer for your
  terminal. The permissions you gave to the terminal do not count: grant them to
  `ZenCODE`.
- **macOS app:** the app is one instance with one window, which hosts the
  sessions of every project. `zen --ui` opens `/Applications/ZenCODE.app`
  through macOS instead of starting the executable of `~/.zencode/app/current`.
  The app still gets the environment of the terminal.
  **Quit an open app of an earlier version before your first `zen --ui`.**
- **macOS app:** with the app already open, `zen --ui` hands it the folder. The
  app comes to the front and selects or opens a session there, and `zen` prints
  `The ZenCODE app is already open: opened <workspace> in it.` The open app
  keeps its environment, agent, model, and skills.
- **macOS app:** `zen --ui` adds or renews `/Applications/ZenCODE.app` whenever
  it is missing or of another build, not only after a build. When it cannot use
  the bundle (another `ZENCODE_SUPPORT_DIRECTORY`, `/Applications` not
  writable, or an app there that is not ZenCODE's), it starts the installed
  executable as before, and every command is an instance of its own.
  `swift run` and Xcode do the same.
- **macOS app:** the app writes its output to `~/.zencode/app/ZenCODE.log` also
  when you open it from the Finder.
- **macOS app:** `ZenCODE.app` opened from the Finder, Launchpad, Spotlight, or
  the Dock no longer asks for a workspace folder: it shows your projects, with no
  session open. `zen --ui` now prints
  `Added /Applications/ZenCODE.app: open it to work on your projects.`
- **macOS app:** a click on a saved session selects the session that already
  shows it or is loading it, also one of a folder with the same name. Otherwise
  it loads into the selected session, when that one is in the saved session's
  folder, or else into a new session opened there.
- **macOS app:** saved sessions are deleted one folder at a time, starting with
  ⌘-click or **Select for Deletion**, and with a session open in that folder.
  Folders with the same name share their saved sessions, so a deletion applies
  to all of them. The **Select** button of the sidebar is gone.
- **macOS app:** more controls are Liquid Glass: the filter field, the **Cancel**,
  **Select All**, and **Delete (N)…** buttons, and the **×** of the sessions
  sidebar; the search field and the buttons of the memory sidebar; the bar of
  **Find in Transcript…**; the buttons of the chat reader; and the sheet of
  **New Session with Worktree**.
- **macOS app:** **File > New Session** (⇧⌘N) opens in the folder of the
  selected session.
- **macOS app:** **New Session with Worktree** opens the session in the same
  window, in a sidebar group of its own. With the app already open,
  `zen --ui --worktree NAME` does the same, and asks what to do with the
  worktree when its last session closes.
- **macOS app:** the app reads and writes
  `<support>/projects/<project key>/project.json` again, which 9.0.0 had stopped
  using. It records there the folder of each session it opens, except the
  worktrees ZenCODE creates, temporary folders, and the support directory. The
  files that earlier versions wrote, and that are still on disk, count again:
  their folders show up as projects. See "Project Key" in `Docs/zen.md`.
- The rule that limits the tests an agent writes on its own is now in the
  recommended instructions of the Developer profile, and the other agents no
  longer receive it. An existing Developer profile keeps its instructions: to
  get the rule, run `zen --setup` and choose `Use recommended instructions`.
- The system prompt is shorter: the general *Tool rules* and *Coding workflow*
  instructions are gone, because the tool descriptions, the agent profiles, and
  the default `~/.zencode/AGENTS.md` already cover most of them. The rule to
  preserve unrelated user changes stays in the prompt of every agent. The
  sections about tasks, delegation, the shared chat, skills, the response
  language, the working directory, missing tools, and memory keep their rules
  but no longer repeat what the tool descriptions say.
- The prompts of `/goal` are shorter too: they keep the completion contract and
  the rules, also when a goal resumes, and refer to the delegation policy of the
  session instead of repeating it.
- The prompt of `/review` is shorter and no longer repeats its rules. It keeps
  the ones about untrusted data, validation evidence, and what could not be
  inspected. When a plan or a task graph is reviewed together with tracked
  changes, it always asks for a separate Reviewer for each of the two.
- The recommended instructions of the Planner profile are shorter and state the
  exact format that ZenCODE reads: headings not translated and not in bold, no
  numbered lists inside a point, and a plain `Dependencies:` line. A plan that
  breaks it loses its separate tasks. An existing Planner profile keeps its
  instructions: to get the new ones, run `zen --setup` and choose
  `Use recommended instructions`.
- An agent no longer reads two opposite rules about delegating to profiles
  without model bindings: it works directly unless parallel work, separate
  ownership, or a different set of tools justifies a sub-agent.
- The schemas of the local, git, and swift tools list one name per parameter.
  The old aliases are still accepted. The `CommonSchemaProperties` groups of
  FeatureKit now contain only the canonical name: a feature that uses them and
  reads only an alias (for example `path` from the `workingDirectory` group)
  must read the canonical name.
- **Terminal:** the detail of a sub-agent (`/subagent`) follows its work live. The
  response appears while the sub-agent writes it, below its reasoning, instead of
  only when it is complete, and the panel updates up to about 30 times a second
  instead of twice. Long transcripts no longer slow it down, or the keys that
  scroll it: only the new text is formatted.
- **Terminal:** the `/subagent`, `/artifacts`, `/tools logs`, and `/memory` panels
  write only the rows that change and let the terminal scroll the others, instead
  of erasing and drawing the whole screen at every update. That flickered in
  terminals without synchronized output, such as Terminal.app, and was slow over
  SSH.
- **Terminal:** in the main chat the text of a response appears sooner, and the
  input panel and the status bar are no longer redrawn with every piece of it.
- **Embedders:** `DirectSubAgentRuntime.AgentSnapshot` has `currentMessage`, the
  text of the message the sub-agent is writing.

### Removed

- **macOS app:** **File > New Window…** (⌘N), the window tabs, and the separate
  window of **New Session with Worktree**: the app has one window, which works
  on several projects. The only other window is the **Worktree** dialog.
- **macOS app:** the **New Session** button of the sidebar's part of the toolbar:
  use the **+** of a project, or **File > New Session** (⇧⌘N).

### Fixed

- **macOS app:** the **Worktree** window asked what to do with a worktree only
  the first times: after that a worktree could be kept without a question, and
  the app no longer quit.
- **Anthropic API (with a key):** requests now use Anthropic's prompt cache. The
  tools, the system prompt, and the conversation up to the previous request are
  read from the cache instead of being billed at full price at every round of
  tools. The cache lasts 5 minutes from the last request, and what enters it for
  the first time costs 25% more than ordinary input. The Claude subscription
  already used the cache and does not change.
- The comment or the reasoning a model writes before a tool call no longer stays
  cut off until the tool starts. In the terminal it appears in full as soon as
  the model starts writing the call, and in ACP clients the last part of the text
  no longer waits for the next update.
- `search.grep` no longer ignores its `glob` parameter: it searches only the files
  whose name matches, for example `*.swift`. A glob with folders, `{a,b}`, or `!`
  is refused with an explanation.

## [12.0.0] - 2026-12-26

### Added

- **ACP:** `zen --acp` also speaks ACP v2, when the editor asks for it; with a v1
  editor nothing changes. Over v2, a prompt sent while a turn runs waits for its
  turn instead of being refused, the editor is told what the session is doing and
  which sub-agents and background processes still run, with the output of the
  processes, and file diffs carry a Git patch where one can be built. Each
  sub-agent is a session of its own under the one that created it, with its
  messages, text, reasoning, tool calls and diffs, permission requests, processes,
  context use, and state as they happen; the main session keeps one row for each
  execution, with a link to it and the final answer. The editor can stop one
  sub-agent without stopping the others or the turn; stopping the turn stops also
  the sub-agents it is waiting for, and leaves the others at work. An editor that
  reopens the session gets the turn each sub-agent is running. A prompt that starts
  with `@coordinator`, `@all`, or the `@handle` of an active sub-agent goes to the
  live chat at once, as in the terminal and the app, also while a turn runs.
  Closing a session stops its background processes. v2 has no client file
  system: ZenCODE does not see what the editor has not saved. See the ACP v2
  section of `Docs/zen.md`.
- **ACP:** a v1 editor that declares `clientCapabilities.subagents` also reads each
  sub-agent as a session of its own, with its messages, text, tool calls, diffs,
  permission requests, and state, and can stop one alone, or with the turn that is
  waiting for it; what a sub-agent reads and writes in the editor is asked in that
  session. Any other v1 editor receives exactly what it did before. See "Sub-agents
  as Sessions" in `Docs/zen.md`.
- **ACP:** the editor can rename a session (`session/set_title`), also one it did
  not open: the title is the name of the saved session, so `/sessions` shows it
  too, and no prompt changes it.
- **ACP:** the editor can show the models and the thinking levels before it opens a
  session (`session/options`), and open the session with the ones you choose
  (`configOptions`, now over v1 too).
- **ACP:** over v2 the editor can stop one background process, of the main agent or
  of a sub-agent (`terminal/cancel`), and leave the others at work.
- **ACP:** the editor is told where ZenCODE compacted the conversation, and a v1
  editor that shows notices is told of an MCP server that does not start. Over v1
  both need an editor that declares it (`clientCapabilities.session.compaction`
  and `clientCapabilities.session.notices`).
- **Feature authors:** a tool declares in `hostContract` what its host needs to
  know: whether to ask a preflight before each call, whether the call only reads
  or verifies the workspace, which files it edits, and whether it shares live
  frames with the model. An MCP bridge declares it in
  `MCPFeatureConfiguration.hostContract(for:)`. Adopted features keep it.
- **Feature authors:** `FeatureTool.preflight` says which authorization a call
  needs (`FeatureToolPreflight`, the `--preflight` command and the `preflight`
  operation), and an output conforming to
  `FeatureInvocationVerificationProviding` states what a build or a test verified
  (`FeatureInvocationVerification`).
- **Feature authors:** a `host` block in `feature-distribution.json` or
  `feature.json` declares what concerns the whole feature: `/tools` aliases and
  earlier IDs, tools that always need consent (a `feature.json` adds only tools
  its own feature serves), and live-frame tools (`liveFrameTools`). Catalog
  features also declare, in `feature-distribution.json` only, their services
  (such as mail delivery), recommended profiles, the usage descriptions of the
  app, their directories in the support directory (ASCII names), and the files
  their tools touch (`toolFileAccess`), which presents in ACP the calls that
  carry no contract. `feature.promote` merges the source's block into the
  published one key by key, never drops a published `consentRequiredTools`
  name, and leaves out, with a warning, the keys that count only in the catalog.

### Changed

- The model now receives up to 48,000 characters of the output of `local.exec`
  and `exec.job`, no longer 12,000. A longer output loses its beginning and keeps
  its end, where a build or a test says what failed; the exit code, or the state
  of the job and the offset of the next poll, stay at the top. The other tools
  keep their limit and the beginning of their output. A long output takes more of
  the context window.
- **ACP:** an `@name` at the start of a prompt no longer changes the agent of the
  session. `@Reviewer look at this` used to switch the session to the Reviewer
  profile; now `@` only addresses the live chat, as in the terminal and the app,
  and a name that is no active sub-agent is ordinary text. The live chat needs an
  editor that speaks ACP v2: over v1, where a prompt comes only once the turn is
  over, every `@name` is ordinary text.
- **Integrators:** the live `@mentions` of every channel take one path:
  `AgentCoreSessionRunner.parseSharedChatMention(_:rootSessionID:)` and
  `deliverSharedChatMessage(_:to:rootSessionID:messageID:)`, which returns a
  `SharedChatOperatorDelivery` and works before the first prompt too. See
  `Docs/embedding.md`.
- `Esc` during a turn always asks before it stops the turn. With sub-agents
  working it asks what to stop: only the coordinator, the sub-agents too, or
  nothing; without them it offers **Stop** or **Cancel**. The turn goes on until
  you choose. In the line-by-line fallback, and for a turn taken back from
  Telegram, stopping only the coordinator now also keeps the background
  processes. See "Stopping a Turn" in `Docs/zen.md`.
- **macOS app:** stopping a turn asks the same question. Esc, ⌘., the stop
  button, and **Session > Stop** open an alert with **Stop** and **Cancel**, or,
  with sub-agents working, **Stop Coordinator Only**, **Stop Sub-Agents Too**,
  and **Cancel**; Return stops nothing, and stopping only the coordinator leaves
  the consent requests of the sub-agents open. See "Stopping a turn" in
  `Docs/app.md`.
- **ACP:** every tool call now reports its real `kind` (`read`, `search`,
  `execute`, `fetch`, `edit`, `delete`, `move`, or `other`), the same for every
  client; before, it was only `edit` or `other`. In Xcode, rows other than
  `other` now use Xcode's own label (`AgentSearch`, `Terminal Command`, the chip
  of the file) instead of the tool's title, and a read that names no file may not
  be shown.
- **ACP:** every tool that runs a command or code reports `execute`, no longer
  only `local.exec`: `git.add`, `git.commit`, `git.fetch`, `git.pull`,
  `git.push`, `git.stash`, `git.switch`, `git.restore` (still `edit` when it
  discards changes to files it names), `swift.build`, `swift.test`, `swift.run`,
  `swift.package`, `xcode.BuildProject`, `xcode.RunAllTests`,
  `xcode.RunSomeTests`, `xcode.ExecuteSnippet`, `xcode.RenderPreview`, and
  `feature.build`. Before, they reported `other`, chosen for the way Xcode draws
  `execute`. Update the installed Git, Swift, and Xcode features to apply it to
  their tools.
- **ACP:** the work of a sub-agent is now one row, updated in place until it ends,
  also after the prompt: its tools, comments, the messages it receives, and its
  answer, under its name and its task (`Worker — Fix the parser`), instead of
  messages and rows mixed with the main agent's. A tool of a sub-agent that
  changes files, with its diffs, or that asks for your permission still has a row
  of its own. What a sub-agent writes in the shared chat, to the coordinator, to
  another agent, or to you, stays a message in the conversation.
- **ACP:** what the main agent writes to you in the shared chat shows once, as the
  message, and no longer also as the `agent.message` call that sent it.
- The model always has a Builder create, change, or delete a feature: its
  instructions now say that `~/.zencode/features` is read-only for every other
  agent. A delegated Builder can also delete a feature, when you ask for it.
- **ACP:** the editor now decides the permissions. ZenCODE no longer applies
  `permissions.json` in Xcode or in another ACP editor: every call that needs
  consent is sent to the editor, which answers from its own list or asks you, and
  nothing is saved in the file. If the editor answers "always", ZenCODE remembers
  it until the session is closed, so an editor without a list of its own asks
  again in a new session. **Integrators:** a `ChatInteractionHost` gets the same
  rule with the new `ChatChannelCapabilities.clientOwnedApprovals`.
- **Always** is now really always, for every tool and on every channel but ACP: it is
  saved in `permissions.json`, holds in every session and folder, and is not
  asked again. Until now only `local.exec` was saved; `git.push`, `git.restore`,
  `local.delete`, `macos.run`, and the access to the workspace folder from
  Telegram asked again in a new session. For these it covers the exact operation,
  whatever the folder: `git restore --worktree -- .` is then approved in every
  project, also in runs without an operator. Remove an entry from the file to be
  asked again. An older `zen` ignores these entries, and drops them when it saves
  an approval of its own.
- The tools that change files ask for permission when a path is outside the
  workspace, as `local.delete` already did: `local.write`, `local.append`,
  `local.replace`, `local.edit`, `local.multiEdit`, `local.applyPatch`,
  `local.mkdir`, and `local.move`, from and to. `/tmp` is outside too, and so is
  the support directory when the workspace is your home folder. In a run without an
  operator, such as a scheduled prompt, these calls are refused unless approved
  before with **Always**. The request of `local.delete` now shows the absolute
  path.
- `local.exec`: an environment assignment before a command, and the options `-c`,
  `--config-env`, and `--exec-path` of `git`, are part of what is approved:
  `TMPDIR=/x swift test` asks once for `TMPDIR=/x swift`, also when `swift` is
  approved. Language, time zone, color, and terminal-size variables do not count.
  A command with an executable that is not a fixed text (`$BIN --version`), or
  with an assignment that is not (`DIR=$(mktemp -d) swift test`), is approved as a
  whole, and the request says so: `always · this exact request, across sessions`.
- A read-only profile (`Reviewer`, `Reporter`, `Planner`, or your own) no longer
  gets the tools of `git-tools`, `swift-tools`, and `xcode-tools` that change
  something: `git.add`, `git.commit`,
  `git.stash`, `git.switch`, `git.fetch`, `git.pull`, `git.push`, `git.restore`,
  `swift.run`, `swift.package`, and the ones of Xcode that edit files. The other
  features do not say yet what their tools do, and stay available whole.
- `macos.run` asks for permission before it presses Return: `press_key` with
  Return, Enter, or Control-M, -J, or -O, and every `type_text` with a line break,
  which followed the rules of `local.exec` and could go through unasked.
- **Update your installed features with `zen --setup`.** ZenCODE now knows no
  optional feature by name: each one declares its consent, the files it changes,
  its verification results, and its screen sharing. Until a feature is updated:
  every `git.push`, `git.restore`, and `macos.run` call asks for permission,
  showing the tool and its arguments; a `start` of `macos.screen` asks you to
  update the feature; and memory learns nothing from turns that use
  `swift-tools` or `git-tools`. Scheduled-prompt mail keeps working.
- When a scheduled prompt's mail cannot be sent, the line on standard error
  reads `ZenCODE: mail delivery to <address> failed: <reason>` instead of
  `ZenCODE: Mail.app delivery to <address> failed: <reason>`. Without a feature
  that can send it, the reason is now ``no installed and enabled feature can
  send mail (install or enable the macOS feature with `zen --setup`)``.
- A tool of a feature whose tool list cannot be read, or does not arrive within
  the feature's call timeout, asks for permission.
- A feature package listed without an installed copy, in a host without a
  feature runtime, also asks for access to the workspace folder, as installed
  ones already did.
- In `/tools` and in agent profiles, an exact key, name, or alias wins over the
  prefix of another key.
- The recommended profiles name `feature:macos-tools`; `feature:macOS` in a saved
  profile still selects it.
- The feature catalog is read from the files generated from each
  `feature-distribution.json`, and `feature.promote` updates only those files.
- The texts of **Clean support directory** name no particular feature, and
  `zen --help` no longer mentions Figma MCP tools.
- **Breaking:** **Integrators:** `DirectToolExecutor.destructiveGatedToolNames`,
  `ChatToolConsentAuthorizer.gatedToolNames`, and
  `LocalExecPermissionAuthorizer.gatedToolNames` are removed, and the authorizer
  asks every request it receives, whatever tool it names, unless an earlier
  decision covers it. `FeaturePersistentRequest.Operation` has the new case
  `preflight`.
- **Integrators:** a `FeaturePersistentProcess` request with a timeout waits at
  most that long behind a request without one, then fails with `.timedOut`.
- The CI now runs a single macOS job per run instead of 2, because GitHub cancels
  a macOS job that finds no runner within 15 minutes
  (actions/runner-images#15291). The `macos` job also checks the standalone
  features, and the `standalone-features-macos` job no longer exists.
- The agents write on their own only the few core tests a change really needs, and
  ask you before they write any other, saying which and why. Reviews no longer
  report missing tests.

### Security

- The local tools could rewrite `permissions.json`, so an agent could approve its
  own commands, and read the API keys in `settings.json`. No local tool can read,
  search, change, move, or delete those files any more, whatever path leads to
  them; no approval and no access mode lifts this.

- `local.exec` could run a command without asking when it was hidden behind an
  approved executable: a changed environment (`PATH=…; git status`,
  `GIT_EXTERNAL_DIFF=… git diff`), a configuration option (`git -c alias.x=…`), a
  function with the name of the executable, quotes nested in `"$(…)"`, `$'…'`, and
  the zsh forms `=(…)` and `$(() …)`. One reader of the shell syntax replaces the
  separate scanners, and what it cannot tell for sure asks for the exact command.

### Fixed

- A live chat message sent to the coordinator or to a sub-agent while it was
  working was appended to the result of a tool, so the model could take it for
  output of the tool, or for a prompt injection, and ignore it. It now reaches the
  model as a user message, after the results of the round.
- The notes that recent Claude models write between tool calls were shown as
  reasoning, in grey, in the sub-agent detail and in the chat; they are now shown
  as assistant text. A note without reasoning before it still looks like
  reasoning: the API does not tell the two apart.
- The model often started a `local.exec` command with a needless `cd` to the
  working directory. The description of the tool now says that every call is a new
  shell that already starts there.
- `local.applyPatch` on a symbolic link replaced the link with a file; it now
  changes the file the link leads to, as the other file tools do.
- A permission request spells out the control characters of a path or an argument
  (`$'a\u0001b'`), which looked like spaces.
- The permission request of `git.push` showed `refspec` although the `branch`
  argument was pushed when both were given, and did not show `--tags`,
  `--set-upstream`, or a different repository directory.
- `macos.run` typed control characters that can submit a line in a terminal
  without asking for permission.
- From Telegram, access to the workspace folder was granted without asking.
- A long permission request sent to Telegram outside a turn lost the end of its
  command and the reply commands without saying so; it is now sent whole, in
  several messages.
- **ACP:** audio, a binary document, or an image larger than 20 MB in a prompt was
  left out without saying so. The editor is now told what the model does not
  receive, and why.
- **ACP:** Xcode 27.3 could quit unexpectedly right after the agent deleted a
  folder of the open project. The deletion of a folder is now shown as a generic
  action with its title, no longer as a deleted file, so Xcode does not look for
  the folder that is gone.
- **ACP:** in the history an editor loads over v1, a tool call that was interrupted
  is now `failed`; it stayed pending for good.
- **ACP:** an answer of a v1 editor that is not valid JSON-RPC gets an error without
  an id, no longer with the id of the request it was for. Over v2, `sessionId`
  and `cwd` are read by these names only.
- `feature.promote` with `overwrite=true` can promote again a feature that the
  checkout's catalog already holds.
- **Clean support directory** splits paths byte by byte, so a symbolic link
  before a name that starts with a combining mark is found and left in place.
- A sub-agent that was closed while its answer to you was on its way stays closed:
  it came back as idle or in standby. And a message sent to a sub-agent at the
  moment it failed could make it run two turns at once.
- **Xcode tools:** Xcode no longer asks again to allow the connection after you
  stop a call or after an ordinary error of a tool: ZenCODE used to close the
  connection it had. A `zen` that is terminated no longer leaves one open. Update
  the installed Xcode feature to apply it.

## [11.1.0] - 2026-12-23

### Added

- `/memory verify page <n>` lists six entries at a time with missing or changed
  sources, including entries beyond the first 50. Pages start at 1.
- **Feature authors:** `FeatureKit` has the building blocks its bundled REST
  features share: a one-shot local sign-in page (`FeatureSetupFlow`,
  `FeatureSetupServer`), owner-only files (`FeaturePrivateFile`), the project key
  (`FeatureProjectKey`), loose tool arguments (`FeatureArguments`), declarative
  tool specs (`FeatureToolSpec`), and the strict percent-encoding of a query
  string (`FeatureAPIPath.percentEncodedQuery`).
- `/skills` lists the skills it could not load and why: a `SKILL.md` that cannot
  be read, a second folder with the same skill name, a broken symbolic link, or a
  linked folder that is not a skill. They used to disappear without a message.
- **Skills:** a symbolic link to a skill folder in `~/.zencode/skills` is a skill:
  it is listed, selected, and read like an installed one, and `/skills uninstall`
  removes only the link, never the folder it points to. `~/.zencode/skills` can
  itself be a link to a folder. Both used to be ignored. A linked folder that
  holds no `SKILL.md` is not searched for skills.
- A warning names the skills that an agent profile or a saved session selects but
  that are not installed: in the startup summary of the terminal, after an agent
  switch or a session load, in `/skills`, on standard error of a text-mode
  headless run, and in the result of `agent.create` for a delegated agent. They
  used to be ignored without a message.

### Changed

- **Memory:** automatic recall skips standalone greetings and acknowledgements
  in Italian and English. Qwen3 Embedding 4B now filters weak matches on
  multi-word prompts, without changing searches or single identifiers. Only
  entries whose text fits in the prompt gain confidence and links.
- **Clean memory:** the preview explains which embedding vectors would be
  removed and why, including when no provider is configured.
- **Telegram:** a permission request is answered with a tap: the `/allow`,
  `/always`, and `/deny` it suggests are now links. Requests no longer have an
  ID: they arrive one at a time, as in the terminal and in the app, and the next
  one is asked once the current one is answered.
- The code base is smaller, with no change to commands, tools, saved files, or
  wire formats: the bundled GitHub, GitLab, Jira, and Figma features share one
  sign-in server, `/feature` and `/cron` run the same code in the terminal and in
  the app, and unused code is gone.
- **Sub-agents:** a delegated agent runs with the prompt skills its own profile
  declares in `agents.json`, at every delegation depth, the delegated
  coordinator of the Assistant included. It no longer inherits the skills
  selected in the session that delegates, and the two are never merged: a
  profile without skills gives its agents none, and `/skills` or `--skills`
  affect only the session they are used in. **Integrators:**
  `DirectSubAgentRuntime.installPromptSkillToolProvider(_:)` and
  `promptSkillToolProvider` are deprecated and have no effect.
- **Skills:** a folder with a `SKILL.md` is one skill: a `SKILL.md` deeper inside
  it, such as an example or a template, is no longer listed as another skill.
  Among folders with the same skill name the one `/skills install` writes to is
  used, then the shallower one, then the first in path order, instead of the one
  the filesystem happened to list first.

### Fixed

- **Whole file in the artifacts detail:** `F` in the `/artifacts` panel was never
  offered, since a turn keeps only the patch of a modified file. The file is now
  read from disk when `F` is pressed, and `F` is there for every file. The
  **Whole file** button of the macOS app does the same.
- **Memory across sessions:** an open session no longer brings back entries
  from a deleted memory folder when it writes or flushes counters, or treats a
  note archived or deleted elsewhere as an active duplicate.
- `memory.search` applies tag and category filters before limiting results.
  Invalid tags and categories are rejected instead of silently clearing tags
  or ignoring filters. Updating a note preserves `updated:` and `timestamp:`
  lines in its body, including configuration examples.
- Read-only memory lookups no longer invalidate the evidence for automatic
  learning. An explicit semantic recall timeout shorter than the local timeout
  is now respected.
- The git changes in the status bar (`N files +A -D`) follow the turn in the
  terminal and in the macOS app: they are read again after every tool that may
  have changed files, a shell command (`local.exec`) included, of the agent or
  of a sub-agent, and no longer only after the file-editing tools. In the
  terminal they are also always read when the turn ends, which was skipped when
  a file-editing tool had already refreshed them, and after `/undo`, and tool
  calls close to each other no longer hold the update back until they stop.
- **Skills:** reinstalling a skill no longer loses the installed version when
  the new copy cannot be completed, for example because its folder contains a
  symbolic link: the files are copied next to the installed folder and take its
  place only when the copy is complete, and a failed first install leaves no
  partial folder behind. Installing from the installed folder itself, reached
  through a symbolic link or written in another letter case, no longer empties
  it, and a path that is a symbolic link to a skill folder can be installed
  from.
- **Invalid configuration files:** a launch stopped because `agents.json` or
  `settings.json` cannot be read now prints the reason and the file after the
  not-configured message, instead of the message alone. `zen --setup` shows the
  reason too, no longer proposes rewriting the file by default, says what
  rewriting replaces (every agent in `agents.json`; providers, models, keys, and
  sign-ins in `settings.json`), and keeps the previous file as
  `agents.json.invalid` or `settings.json.invalid`, which Reset configuration
  removes. The copy of `settings.json` may hold keys and tokens and is readable
  only by its owner. The setup menu marks Agents as `invalid` instead of
  `configured` while the file cannot be loaded.
- **ACP:** `/skills install` adds the installed skill to the skills the session
  runs with. It used to replace them, so the skills of the agent profile, or the
  ones chosen earlier with `/skills`, were dropped without notice.
- **Skills:** the front matter of `SKILL.md` is read more faithfully. Only
  top-level keys count, so a `name`, `description`, or `title` nested under
  another key such as `metadata` no longer replaces the skill's own.
  A value that continues on indented lines, plain or quoted, is read whole
  instead of being cut at the first line, quoted values decode their escapes, and
  a trailing `# comment` is no longer part of a skill's name. A skill whose name
  came from one of these misreadings changes name: a profile or a saved selection
  that used the old name has to be updated.
- **Skills:** a skill name is compared in one way everywhere. A profile in
  `agents.json` now finds a skill written with other separators or capitals than
  its catalog name (`pdf_tools` or `PDF Tools` for `pdf-tools`), as `/skills` and
  `--skills` already did, and a saved session finds its skills again when their
  catalog name changed only in that way. `skills.read` follows the same rule, so
  it no longer accepts a name with the separators left out (`pdftools`).
- **ACP:** the skills chosen with `/skills` are saved with the conversation as
  soon as the command applies them, not only at the end of the next turn, and
  `/skills none` survives `session/load` and `session/resume`: a reopened
  conversation no longer gets back the skills of its agent profile. The saved
  session records that the skills were chosen in a new optional key,
  `skillSelectionIsExplicit`, written only then: existing files are read as
  before, and no version changes. The ACP section of `Docs/zen.md` no longer
  says that `--skills` applies to `zen --acp`: it never did.

## [11.0.0] - 2026-12-22

### Added

- **Assign from Arena ranking:** `zen --setup` › Agent model bindings has a new
  action, right after **Done**. Each time you choose it, setup downloads the Arena
  agent leaderboard (arena.ai data, licensed CC BY 4.0) from the Hugging Face
  datasets server (`datasets-server.huggingface.co`, dataset
  `lmarena-ai/leaderboard-dataset`, the `agent` configuration, its `overall` rows,
  at most the first 1000 rows of the split): an anonymous `GET`, with no key and
  nothing cached. Each configured model is matched to a leaderboard name and gets
  its capability (1–10, on the scale of your ranked models, so that at least one is
  in each of 1–3, 4–6, and 7–10 when three have different scores) and its thinking
  level: the level of its row when it offers it, otherwise its default level, and
  none when it offers no levels. A model newer than the leaderboard uses its latest
  earlier version there (`claude-opus-5-6` uses 5.5), a name without a version uses
  the latest one (`deepseek-flash` uses V4.1 Flash), and the menu says so. Between two
  models of the same organization whose margins of error overlap, the newer version
  goes first (GPT-6.2 Sol before GPT-6.1 Terra). Each role takes models by score:
  Developer all in 4–10 without the first of all, and its default is the lowest one
  in 7–10, which is also the Assistant's model; Builder the first; Planner and
  Reviewer the first two; Reporter and Tester the two of 1–3 and the two of 4–6 that
  cost the least per task, and the lowest of 7–10. Local DS4 models are left out.
  Bindings of unranked and local models stay.
  Nothing is written until **Done**, and `Esc` discards the changes. An assignment
  that would drop or misroute a binding of any profile, a failed download, or a
  catalog with no ranked model leaves every agent unchanged and says why. The
  reopened menu's header shows the ranking, the source with its publish date, and
  the outcome; keys typed during the download are ignored. See
  [Docs/bindings.md](Docs/bindings.md#bindings-from-the-arena-ranking).

- **Whole file in the artifacts detail:** in the detail of a file of the
  `/artifacts` panel, `F` switches the diff between the changed lines with their
  context and the whole file with its changes highlighted, and back. The header
  adds `whole file` while it shows it, the bottom border names the view `F`
  switches to, and the choice holds from one file to the next while the panel is
  open. In the macOS app the card of a file in the artifacts sidebar has the
  same switch, a **Whole file** / **Changes only** button above its diff. Both
  offer it only for a file whose evidence holds its complete texts and that has
  lines outside the changed hunks: an added, deleted, binary, or short file, and
  a file known only by its captured patch, keep the plain diff.

### Changed

- **Breaking:** the Assistant no longer passes a complexity when it creates its
  delegated coordinator, and the delegate opens the model of the profile the
  runtime picks for its role (the role's system profile, otherwise the first in
  manifest order) as `zen` does at launch, never a binding chosen by
  capability: the profile's default model, or, when the profile has no bindings
  or its default is not available, the last used model (the model selected in
  the settings) or the only configured model. Neither case is an error: when no
  model can be routed, the delegate runs on the main session model. The
  Assistant's `agent.create` has only `coordinator`, `profileRole`, `prompt`,
  `name`, and `workingDirectory`; a `complexity` still sent is ignored.
  `RequestedAgentPayload.complexity`, its initializer parameter, and
  `DirectSubAgentRuntimeError.agentProfileRoleHasNoRoutableBinding` are
  removed.

- **Breaking:** the memory search of the terminal's `/memory` panel and of the
  macOS app's memory sidebar is now the search of `memory.search`, no longer a
  filter of the view by the words typed. It ranks with BM25, fused with the
  semantic ranking when a memory embedding endpoint is configured (the typed
  text is then sent to it, and if the embedding fails the search falls back to
  BM25, as the tool does), includes archived entries, lists at most 50 of them by
  relevance instead of newest first, starts 250 ms after the last key, and
  changes nothing in the memory. Without a search nothing changes. See
  [Docs/memory.md](Docs/memory.md).
  - Panel: while the search waits or runs, the second row under `Search:` says
    `Searching…` instead of `Matches: N of M`; a new key, an `Esc` that clears the
    search, and closing the panel cancel it. The list shows, by relevance, the
    entries the panel read when it opened that the search finds, and the focus
    goes to the first, the most relevant, when the answer comes. If the search
    fails, the list is empty and `Could not search the memory: <description>`
    shows under the search rows.
  - Sidebar: the list is the answer of the search, read in one call with no pages
    of 30, and the counter stays `Matches: N of M`, the entries found of all the
    entries of the agent.
  - `ZenCODERuntime`: `ChatMemorySearchQuery` holds `text` (the first 200
    characters typed, each run of white space reduced to one space, case and
    diacritics kept), `typingDelay` (250 ms), and `resultLimit` (50, the largest
    `limit` of `memory.search`); `terms`, `searchableText(of:)`, and `matches` are
    removed. `ChatMemoryBrowser.search(_:)` answers a `ChatMemorySearchResult`
    (`entries`, `total`), and `page(offset:limit:matching:)` and
    `count(matching:)` with a query that has text derive from the same search: a
    page follows the relevance, and the matches are at most `resultLimit`.

### Removed

- **Breaking:** the binding presets. `Sources/ZenPackageMetadata/binding-presets.json`
  is deleted, together with its exclusion from the `ZenPackageMetadata` target in
  `Package.swift`, and `zen --setup` › Agent model bindings no longer offers
  **Apply binding presets**, with its menu of providers: **Assign from Arena
  ranking** replaces it, and **Reset** stays. ZenCODE no longer reads a presets
  file from the source checkout, so a hand-edited copy has no effect. The bindings
  that a past application left in `agents.json` are untouched. The loader
  (`AgentBindingPresets`, with `AgentBindingPresetsError`) and the key scanner
  (`AgentBindingPresetsKeyScanner`) were internal to `ZenCODECore`, so no public API
  changes.

- **Breaking:** the local memory embeddings of 10.1.0. `zen --setup` › **Memory
  embeddings** no longer offers **Use local embeddings**, and ZenCODE no longer
  builds `llama-server` from llama.cpp, downloads the Qwen3-Embedding models,
  runs the server shared by every `zen` and ZenApp process, or keeps the lock
  that each of them held on it. The menu is **Use BM25 only**, **Use OpenRouter
  embeddings** (only when OpenRouter is a configured provider), **Add embedding
  endpoint** or **Change embedding endpoint**, and **Remove embedding
  configuration** (only with an endpoint configured). BM25, the manual
  endpoint, the OpenRouter preset, and `ZENCODE_MEMORY_EMBEDDING_ENDPOINT` are
  unchanged. To compute the vectors on your machine, start an OpenAI-compatible
  embedding server of your own and configure it with **Add embedding endpoint**.
  What changes for an installation that used the option:
  - `settings.json`: the key `memoryEmbedding.local` is no longer read. A value
    with only `local` counts as `disabled`, as in the versions that predate
    10.1.0: memory uses BM25 only, without falling back to
    `ZENCODE_MEMORY_EMBEDDING_ENDPOINT`, and the key leaves the file at the
    first save. A value with `endpoint` and `local` together keeps the endpoint.
    The manifest version stays 15.
  - Vectors: the graph format is unchanged. The vectors that a local model
    computed stay in the graph files and are no longer compared, so those
    entries are found by keywords. Data management › **Rebuild memory
    embeddings** embeds them again once an endpoint is configured, and Clean
    memory › **Graph hygiene** removes them (it no longer keeps the vectors of a
    local model that is not available).
  - Files: `~/.zencode/embeddings/` is no longer read, written, or deleted, and
    the backup export still leaves it out. It holds the `llama-server` that
    setup built, the models (2.5 GB for the default one), and the key of the
    server: delete it by hand.
  - Server: a `llama-server` that is still running is no longer stopped by
    ZenCODE. End it with `kill` on the `pid` in `embeddings/runtime/server.json`.
    **Reset configuration** and **Import backup** stop no server, and the
    `memory.*` tools no longer wait up to 30 seconds for one to start.
  - Public API of `ZenCODERuntime`: `AgentMemoryEmbeddingLocalSettingsManifest`,
    and, of `AgentMemoryEmbeddingSettingsManifest`, the property `local`,
    `init(local:)`, `isLocal`, and `localModelID`, are removed. See
    [Docs/memory.md](Docs/memory.md#local-embeddings).

### Fixed

- **Gemini Live waits for the end of a sentence:** a pause in the middle of a
  sentence no longer makes the model answer before you finish. The end of speech
  is detected with low sensitivity and after 1 second of silence (it was 0.7
  seconds).

## [10.2.0] - 2026-12-21

### Added

- **`/memory verify`:** `/memory verify` checks the active entries of the selected
  profile in the project's graph against the checkout and against each other, and
  `/memory verify <id>` checks one of them, with the entries to consolidate it
  with and those in possible conflict with it. It is a manual, read-only check
  that changes nothing and never runs by itself. It looks up the paths an entry
  cites (file metadata only, no file read, no symbolic link followed) and flags a
  missing path or a regular file whose modification time is later than the
  entry's last change, which is only a hint to inspect. It pairs entries by
  explicit `supersedes` or `contradicts` edges, equal titles, and opposite values
  such as `true`/`false`, as candidates to review and not as a verdict on what is
  true. Decisions and observations are told by their `decision`/`decisione` and
  `observation`/`osservazione` tags. The Assistant's global graph is not checked.
  See [Verifying project memory](Docs/memory.md#verifying-project-memory-with-memory-verify).
- **Selective `/undo`:** `/undo file <path>` (the rest of the line is the path,
  spaces included), `/undo turn <n>` (the number `/artifacts` shows), and
  `/undo task <id>` revert the tracked changes they name at once, like `/undo`
  alone, and only while each file is still exactly as the change left it; if one
  is not, nothing is written. A task undo reverts only the changes its
  delegated operations account for exactly: it is refused for a task ID that
  belongs to several task graphs or for a file another agent also changed, and
  the files changed without operation evidence are left out and not touched, and
  listed after the result. The undo history keeps the last 20 turns and about
  32 MiB in memory, and a new, loaded, or restored session starts it over. See
  [Terminal TUI Commands](Docs/zen.md#terminal-tui-commands).
- **`/review` focus guide:** in the macOS app's composer and in the terminal
  editor, completion now shows a `<focus>` guide after `/review`, on every word
  of the optional focus. Like the `/cron` guides it is never inserted: Tab does
  nothing and Return sends the line as typed.

### Changed

- **Recall lists the entries left out of the budget:** when the memory block of a
  turn keeps at least one whole entry and leaves others out to fit the per-turn
  budget, the notice now also lists them, one line each with the entry id and its
  title (its `Summary:`, otherwise its first line that is not a `Timestamp:` or
  `Updated:` annotation), so the model can load one with `memory.get` instead of
  only knowing that some exist. At most 8 entries are listed, in ranking order,
  with titles cut to 100 characters; when more were left out, the count in the
  notice stays the total and the notice says how many are listed. The pointers
  do not reduce the whole entries kept, and an entry without a readable id is
  only counted. A block whose first entry does not fit is still clipped, with no
  pointers. See [Docs/memory.md](Docs/memory.md).

- **Voice:** `/voice on` now reads intermediate messages and final answers
  aloud on non-live models in the interactive terminal and macOS app, without
  using the microphone. While one sub-agent's detail is open, it reads that
  sub-agent's new replies instead of the main chat; switching sub-agents or
  leaving the detail stops the reading, without replaying earlier messages. It
  uses `say` on macOS and `espeak-ng` or `espeak` on Linux/WSL.

- **Live voice:** ZenCODE no longer asks live models to announce every tool
  before using it. The general guidance to explain non-trivial actions remains.

- **Global AGENTS.md:** the `~/.zencode/AGENTS.md` created when missing no
  longer ends with "Use available tools when needed, and ask before
  destructive or irreversible actions.": the system prompt already governs tool
  use, and destructive tools already ask for your approval. An existing file is
  never rewritten: remove the line by hand if you want it gone.

- **The model can offer to have an existing tool changed:** besides offering a
  missing tool, a coordinator that can delegate to a Builder now also offers to
  have a Builder sub-agent change an existing tool of a generated feature when
  that tool lacks something or could be improved. It still asks you first with
  one short question, or delegates at once when you already asked for the
  change. A core tool and a tool of a bundled or optional feature are never
  changed this way: the Builder changes nothing and reports it.

- **Bare `/undo` is protected:** it checks every file against the state its last
  change left before writing anything, refuses the whole undo when one changed
  since, and keeps in `/changes` what it did not restore. It is not a
  transaction: a failure partway stops it and leaves the files already restored
  in place. Undo never runs Git, and a removed file is recreated with mode `0600`.
- **`/review` sends the tracked patches:** the Reviewers receive each changed
  file's tracked patch, at most 12 KiB per file and 48 KiB in total, with the
  files named in the focus budgeted first, and read the current files for what a
  patch does not show. Validation output counts only when it was observed in the
  session. ACP's `/review` reviews the current workspace changes when the session
  has no tracked summary.

- **Quick setup:** `zen --setup` asks fewer questions on a first run. For a
  hosted preset with an API key it asks the mode, provider family, preset, API
  key, and models; the `/models` list loads without asking (Custom still asks,
  and a failed load still offers manual entry). It configures one provider, so
  it no longer asks "Add another provider?": add more from Providers and models.
  The response language comes from the system when it is offered and none is
  saved, and the recommended agents are created when none are saved. Each
  automatic choice says where to change it. Custom setup and the rest of setup
  are unchanged.

## [10.1.1] - 2026-12-19

### Fixed

- **Release 10.1.0 was tagged but never published:** its release gate failed
  on macOS and Linux arm64 because of tests that depended on timing, so no
  GitHub Release and no archives were published for `v10.1.0`. 10.1.1 ships
  the changes listed under 10.1.0 and makes those tests independent of how
  loaded the runner is: the stream-drain and connection-reuse tests no longer
  expect a 200 ms budget or the 20-second idle timeout to survive a stalled
  runner, and the `/memory context` test no longer races with a memory flush
  started by a test running beside it. No user-visible behavior changes;
  install `v10.1.1` instead of `v10.1.0`.

## [10.1.0] - 2026-12-19

### Added

- **Context compaction notice:** when ZenCODE compacts the conversation by
  itself, before a request or to retry once after the provider refused one for
  the context limit, the terminal now writes a framed block into the chat and
  the macOS app shows a card in the transcript (`Context compacted · automatic`,
  or `· retry after context limit`) with the estimated tokens before and after
  (and the context window), the messages removed from the recent window and
  kept, and any images and files the model no longer receives. The removed
  count does not imply that every message made it into the summary.
  The terminal block never exceeds the terminal width,
  drops its detail on a narrow terminal, and has no color when the output is
  not a terminal; the transcript search of the app finds the card. Before, the
  only trace was a diagnostic text that no channel showed. Runtime API:
  `DirectAgentEvent.contextCompacted(DirectAgentContextCompaction)` replaces
  the `.diagnostic` text of both compactions; the new
  `ChatSessionPresenter.presentContextCompaction(_:)` has a no-op default so
  Telegram, ACP and headless mode do not change; `ChatSessionStateReducer`
  logs it as the new `ChatTurnEntry.Kind.contextCompaction(_:)`, which is in
  the log only (in no projection of the snapshot, and never saved with the
  session), so a host app that switches over `ChatTurnEntry.Kind` exhaustively
  needs a `default` case; and `AgentConversationCompactionResult` reports
  `summarizedMessageCount`, `removedImageCount` and `removedFileCount`
  (additive; the compaction, the saved sessions and the wire formats are
  unchanged).
- **Local memory embeddings:** `zen --setup` › **Memory embeddings** › **Use
  local embeddings** computes the memory vectors on your machine with llama.cpp,
  so no prompt or entry text goes to a remote endpoint. After one confirmation,
  setup builds `llama-server` from a pinned llama.cpp release (`v1.2.0`, commit
  `7b923e60`; macOS with Metal, Linux on the CPU; it needs git, make, CMake 3.18
  or newer, and a C/C++ compiler, and lists what is missing with the commands
  that install it) and downloads Qwen3-Embedding-4B (Q4_K_M, 2.5 GB, 2560
  dimensions, the default) or Qwen3-Embedding-0.6B (Q8_0, 639 MB, 1024
  dimensions) from Hugging Face. The model is checked against its SHA-256, and
  an interrupted download resumes. Nothing is built or downloaded unless you
  choose it, and the remote choices (endpoint, OpenRouter, BM25 only) are
  unchanged. The server starts at the first embedding request, is shared by
  every `zen` and ZenApp process, listens on `127.0.0.1` only with a key kept in
  a file readable by you alone, unloads the model after 10 idle minutes while a
  process uses it, and stops when the last `zen` or ZenApp process that uses it
  exits (each such process holds a lock on `runtime/clients.lock`; after a
  crash, SIGKILL or a signal that skips the shutdown, the server stays up until
  the next process that uses it exits). A process that never uses local
  embeddings takes no lock and its exit does nothing extra. With the default
  model loaded it uses about 3.7 GiB of RAM (resident, measured on an Apple M5
  Max; 173 MB once the model is unloaded), and one embedding takes about 20 ms
  for a short query. While it starts, recall uses BM25 and the `memory.*` tools
  wait for it at most 30 seconds; an entry written past that keeps no vector
  until it is updated or re-embedded. When its files are missing, memory uses
  BM25. Setup also stops it when the local model is replaced or removed, before
  a backup is imported (holding its lock until the import is done), and after
  the configuration is reset.
  The files live in `~/.zencode/embeddings/` and are not part of a backup, so
  after an import, choose **Use local embeddings** again; versions that predate
  this option do include the folder in their backups, gigabytes and the
  server's key included. The vectors record
  the model they come from: entries embedded by another provider or model are
  found by keywords until the re-embedding that setup offers after saving, or
  Data management › **Rebuild memory embeddings**, embeds them again.
  `settings.json` gains the additive key `memoryEmbedding.local`
  (`{"local": {"model": "qwen3-embedding-4b"}}`; the manifest version stays 15):
  an older version reads it as BM25 only, and one that rewrites the file drops
  it. See [Docs/memory.md](Docs/memory.md#local-embeddings).
- **Memory: entries that still say "not committed":** the commits are the
  operator's and happen outside the turn, so an entry saved while the work was
  pending keeps saying so (on a real graph, 215 active entries of 452 did, with
  a clean working tree). A recalled bullet, and a `memory.read`, `memory.search`
  or `memory.get` result with `detail` `full`, now carries one more line when
  the entry says it with an explicit marker (`non committat…`, `non ancora
  committat…`, `non è committat…`, `non è ancora committat…`, `non sono
  committat…`, `not committed`, `not yet committed`, `uncommitted`), cites
  paths that exist in the workspace, `git status` shows no pending change on
  them, and `HEAD` holds a commit on them dated after the entry's last change:
  ``Described as uncommitted, but its cited paths have no pending changes and
  were committed after this entry (first: `bc854785f`, 2026-10-28): its State
  and Next may be outdated; verify before relying on them.`` Nothing is
  archived or rewritten. The check is read-only (`--no-optional-locks`, at most
  20 paths, 3 seconds per command, 1.5 seconds for a whole recall), asks Git
  only for entries with a marker, and gives no note on any error, timeout,
  missing `git`, directory outside a work tree or entry without a readable
  date; the Assistant's global graph is never annotated. In the recall the line
  follows the missing-paths note when there is one. The memory instructions in
  the system prompt also tell the model not to record whether changes are
  committed in `State` or `Next`. Ranking, the persisted graph, `graph_version`
  and the structured `rawResult` do not change. See
  [Docs/memory.md](Docs/memory.md).
- **Memory: `memory.write` also reports an earlier state of the same fact:**
  the `similar` list of a write only compared words, so a chain of states (the
  release 8.0.3, then 8.1.0; the phases of a plan that was then completed)
  went unseen: such entries share few words but their vectors are close
  (cosine about 0.9). When the embedding model is `Qwen3-Embedding` (the local
  `Qwen3-Embedding-4B` and the remote `qwen/qwen3-embedding-4b` and `-8b`; any
  other model, or an entry saved without a vector, keeps the lexical list as
  it is), the write now also compares the new vector with those of the other
  active entries of the same profile that come from the same model, and adds,
  after the lexical ones, up to three entries with a cosine of at least 0.85,
  closest first. The threshold was measured on a real graph with
  `Qwen3-Embedding-4B` (Q4_K_M GGUF): of 452 active entries, 35 pairs reach
  0.85, all about the same subject, the maximum is 0.917, none a true
  duplicate. The line introducing the list now reads "if one covers the same
  fact or an earlier state of it, consolidate with `memory.update` and archive
  the other", and each entry shows `overlap 55%`, `overlap 55%, semantic 91%` or
  `semantic 91%`. The `rawResult` gains, for every element of `similar`, the
  additive fields `basis` (`"lexical"` or `"semantic"`) and, when the cosine is
  known, `semanticSimilarity`. No embedding request or network access is added
  (the write already computed the vector), the automatic writer, the ranking of
  recall, the persisted graph, its vectors and `graph_version` do not change.
  See [Docs/memory.md](Docs/memory.md).
- **Mistral 5 models of DS4:** the NemoChonk Nano and Flash models that ds4
  serves as `mistral-5-nano` and `mistral-5-flash` are in the DS4 model catalog
  (seven entries), so setup recognizes them from the catalog or the file name.
  Their GGUFs hold the vision encoder and the MTP block: setup asks for no
  vision projector, its summary shows `vision built-in`, and MTP is asked as it
  is for GLM and Qwen, with no DSpark. Thinking offers `off`, `low`, `high`, and
  `max`. Tool calls use the native syntax `[TOOL_CALLS]name[ARGS]{json}`, and the
  end-of-turn token confirms them: a complete block that ends without it fails
  with `missing end of turn after tool call`. Without overrides, a round samples
  with temperature 1.0, top-p 1.0, min-p 0.005, and top-k off. With MTP, the next
  turn reuses the KV even when the end-of-turn token arrives as an accepted MTP
  draft: the engine keeps that token in the cache instead of rewinding it, which
  for Mistral 5 would discard the whole KV and prefill the full context again.
  The engine shim
  moves to ABI v5, so rebuild the DS4 engine library once (`zen --setup` >
  **DS4 local runtime (in-process engine)** > **Rebuild the DS4 engine**, or the
  command shown when the model loads). Mistral 5 needs a DS4 checkout at commit
  `e87db23` or later. With an older checkout the shim still compiles, but DS4
  does not recognize Mistral 5 models.

### Changed

- **`macos.screen` shares the screen with the model:** the local MJPEG server
  and `stream_url` are gone: no URL is served, and nothing is written to disk.
  `start` sends the main display to the model, video only and with no
  audio, as JPEG frames of at most 768 px on the long side, at most one a second
  and only when the screen changes, for up to five minutes, and no longer takes
  `confirm`. Gemini Live receives the frames as video, OpenAI Realtime keeps
  only the latest image, and the other models get the latest frame with each
  request, never in the saved history. xAI Grok Voice, custom live endpoints,
  and DS4 refuse the share, and an older `zen` refuses it until ZenCODE is
  updated. One share runs per `zen` process and belongs to the session that
  started it: another session cannot start or stop it, a repeated `start` does
  not extend the five minutes, a `start` interrupted while starting fails with
  an error, and a change of model or agent stops the capture. Late frames and
  stop notifications cannot reach a new share. OpenAI Realtime queues the
  image removal before continuing a tool round after `stop`. Screen Recording
  permission is still needed.
- **Visual assistance during screen sharing:** models may offer screen sharing
  when it would help, but are instructed to start only on a direct request or
  explicit acceptance of the offer. Only the session actively sharing its
  screen receives guidance to interpret references like “here”,
  guide one step at a time when asked, and treat visible content as data, not
  instructions. This works with live and turn-based models that accept frames.
  Screen changes do not request new replies.
- **Pointer control from a shared screen:** `macos.run` accepts
  `coordinate_space: "screen_normalized"` for move, click, scroll and drag
  actions on the sharing session's main display, including batch steps. The
  model can use the shared image instead of taking repeated screenshots.
  Existing calls still use desktop points by default.
- **FeatureKit:** a persistent feature can emit event lines on its `--serve`
  channel (`FeaturePersistentService.emit(_:)`) when the host declares
  `FeaturePersistentRequest.hostAcceptsEvents` (`FeatureContext.hostAcceptsEvents`),
  through the new `FeaturePersistentEvent` and `FeaturePersistentProcessEvent`
  types and the `eventHandler` of `FeaturePersistentProcess`. The optional
  `eventStreamID` in the request and context identifies related invocations;
  legacy request and response formats are unchanged.

### Fixed

- **Desktop control with a shared screen:** after a `macos.run` action that
  may change the screen, the next request of a turn-based model waits up to
  1.5 s for a newer `macos.screen` frame instead of showing the model a frame
  captured before the action. The frame label now says whether the frame
  arrived after the last action. When no newer frame arrives, the label says
  the screen has not visibly changed since, and asks the model to check the
  real state with `wait_for`, `list_windows`, or `list_elements` before
  repeating or forcing the action. Read-only actions (lists, `read_text`,
  screenshots, the clipboard, `wait`, `wait_for`) do not trigger the wait;
  live models are unchanged.
- **`macos.run` `close_window`:** a press on the close button that the app does
  not confirm within the Accessibility timeout is no longer reported as a
  failure while the window is closing: the result now depends only on whether
  the window disappears. The wait is configurable with `timeout` (0-30 s,
  default 5; it used to be a fixed 2 s), and a batch counts it in its time
  budget. When the window stays open, the error says whether a sheet or a
  dialog of the app is open, and points to `wait_for` with
  `condition=window_absent` or to `list_windows` before trying again.
- **Local memory embeddings:** when the last client exits while its own
  `llama-server` is still loading the model, it now stops the server without
  waiting for the model to load. A pending start cannot restart it after exit.
- Attaching a screenshot no longer makes ZenCODE compact a short conversation
  with a Claude or ChatGPT subscription. The context estimate counted an
  image's base64 data as text, so one screenshot of about 1 MB weighed some
  250,000 tokens; every image now counts a fixed 4,800 tokens (what a
  full-screen screenshot costs on Claude 4.7 and later, and about what a
  Retina screenshot costs on recent OpenAI models) in every compaction
  estimate. Image examples in tool schemas and arguments still count as text.
  The requests sent are unchanged.
- Compaction reuses prepared summary text and measured message lengths when
  recent images leave little room for a summary, without changing which
  messages are kept.

- Terminal: a Markdown table stays within the terminal width when it sits in a
  list item or a quote: its columns leave room for the indent and the bar those
  blocks add, so the terminal no longer folds its rows and breaks the borders.
  Tables in streamed quotes keep their rows together. Columns shrink down to
  one cell (`…`), keeping values that already fit (`#`, `1`, `✓`); if even
  that is too wide, the terminal shows the columns in groups, each with its
  own headers.
- `memory.update` no longer answers "not found" for an entry another zen
  session on the same project has just created: the existence check now reads
  the graph from disk instead of the one the process holds in memory.
- **Subscription sign-in with many terminals:** when the Claude or ChatGPT
  subscription token expires while several zen processes share the account,
  they no longer each spend the same refresh token, which could leave all but
  one asking to sign in again. The refresh runs under a lock shared by every
  process (`<support>/.subscription-refresh.lock`) and first re-reads the stored
  credentials: a process uses the tokens another one has just renewed. After
  30 seconds of waiting the refresh goes on without the lock, as before.
- **Git status beside other agents:** the git commands zen runs by itself for
  the turn's file changes and the status bar now use `--no-optional-locks`, so
  they no longer hold `.git/index.lock` while another agent runs `git add` or
  `git commit` in the same repository.
- **Live preview of file edits (DS4):** in the terminal, an empty line of the
  old or new text of `local.edit`, `local.replace`, or `local.multiEdit` keeps
  its `-` or `+` marker in the column of the other rows. It was drawn one
  column to the right.

## [10.0.0] - 2026-12-17

### Added

- **Memory search:** the project memory can be searched by words in the terminal's
  `/memory` panel, with `/`, and in the macOS app's memory sidebar, through its
  `Search memory...` field. Both use one rule, `ChatMemorySearchQuery`: the words
  typed (up to 200 characters) must all occur in an entry's content (title and
  `Summary:`), in a tag, or in its category, ignoring case and diacritics; the
  entries keep their order, newest first, archived ones included. The search only
  filters the view, with no ranking and no embedding: it is not `memory.search`,
  and it writes nothing. Both count the result: the panel with
  `Matches: N of M`, the sidebar at the end of its search field (`N entries`
  without a search, `Matches: N of M` with one). `ChatMemorySearchQuery`,
  `ChatMemoryBrowser.page(offset:limit:matching:)`, which pages the entries that
  match it, and `ChatMemoryBrowser.count(matching:)` (`ChatMemoryCount`), which
  counts them, are public for the hosts that browse the memory.
- **Shared terminal and app API:** public types that the terminal and the macOS
  app now share instead of keeping their own copies, so both draw the same
  text, colors, and rules. In `ZenCODECore`: command completion
  (`ChannelCommandSuggestion` and `ChannelCommandCompletion`: the token under
  the cursor, matching, exact-match-first ordering, accepting a suggestion)
  and `TerminalSubAgentSnapshotMailbox.follow(_:updateInterval:sleep:apply:)`.
  In `ZenCODERuntime`: diffs and file changes (`UnifiedDiffClassifier`,
  `UnifiedDiffLineKind`, `FileChangeLineDiff`, `FileChangeDiffRow`,
  `FileChangeArtifactDiff` with its `Evidence`, `FileChangePresentationText`);
  the status line (`StatusLine`, `StatusLineState`, `StatusLineFragment`,
  `StatusLineRun`, `StatusLineVoiceIndicator`, `StatusLineGitSummary`); tasks
  and sub-agents (`StatusRole`, `StatusSummarySegment`, `TaskPresentation`,
  `SubAgentPresentation`, `SubAgentActivity`); memory
  (`ChatMemoryBrowser.delete(ifUnchanged:proceed:)` with
  `ChatMemoryDeleteOutcome`, `MemoryEntry.metadataFields(timeZone:)`,
  `listCreationTime(timeZone:)`, and `metadataLine(...)`); colors (`XTermColor`
  and `XTermPalette`, with `dark` and `light`); Markdown and worktrees
  (`MarkdownPresentation`, `AgentWorktreeManager.keepingInspection(of:)` and
  `inspectionFailureMessage(for:error:)`); tool calls
  (`ToolRenderingPolicy.completionDetail(for:result:elapsed:)`); languages and
  highlighting (`CodeLanguage`, `CodeSyntaxProfile`, `SyntaxTokenizer`,
  `SyntaxToken`, `SyntaxTokenKind`, `SyntaxGrammar`); the shared chat and the
  texts of the channels (`SharedChatReadingBuffer`,
  `AgentSharedChat.Destination.isCurrent(participants:)`, the messages of
  `SharedChatMentionParser`,
  `ChatCommandRegistry.refusalMessageDuringGeneration(forLine:context:)`,
  `ChatSessionNoticeText` for Telegram and the prompt queue, `PromptKeyHint`);
  and safe text and paths (`TextSafety`,
  `PathPresentation.abbreviatedHome(_:homeDirectory:)`, `ChatConsentText`).
  `ToolRenderingPolicy`, `TerminalTelegramCommandAction`, and
  `FileChangeArtifactDiff` were `package` and are now `public`, and
  `TerminalGitStatusSummary` is a `public typealias` of `StatusLineGitSummary`;
  no existing `public` symbol is removed or changes its signature.

### Changed

- Terminal: code blocks are colored by the tokenizer the macOS app uses, so
  both highlight the same, except in a language without a grammar of its own
  (an unknown or missing fence): there the terminal also colors the common
  keywords, types, constants, and `@` attributes, while the app colors only
  strings, numbers, and comments. Strings,
  block comments, `"""` and `'''` strings,
  JavaScript template literals, Go raw strings, and HTML and XML tags and
  comments now continue over several lines. `/* */` is a comment only in the
  languages that have it: not in shell any more, so `ls /*` is no longer
  colored as one, and now in `jsonc`. `#` starts a comment only at the start of
  a line or after a space in shell, Docker, YAML, TOML, and the languages
  without a profile of their own. An apostrophe after a letter does not open a
  string (`it's`). In numbers, `.` counts only before a digit, `+5` is a
  number in data, and non-ASCII digits are not numbers. A Rust attribute
  (`#[...]`, `#![...]`) is colored whole. Data keys with `-` or `.` are colored
  whole. In markup, strings are colored only inside tags, every attribute name
  is colored, and `<!DOCTYPE` and `<?xml` are keywords. In CSS, `--var` and
  `-webkit-x` are one property, `[type=x]` is not a property, and `#abcz` is
  not a color. The live preview of a tool call in the terminal carries the
  state from one line to the next too, so it is colored like the final block.
- Terminal: the languages of a code fence are read as in the app. `fish`,
  `console`, `shellsession`, `hpp`, `h++`, `h`, `cs`, `plist`, `svg`, `xsd`,
  `xslt`, `cjs`, `m`, `mm`, `objcpp`, `golang`, `json5`, and `python3` are
  recognized; `scss` and `less` are colored as CSS; `text`, `plain`,
  `plaintext`, `txt`, `output`, and `log` are not colored, and a `txt` block has
  the header `Code · Text`. Spaces around the language of a fence are ignored.
- Assistant: its recommended instructions now have it record what lets it help
  the user across sessions in its global memory (see below):
  commitments and deadlines the user took on or agreed to, decisions taken with
  the user, the people the user works with and their role, and the reference
  point of recurring work, such as when the last briefing was prepared. It
  records its own short summary, never the content of mail, messages, contacts,
  or notes. Existing profiles keep their instructions; they get the new ones
  from `zen --setup` > **Agents** > `Use recommended instructions`.
- **Breaking:** delegation follows the profile of the session that delegates.
  - The `Assistant`, the system profile of the `generic` role, never
    coordinates sub-agents or a task graph itself: it hands each request to a
    delegated coordinator of any role, created by role. Its `agent.create` has
    only `coordinator`, `profileRole`, `complexity`, `prompt`, `name`, and
    `workingDirectory`, and the runtime refuses any other form. Its prompt has a
    *Delegation through a delegated coordinator* section instead of the roster
    and no *Task workflow policy*, and it neither sees nor runs any `tasks.*`
    tool, so `/goal`, the implementation of an approved `/plan`, and `/review`
    do not work with it.
  - The Assistant's prompt and its `agent.create` contract state that
    `workingDirectory` is the destination folder the request targets, not its
    current working directory, although the two can coincide; it is omitted
    only when the destination is that directory.
  - The Assistant is never delegated to: no roster lists it, `agent.create`
    refuses it by name, and a `generic` role resolves among the custom
    `generic` profiles only.
  - Every other session, custom `generic` profiles and the delegated
    coordinator included, delegates by name: its `agent.create` has no
    `coordinator`, `profileRole`, or `complexity`, and the runtime refuses
    them, so only the Assistant creates a delegated coordinator. A profile
    named by an item must be associated with the delegating session's own
    project, wherever the item works.
  - The delegated coordinator reads the roster of its project, with its
    bindings, instead of the *Delegation by role* section.
  - On a live model, the instructions only add that every sub-agent needs a
    profile with a text-model binding.
  - The Assistant's recommended instructions hand project work to a delegated
    coordinator. An installed Assistant follows the new rules anyway and gets
    the new instructions from `zen --setup` > **Agents** >
    `Use recommended instructions`.
- Assistant: its memory is global, the same in every folder, inside or outside a
  project: `<support>/memory/global/memory.graph.json`
  (`MemoryGraphTarget.global`, chosen by
  `MemoryGraphTarget.forSession(profileID:role:workingDirectory:)`). Its
  `memory.*` tools, its automatic recall, and `/memory` (terminal panel and
  app) address it instead of the memory of the working directory; the global
  graph has no automatic learning. Every other profile, custom `generic` ones
  included, and every sub-agent keep the memory of their working directory. It
  is the folder the Organizer used: an existing one is read again, and the
  Assistant sees its entries without an author, not those the Organizer wrote.
  **Clean memory** lists it as **Assistant memory**, right after the current
  project, and can clean it or delete it (**Delete Assistant memory folder**,
  after `Delete the Assistant's memory folder?`). `ChatMemoryBrowser` gains
  `graphTarget`. The recommended instructions describe the global memory; an
  installed Assistant uses it anyway.

### Removed

- **Breaking:** the last compatibility paths of the `Organizer` agent, which
  9.0.0 replaced with `Assistant`. An installation still at 8.x must first start
  a 9.x release, which migrates it by itself, and only then this one. Removed:
  - `AgentRetiredRoleMigration`, the automatic migration of `agents.json` and of
    the per-project agent selections that ran at the start of `zen`, of
    `zen --setup`, and of the macOS app, and after a backup import; and the
    resumption of sessions saved with the `organizer` agent with the
    `Assistant` profile (`AgentProfileStore.retiredProfileReplacement`): such a
    session now resumes like one whose profile was deleted.
  - The tolerant reading of `"role": "organizer"` as `generic`. It is now an
    invalid role like any other unknown value
    (`AgentProfileRoleDecodingError.invalid`), so the whole `agents.json` is
    invalid: every mode of `zen` except ACP (terminal, Telegram, `-p`/`-f`,
    `--jsonl`, and `zen --ui`) stops with ``ZenCODE is not configured. Run
    `zen --setup` to configure it, then start zen again.`` (with `--jsonl`, as
    the framed error record) and exits 1; ACP still answers `initialize`, and
    every request that would create a session gets `auth_required`;
    `zen --doctor` reports that `agents.json` could not be read. In
    `zen --setup`, **Agents** asks `agents.json exists but is invalid. Rewrite
    it?`: yes starts over from the recommended agents, or from the ones you
    enter, and loses every profile, model binding, and skill of the file; no
    leaves it as it is. To keep them, change `"role": "organizer"` to
    `"role": "generic"` in `~/.zencode/agents.json` by hand, or start a 9.x
    release first, which migrates the file by itself.
  - `MemoryGraphTarget.resolved(profileRole:workingDirectory:)`, deprecated in
    9.0.0; use `MemoryGraphTarget.forSession(profileID:role:workingDirectory:)`.
    `MemoryGraphTarget.global` stays and is no longer deprecated: it is the
    Assistant's memory (see *Changed*).
- The role delegation of the delegated coordinator, replaced by its roster:
  `SystemPromptBuilder.roleDelegationSection(allowedToolNames:roles:missingToolDevelopment:)`
  and the `delegatesByRole` parameter of
  `SystemPromptBuilder.taskOrchestrationSection`.
  `DirectSubAgentRuntime.coordinatorPromptSections` now also takes the
  `snapshot` of the model catalog its roster lists.

### Fixed

- Terminal: a blank line inside a diff hunk is context and is numbered; it used
  to break the numbering.
- Terminal: an empty or whitespace-only blocking reason of a task no longer
  adds an empty separator to its row in the task overview, in the terminal and
  in Telegram.
- Terminal and ZenApp: deleting a memory entry compares its raw content, so a
  change that the sanitized text hides prevents the deletion, as it already did
  in the app.
- Terminal and ZenApp: in paths shown with `~` (consent, worktree, `zen --ui`
  messages, the app), a home directory with a trailing slash is abbreviated,
  and the home `/` no longer abbreviates every path to `~`.
- ZenApp: the token counters of the sub-agent card read as in the terminal
  (`48k` from 10,000, not `48.0k`).
- ZenApp: the colors of the `blocked` (queued) and `pending` (inactive) tasks
  and the `◇` glyph of "waiting" match the terminal, and so does the border of
  the shared chat in the dark theme (xterm 66).
- ZenApp: artifact diffs show a change of the final newline alone, and the
  lines of a patch are classified by their hunk: `+++ x` and `--- x` inside a
  hunk are changes, not headers. Under a line without a final newline, the
  note `\ No newline at end of file` is shown, as in the terminal. The
  `Binary files … differ` and `similarity …` lines of a patch are no longer
  colored as headers; `similarity index` still is one.
- ZenApp: saved sessions with the same date are ordered as in the terminal
  (`session 2` before `session 10`).
- ZenApp: an HTML comment at the start of a Markdown block is hidden and the
  rest of the block is rendered; the header of a `diff-<language>` code block
  reads `Code · Diff · <Language>`; with a full prompt queue and no line
  running, the refusal is the terminal's message.

## [9.1.1] - 2026-12-15

### Added

- ZenApp: select multiple saved sessions in the sidebar and delete them
  with one confirmation. Select All applies only to the filtered list.
- Optional feature `confluence-tools` (`zen --install-features confluence-tools`,
  macOS, Linux, and WSL): read-only consultation of Confluence Cloud through
  eight tools. `confluence.spaces` lists the visible spaces; `confluence.search`
  searches with free text (`query`, escaped) or CQL (`cql`), optionally limited
  to a `spaceKey`; `confluence.read` returns a page, by numeric ID or by a page
  URL of the configured site, as Markdown rendered from Atlassian Document
  Format, with its ID, title, URL, space, and version; `confluence.children`,
  `confluence.ancestors`, `confluence.history`, `confluence.comments` (footer
  and inline), and `confluence.attachments` (listing only, no download) inspect
  a page. Lists return 20 items by default (`limit` 1–100) and print a cursor
  when more are available; a truncated page body says which `offset` continues
  it. The feature reads the Atlassian site, email, and API token stored by the
  Jira tools and never writes or asks for them; the Jira feature does not have
  to be installed when that configuration exists. It sends only authenticated
  `GET` requests over HTTPS to the read API of the configured site, follows no
  redirect, runs no server, and keeps no index. Results mark Confluence content
  as external documentation, not instructions, and error messages never repeat
  a response of Confluence or a credential. It is selected on its own in
  `/tools` and `zen --setup`; existing profiles are unchanged. See
  `Sources/Features/ConfluenceTools/README.md` and
  [Docs/zen.md](Docs/zen.md#confluence-tools).

### Fixed

- `local.exec`: **Always** reuses approvals from the session cache for each
  executable in a pipeline, even when arguments, order, or combinations
  change. Every executable in a new request must still be approved.

## [9.1.0] - 2026-12-13

### Added

- ACP: supports the standard `systemPrompt` (append mode) on `session/new`,
  `session/load`, and `session/resume`, advertised as
  `agentCapabilities.sessionCapabilities.systemPrompt`: `{ "mode": "append",
  "content": [{ "type": "text", "text": "…" }] }`. The text is appended to
  ZenCODE's own instructions for the live session, after a blank line, and
  stays through every recomposition of them (MCP servers, `@Agent` mention,
  model, thinking). It is never saved, so `/sessions` in the terminal loads the
  session without it, and a restore of a session the process does not hold does
  not bring it back: the client sends it again at every open. A restore of a
  session the process still holds replaces it with the one the request
  carries. Any other `mode` (`override` included) or content that is not text
  answers `-32602`, before anything is created.
- ACP: supports the standard `additionalDirectories` on `session/new`,
  `session/load`, and `session/resume`, advertised as
  `agentCapabilities.sessionCapabilities.additionalDirectories`. The session's
  workspace becomes `[cwd] + additionalDirectories`, with `cwd` still the base of
  relative paths: the model is told about the extra roots, and `local.delete`,
  which asks for consent only outside the session's working directory, no longer
  asks for a target inside one of them (the path is resolved, symlinks and `..`
  included, and compared by path components, so anything else still asks).
  The roots are never saved and a restore never brings them back: the client
  sends the complete list at every open, and a restore of a session the process
  still holds replaces them, an omitted list meaning none. A path that is not
  absolute, or a list that is not an array of strings, answers `-32602`, before
  anything is created.
- TUI and ZenApp: `/memory` browses the project memory of the current agent, the
  entries of the graph of the working directory that the selected agent wrote,
  active and archived, newest first. In the terminal it opens a modal panel, drawn
  like the `/subagent`, `/artifacts`, and `/tools logs` ones. Every `/memory`
  line runs while a prompt is generating, as `/artifacts` does: the bare
  command, `/memory context`, and a wrong argument, which answers with the
  usage. The panel shows a list of the entries (a single
  entry opens its detail directly), each with a dot, orange when active and grey
  when archived, its
  summary as wide as the panel, and its creation time, category, and tags below
  it; and, for each entry, its metadata and whole content, never its embedding
  vector. Where the agent's memory tools allow it, `A` archives, `R` restores, and
  `D` deletes the entry shown (`memory.archive`, `memory.restore`, and both
  `memory.archive` and `memory.write`), after a confirmation that only `Y`
  accepts; one entry at a time, never another agent's. It is not the setup
  **Clean memory**, which stays in `zen --setup`. In the macOS app, the bare
  `/memory` and the new **Memory** button of the toolbar, between **Chat** and
  **Artifacts**, show and hide a memory sidebar in the place of the artifacts
  sidebar, also while a turn runs, as `/memory context` and any other argument
  do. It lists the same entries, 30 at a time, reading the next ones as you
  scroll, and follows the changes of the memory while it shows. Each entry is a
  card, collapsed at first, with the same dot, summary, and line below it;
  open, it shows the whole content and the metadata, and **Archive**,
  **Restore**, and **Delete** where the agent's memory tools allow them, by the
  same rule as the terminal's keys and asked again before each write. **Delete**
  asks for a confirmation that names the entry, and refuses an entry that
  changed since it was shown. Without the interactive layout, `/memory` prints
  a read-only index of the newest 50 entries, archived ones included and
  marked. The new public API is `ChatSessionController.memoryBrowser()`,
  `ChatMemoryBrowser`, `ChatMemoryPage`, and `ChatMemoryEntryActions`, and
  `MemoryEntry.fullTitle` is now public. See
  [Docs/zen.md](Docs/zen.md#browsing-project-memory),
  [Docs/memory.md](Docs/memory.md#browsing-entries-with-memory), and
  [Docs/app.md](Docs/app.md#memory-sidebar).
- Several named accounts for the ChatGPT and Claude subscriptions. The models
  stay the provider's: the first configuration of a subscription asks for its
  name, signs in, and selects the models; then setup offers
  `Add another ChatGPT subscription?` (or Claude), which asks only for a unique
  name and a new sign-in, with no model discovery and no model change, also when
  the provider is reconfigured. Each project uses one account per provider, the
  first by default: the new `/subscriptions` command, shown after `/models` in
  the terminal and in ZenApp only when the session's model has two or more
  accounts and no environment credentials, saves the choice in
  `projects/<project key>/subscriptions.json` and uses it from the next turn,
  keeping the conversation, model, agent, tools, and task graph and clearing
  the shown subscription usage. One account's response ids, encrypted
  reasoning, and prompt-cache keys are never sent with another, and a model
  the new account cannot serve fails at the next turn without a replacement.
  `settings.json` stays at version 15: the first account keeps its tokens where
  they were (existing configurations need no new sign-in), and the additive
  `subscriptionAccounts` key holds the names and the further accounts; an
  earlier `zen` that rewrites `settings.json` drops it. See
  [Docs/zen.md](Docs/zen.md#subscription-accounts).

### Changed

- `/sessions memory` is now `/memory context`: it prints the same block, the one
  the last prompt was sent with. `/help`, the terminal's completion, and ZenApp's
  suggestions of `/sessions` no longer list `memory`; the old line still runs.
- TUI and ZenApp: the sub-agent sections show the agent's thinking level after
  its model, separated by `·`: `model: … · High · c:… p:… g:…`. It is the level
  of the binding the agent was created with, and is left out when the binding
  sets none.
- TUI: in the detail of a sub-agent (`/subagent`), of a file (`/artifacts`),
  and of a tool call (`/tools logs`) the header is back at the top of the
  panel, just below its top border, followed by its separator, and stays fixed
  while the transcript, the diff, or the entry scrolls under it.
- TUI: the `/subagent`, `/artifacts`, `/tools logs`, and `/memory` panels keep
  one blank row below their top border and one above their bottom border, in
  the list as in the detail, also while the content scrolls. The header of a
  sub-agent no longer ends with a blank row before its separator.
- ACP: a session no longer opens with the `Agent: … · Model: … · Thinking: …`
  message. Clients showed it as an answer of the agent, again at every restart
  of `zen --acp` (Orca, for example, at every resume). The model and the
  thinking level remain the `model` and `thinking` config options of the
  session, which clients show in their own menus. The line never reached the
  model.
- TUI and ZenApp: while Telegram drives the session, `/artifacts` and
  `/memory` still run, with any argument: the terminal opens the panel and the
  window shows the sidebar, and a line with arguments answers its usual notice
  or memory block. Before, both refused every line but `/telegram`,
  `/telegram off`, and `/exit`. Any other line is still refused with `ZenCODE:
  this session is driven from Telegram. Use /telegram off to take it back.`,
  and ACP is unchanged: it still refuses `/artifacts` and `/memory` then.
  `ChatSessionHost.admitLine(_:in:dormantCommands:)` has a new
  `dormantCommands` parameter, the `ChatSlotAdmission.DormantCommands` option
  set that names the commands of its own a channel keeps while it is dormant:
  `.exit` (`/exit`) and `.browsing` (`/artifacts` and `/memory`, with any
  argument). `/telegram` and `/telegram off` are always admitted, as the lines
  that take the slot back. The default is `.exit`, which keeps the rule hosts
  had before: `/telegram`, `/telegram off`, and `/exit`. The terminal and the
  app pass `[.exit, .browsing]`, and ACP passes `[]`.

### Fixed

- In the TUI and ZenApp, adjacent bold titles in ChatGPT reasoning
  (`**Preparing in-memory smoke test****Checking context-menu disabling**`) are
  separated as the stream grows instead of leaving a literal `****` between
  them. Markdown emphasis, including bold, remains styled in the muted thinking
  tone. Both renderers use the shared `ThinkingMarkdownSource` preparation: in
  the TUI main chat, `/subagent` detail, and overview, and in ZenApp's
  conversation and sub-agent tabs.
- ACP: `session/set_mode` answers `{}`, the `SetSessionModeResponse` of the
  schema, instead of repeating `sessionId` and `modeId` at the root of the
  result, which ACP reserves for the protocol.
- In the TUI, resizing the terminal window while the `/subagent`, `/artifacts`
  or `/tools logs` panel is open no longer garbles the panel, leaves pieces of
  it in the transcript, or disables the terminal layout (`Terminal layout
  disabled (cursor report failed or stale)`), which hid the composer for the
  rest of the session. A panel as tall as the screen was reflowed by the
  terminal, which on Terminal.app then moved the cursor the layout is anchored
  to. The panels are now drawn on the terminal's alternate screen, which is
  never reflowed: a resize only draws the panel again, and closing it shows the
  transcript and the composer as they were, anchored again after a resize. The
  panels now fill every row of the screen.
- An HTTP request no longer fails with
  `connectionFailure("I/O on closed channel")` when the server answers, and
  closes the connection, before the request is written in full: the request
  now goes out in a single write.
- ACP: while Telegram drives the session, `/exit` from the editor is refused
  with the Telegram text instead of reaching the model as a prompt.
- In the TUI, the `/subagent` detail renders the sub-agent's transcript with
  the same code as the main chat, so it no longer drifts from it: a response
  now opens with `💬`, a stray `**` is shown as the main chat shows it, every
  prompt after the first is preceded by the rule between turns, and a
  reasoning block without visible text has no row (it showed `🤔 thinking…`
  alone). Control characters of a response become spaces there, as they
  already did in the reasoning, so they can no longer disturb the panel.
- In the TUI, a bold text glued to the end of a sentence (for example
  `…done.**Next**`) is no longer moved to a new paragraph, neither in the
  responses and the reasoning of the main chat, nor in the `/subagent` detail,
  nor in the live reasoning of a sub-agent: the text is shown as the model
  writes it, as the macOS app does.

## [9.0.0] - 2026-12-12

**This release breaks compatibility.** The
`Organizer` agent and its `organizer` role are replaced by `Assistant`. ZenCODE
migrates `agents.json` and the per-project agent selections by itself at the
first start, but `--agent Organizer` no longer exists (there is no alias):
update crontab entries, scripts, and ACP clients that name it to `Assistant`. See
**Changed**, **Deprecated**, and **Removed** below, and
[Docs/agents.md](Docs/agents.md#assistant-replaces-organizer).

### Added

- The recommended `Assistant` agent (ID and role `generic`), an all-round
  assistant: it answers directly or researches on the web with the `web.*` tools,
  citing its sources; on macOS, with the `macOS` feature installed and enabled, it
  manages the day through the `macos.*` tools (desktop control only when no app
  tool fits, screen streaming only on request); and it delegates project work to
  the profiles of the delegatable roster. Its tools are the `macOS` feature (on
  macOS only), `web-tools`, `memory`, and `sub-agents`. Unlike the `Organizer`,
  which was recommended on macOS only, it is among the recommended profiles on
  every platform, so `AgentProfileStore.defaultProfiles()` returns the same seven
  profiles everywhere. The guide recommends a live voice model with this profile
  for the best experience (`/voice`). New public `AgentProfileStore.genericAgentName`
  and `AgentProfileStore.genericToolNames`, and `AgentRetiredRoleMigration`. See
  [Docs/agents.md](Docs/agents.md#assistant).
- `zen --setup` > **Data management** > **Clean memory**: **Delete global memory
  folder**, offered for the global graph, which no agent uses any longer. It
  deletes `~/.zencode/memory/global/` after `Delete the global memory folder?`
  (default No) with the exact path; no copy is kept.

### Changed

- `/voice` now controls only live voice, and it is offered only while the
  session model is a live voice model. With any other model, in the terminal and
  in the app, it is not in the command menu, in `/help` or in the terminal's
  startup `Commands:` line (it appears when you select a live model), and every
  `/voice` line you type, whatever its subcommand, says `ZenCODE: /voice needs a
  live voice model. Select one with /models: live voice then starts by itself.`
  (in the app, as an error row in the window; the **Voice Mode** and **Pause
  Voice**/**Resume Voice** menu items stay, and **Voice Mode** shows the same
  row). With such a model `/voice off` no longer
  says `Voice: already off.` and `/voice on` no longer ends an earlier `/voice
  off`. With a live model and live voice off, `/voice`, `/voice pause` and
  `/voice resume` still say `ZenCODE: voice mode is off. Run /voice on to start
  it.` Outside the interactive terminal, `/voice on` says `ZenCODE: /voice is
  available only in the interactive terminal.` The summary and the help of
  `/voice` describe live voice, and the macOS app asks for the microphone with
  `ZenCODE listens to the microphone in live voice.` and for speech recognition
  with `ZenCODE turns Telegram voice messages into text.` The public
  `VoiceModeSession.liveModelRequiredMessage` (additive) is the text a host can
  use as the `hiddenMessage` of its own `/voice` descriptor.
- A live model that can delegate (`agent.create` among the session's active
  tools) is now asked, in its instructions, to hand the coordination to a
  delegated coordinator (`agent.create` with `coordinator: true`) instead of
  coordinating the work itself: it puts the whole request in the delegate's
  prompt, supervises it with `agent.wait` and `agent.message`, does not close it
  before it has finished, and sends it new requests with `agent.message` while
  it is active. It creates an ordinary sub-agent only for a short lookup or a
  trivial task (complexity 1-3), when no profile can be the delegated
  coordinator, or when `agent.create` refuses `coordinator: true`. Every agent it
  creates still needs a profile with a text-model binding, since sub-agents
  cannot run on a live model. It is an instruction only: the runtime does not
  force or rewrite the arguments of `agent.create`. A session whose tools do not
  include `agent.create` gets the same instructions as before.
- On Linux, the files that transcribe Telegram voice messages are managed in
  `zen --setup` > **Telegram remote control**, which opens with an introduction
  (the files come from the sherpa-onnx GitHub releases, are checked against
  pinned SHA-256 checksums and are saved in the `voice` folder of the support
  directory; they are removed when setup finishes with Voice messages
  disabled; then their state) and a menu: **Remote control** (the pairing flow,
  unchanged), **Voice messages** (described below) and **Download voice-message
  files**; `Esc` leaves the section. The download takes only the sherpa-onnx
  programs, the Parakeet recognizer and
  the Silero voice activity detector, about 516 MB from scratch, with no Piper
  voice, after `Download <N> MB to transcribe Telegram voice messages?`. It also
  repairs: a file that is there but damaged (not laid out as expected) counts in
  the `<N> MB to download` and is downloaded again, replacing the copy on disk.
  First of all, and even if there is nothing to download or you answer no, it
  deletes the Piper voices and the other files of earlier versions that are no
  longer used from the `voice` folder, and says `Removed the voices and files of
  earlier versions that are no longer used.`; when nothing is to be downloaded
  but such files are still there, its detail reads `installed · files of earlier
  versions to remove`. There is no separate removal item: when setup finishes
  with voice messages disabled, Telegram off included (not when it is
  cancelled), the whole `voice` folder is deleted if it holds anything, with
  `Voice-message files removed: voice messages are disabled.` or, if it
  cannot, `Voice-message files could not be removed: <error>` and setup goes
  on; this holds on every platform and at every setup that ends with voice
  messages off, so it also clears the files of the removed dictation. The
  download acts at once and cancelling setup does not undo it. On macOS the
  section shows the same menu without **Download voice-message files**, after
  the note `Voice messages sent to the paired chat are transcribed on this Mac
  with Apple speech recognition: nothing to download.` In the main menu,
  **Telegram remote
  control** shows `enabled · voice messages enabled`, `enabled · voice messages
  disabled` or `disabled` (on Linux followed by ` · voice-message files:
  installed`, `incomplete download` or `not installed`; a damaged file counts as
  `incomplete download`), and the setup summary ends with
  `Voice-message transcription: disabled`, `enabled`, or,
  only on Linux without the files, `enabled, files not installed`. The errors
  point to the new place: `Voice-message transcription files are not installed.
  Run zen --setup, open Telegram remote control and choose Download
  voice-message files.`, `The <tool> program is required to unpack the
  voice-message transcription files. Install it with your package manager and
  try again.` and `<file> does not contain the expected files. Download it again
  from zen --setup > Telegram remote control > Download voice-message files.`
- The `voice` object of `settings.json` now holds only `enabled`, which turns on
  the transcription of Telegram voice messages and exists only while Telegram is
  active and **Voice messages** is enabled. `voice.macOSVoiceIdentifier`,
  `voice.sendMode`, `voice.sendKeyword` and
  `voice.utteranceSilenceSeconds` are retired, as `voice.language` and
  `voice.maximumSpokenCharacters` already were: they are ignored when the
  settings are read and removed the next time they are saved. The version of
  `settings.json` does not change.
- `zen --setup` > **Telegram remote control** is now a menu on macOS too, where
  it was a sequence of prompts: **Remote control** (Telegram on or off, the bot
  token, the pairing), **Voice messages** and, on Linux only, **Download
  voice-message files**. **Voice messages** (**Enabled** or **Disabled**, the
  `voice.enabled` setting) is the new switch of the transcription of Telegram
  voice messages; it is available only while Telegram is on, and otherwise
  writes `Enable Remote control first: voice messages are transcribed only while
  Telegram remote control is enabled.` **Remote control** keeps that choice when
  Telegram was already on, and enables the transcription when Telegram is turned
  on now. `Esc` on the menu leaves the section and keeps what the visit staged;
  `Esc` inside **Remote control**, **Voice messages** or the download
  confirmation returns to the menu with nothing changed.
- The reply to a Telegram voice note while the transcription is off,
  `AgentVoiceTranscriptionError.notEnabledMessage`, now reads `Voice-message
  transcription is off. Run zen --setup, open Telegram remote control and enable
  Voice messages.`
- The menus of the terminal (`zen --setup` and the chat: `/agents`, `/tools`, the
  task-graph lists, and the others) show other markers. A multiple selection
  shows `( )` and `(x)` instead of `[ ]` and `[x]`; a single selection shows no
  marker, only `>` on the active row, with the other rows aligned. The text of
  the active row is also bold. The keys do not change.
- The **Back** entries are gone from **Data management**, from the action menu
  of a graph of **Data management** > **Clean memory**, from **Telegram remote
  control** and from **Scheduled prompts (ZenCRON)**: `Esc` goes back and does
  exactly what **Back** did. The **Done** entries of the other menus stay: they
  confirm, while `Esc` discards.
- `zen --setup` > **Data management** > **Clean memory** now lists the graphs
  (titled `Clean memory: graphs`) as a multiple selection: `Space` or `X` ticks
  a graph, `A` ticks all, `N` none and `Enter` confirms, and with nothing ticked
  `Enter` takes the graph under the cursor. With one graph the flow is as
  before. With several graphs the action menu is titled `Clean memory: <N>
  graphs`. **Clean up entries** asks the rules and the thresholds once, then
  shows, for each graph (`[i/N] <name>`), its preview and `Apply this cleanup
  to <path>?`: No skips the graph (`Skipped <name>.`), and `Esc` stops the run
  (`Cleanup cancelled.`), leaving the graphs already cleaned as they are.
  **Delete memory folders** leaves out the current project's graph, lists the
  paths, asks once `Delete these <M> memory folders?` (default No) and writes
  `Deleted <path>` for each (with M = 1 the texts are those of a single graph);
  it is offered only when at least one chosen graph can be deleted, and its
  detail says that the current project's graph is kept.
- In `zen --setup` the top border of every menu and prompt now shows, in the
  colour of the border, where it was opened from: `╭─ ZenCODE setup ───╮` on the
  main menu, then the entry that was selected to get there (for example **Data
  management**, then **Clean memory**, then **Clean up entries**). The title
  `ZenCODE setup` / `ZenCODE agents setup` is no longer repeated in the body of
  the prompts, and a menu whose title is the one in the border does not repeat
  it either. The menus of the chat keep the plain border.
- In `zen --setup` the key help of every menu (`↑/↓ move · Enter select ·
  Esc/Q cancel`, or the multiple-selection one) is no longer a line of the
  body: it is drawn on the right of the bottom border, in the colour of the
  border (`╰─── ↑/↓ move · Enter select · Esc/Q cancel ─╯`), cut with `...`
  when the terminal is too narrow. The body of every setup menu and prompt now
  always opens with a blank line under the top border. The menus of the chat
  keep the key help in the body.
- In the macOS app, switching tab (to a sub-agent or back to the conversation)
  no longer stops the answer that live voice is speaking. Esc in the
  conversation, a change of session or of window, and `/voice` stop it.
- **Breaking:** the `Organizer` is migrated to `Assistant` automatically, once. At
  the start of `zen` (every mode, `zen --ui` included), of `zen --setup`, and of
  the macOS app, and after **Data management** > **Import backup**,
  `AgentRetiredRoleMigration` rewrites `agents.json` at JSON level, under the
  manifest lock, so keys ZenCODE does not read are kept: the system `Organizer`
  (ID and role `organizer`) becomes the recommended `Assistant` in place (its `id`,
  `name`, `instructions`, `symbolName`, `readOnly`, `role`, and `tools` take the
  recommended values; its model bindings, default binding, and skills are kept),
  except that, when another profile already has `generic` or `Assistant` as its
  ID or name, the `Organizer` is removed and that profile is kept; a custom
  profile with the `organizer` role only gets the `generic` role. The per-project agent
  selections (`projects/<project key>/agents.json`) that name `organizer` name
  `generic` instead, unless a profile still has the `organizer` ID; if they
  cannot be rewritten, `agents.json` is left as it was and the migration is
  retried at the next start. A manifest with no `organizer` role is never
  touched. After the commit ZenCODE prints one message on standard error, once:
  what became of the `Organizer`, the custom profiles whose role changed, and
  that these agents now use the memory of the folder they are started in, no
  longer list known projects, and delegate by profile, with the path of the
  global memory that is no longer read and the reminder to update any
  `--agent Organizer` reference to `--agent Assistant`. An edited `Organizer` loses
  its instructions and tools: they become the recommended ones.
- **Breaking:** `--agent Organizer`, `/agents Organizer`, `/cron add -agent
  Organizer`, and an ACP agent named `Organizer` now fail as an unknown agent
  (`Unknown agent 'Organizer'. Available agents: …` in the terminal and in the
  headless modes), like any other unknown name, once the migration has run. There
  is no alias. A crontab entry that still names it fails at every run: update
  crontab entries (`/cron remove <n>`, then `/cron add -agent Assistant …`),
  scripts, and ACP clients to `Assistant`.
- The bundled binding presets (`binding-presets.json`) have a `generic` block
  where they had an `organizer` block, with the same model bindings, so the
  profile `generic` gets its bindings from them.
- Every session now uses the workspace memory graph of its working directory for
  its `memory.*` tools and its automatic recall, whatever the role of its
  profile, `Assistant` included. `<support>/memory/global/` is neither read,
  written, nor migrated: it stays until you delete it. A session of the former
  `Organizer` no longer lists `Known projects`, delegates through the roster of
  its project's profiles instead of by role, and its `agent.create`
  `workingDirectory` is again a directory inside its own working directory.
- A manifest that had no `Organizer` (for example on Linux) is not changed by the
  migration: it gets `Assistant` by regenerating the recommended profiles in
  `zen --setup` (which replaces the whole list) or by adding a profile with the
  `generic` role. In setup, **Use recommended instructions** works for `Assistant`
  on every platform.
- A saved session whose agent was the `Organizer` (`organizer` as its agent ID)
  resumes with `Assistant` once no profile has the `organizer` ID, in the
  terminal, in ACP, and in the app. Saved sessions are not rewritten, and the
  chat controller composes the system prompt anew instead of reusing the one
  saved for the `Organizer`.
- The global `~/.zencode/AGENTS.md` created when missing holds again the
  **Global Operating Rules** section, and no longer the **Commands** section
  with the Xcode guidance (now in the `xcode.*` tool descriptions). An existing
  file is never rewritten: edit it by hand to add the rules or drop the Xcode
  lines.
- The terminal, the app, and Telegram read `AGENTS.md` (global and project), the
  delegatable profiles, the default model and thinking, and the tool catalog
  once per session, as ACP does, not at every turn: a changed file used to
  recreate the session and lose the provider's prompt cache. The files are read
  again only in a new or loaded session or when you change the project's
  profiles; changing agent, model, or thinking updates only those, changing
  tools only the tool list, and a feature enabled or disabled in the same
  process applies from the next turn. New public `AgentStandalonePromptFiles`
  and `promptFiles:` parameter of `AgentStandaloneSystemPrompt.promptSections`
  and `AgentSessionComposition.standardPromptSections` (`nil`, the default,
  reads the files as before).
- The terminal, the app, and Telegram no longer put the active approved plan's
  progress (goal and point statuses) in the dynamic context: the same text goes
  with the prompt of a normal or `/goal` turn, only when it changed since the
  model last received it, and stays with that prompt in the history. Every
  status change used to change the context, recreate the session, and lose the
  provider's prompt cache. `/plan` and `/review` turns, ACP, and headless runs
  receive none; a live voice link no longer receives it when attached. The
  progress is sent again after a compaction that removed its prompt, after a new
  or loaded session, and when a plan follows a completed or cancelled one. Saved
  sessions keep their format. New public
  `ChatTurnRequest.includesActivePlanProgress` (default `false`; a channel sets
  it to receive the progress),
  `ChatSessionChannelHooks.turnsIncludeActivePlanProgress` (default `true`;
  `false` for ACP), and `TerminalChat.currentSessionConfiguration(allowedToolNames:)`.
- Less repeated work per turn: a `local.exec` command found allowed in
  `permissions.json` is remembered for the session instead of re-reading the
  file at every call; the Git repository root is looked up once per working
  directory; the tool schemas sent to the model, Anthropic's tool estimate, and
  DS4's tools prompt are built once per tool set instead of at every request.
  The requests sent are unchanged. `DirectToolDescriptor` is now `Equatable`.
- Automatic memory recall does far less tokenizing. The tokens of each memory
  entry are kept in process by the bounded `MemoryTokenizationCache` (by
  default 32,768 texts and about 32 MiB, least recently used evicted first;
  nothing is written to disk), so an unchanged entry is not tokenized again by
  the lexical fallback that runs beside the full recall, by the next turn, or by
  `memory.search`; when the two recall branches start cold together, each entry
  is tokenized once. `MemoryTokenizer` also classifies ASCII text by byte
  instead of through Unicode properties, producing the same tokens. On a
  500-entry graph of about 1 MB, building the BM25 corpus drops from about
  150 ms to about 12 ms when cold and under 1 ms when cached. Rankings, scores,
  and recalled entries are unchanged.
- Remote requests reuse their connections. The HTTP transport keeps idle
  HTTP/1.1 keep-alive connections for reuse (up to 4 per endpoint and 16 in
  all, each for at most 20 seconds of inactivity, closed at shutdown) instead
  of opening a new TCP and TLS connection for every request, and no longer sends
  `Connection: close`. Every model round and embedding request after the first
  saves the connection setup (about 60-180 ms measured). A connection is reused
  only after a response read to its end and still open; OpenAI-compatible and
  ChatGPT streams read what follows their final event for at most 200 ms
  (64 KiB) so their connection can be reused. No request is ever retried.
- Each Anthropic subscription round sanitizes, converts, and encodes the
  conversation once instead of twice, and measures it for compaction once
  instead of up to three times. The bytes sent, the context estimates, and the
  compaction decisions are unchanged.
- The automatic memory recall of a turn starts when the turn starts, alongside
  the session preparation, instead of after it.
- Automatic project-memory consolidation no longer delays the end of a turn: it
  runs after the answer is returned and the turn has ended. The next turn of the
  same session waits for it (cancelling that turn cancels it too), closing or
  resetting the session cancels it, and shutting down waits for it. Its model
  request is limited to 8 seconds, and the built-in authorizers approve its
  write at once. `zen -p`
  prints its text before it; `--jsonl` still writes its success record after it,
  as part of the teardown.
- Headless runs (`zen -p`, `-f`, `--jsonl`, scheduled prompts) write the recall
  maintenance of their turn in the background right after the recall, while the
  model answers, instead of rewriting the memory graph during the teardown.
- When the in-process DS4 engine starts, the chat now shows `Starting DS4:`
  followed by the exact `key=value` options the engine is opened with, in
  order (for example `glm_mtp=1` when MTP is on, with `context_size`), so you
  can check the parameters of the run. The line also appears when the open
  fails.
- ZenCODE no longer passes `session_count` to the DS4 engine, so DS4 sizes its
  memory for one session, as `ds4-agent` does when you launch it by hand. The
  engine shim moves to ABI v4, without the `session_count` engine option, so
  rebuild the DS4 engine library once (`zen --setup` > **DS4 local runtime
  (in-process engine)** > **Rebuild the DS4 engine**, or the command shown when
  the model loads). The `engineSessions` key of a model's `ds4Runtime` is
  retired: a settings file that still has it loads, the value is ignored, and
  it is dropped on the next write, and setup no longer asks for it. ZenCODE
  keeps at most 2 live DS4 sessions (a fixed limit, not passed to the engine).
  The `engineSessions` member of `AgentDS4RuntimeManifest` and
  `AgentDS4RuntimeTuning`, their `defaultEngineSessions` and
  `engineSessionsRange` constants, and the `invalidEngineSessions` case of
  `AgentDS4RuntimeConfigurationError` are removed with it.
- The TUI now shows the assistant's answer while it is generated, as it already
  showed the thinking, instead of writing it all at once when the turn ends.
  Each text block is trimmed as the final answer was (no blank lines before the
  `💬` bubble or after its last line), and the end of the turn no longer writes
  the answer again: it writes `Done.` when the turn ends right after a tool.
  The table of a plan the turn completed now appears after the answer instead
  of before it. A turn adopted from Telegram streams from the point it moved,
  and `/telegram on` during a turn closes the block the terminal was streaming,
  so the catch-up of `/telegram off` repeats the block in progress as a block
  of its own. Live voice turns still write each block when it ends.
- The CI now runs 2 macOS jobs per run instead of 4, so that the macOS Release
  gate fits within the 5 concurrent macOS jobs of a GitHub Free account, and
  because GitHub cancels a macOS job that does not get a runner within 15
  minutes (actions/runner-images#15291), so fewer jobs mean fewer chances of
  being cancelled with "The job was not acquired by Runner of type hosted". The
  standalone features are checked one after the other in a single macOS job
  (`standalone-features-macos`) instead of one job each; the Linux matrix is
  unchanged, and `Scripts/FeatureCIMatrix.swift` now takes
  `--platform linux|macos` and `--format json|tsv`. The per-feature checks live
  in `Scripts/ci-standalone-feature.sh`. The macOS checks of ZenCRON (tests,
  build, and `--zencron-version` output) and the build of ZenApp are steps of
  the `macos` job; the `zenapp-package` job no longer exists, and
  `zencron-package` runs on Linux only.

### Deprecated

- `MemoryGraphTarget.global` and
  `MemoryGraphTarget.resolved(profileRole:workingDirectory:)`: no session
  addresses the global graph any more, and `resolved` always returns the
  workspace graph of `workingDirectory`, whatever the role. They stay source
  compatible and will be removed in a later compatibility release.
- The tolerant reading of `"role": "organizer"` as `generic` in `agents.json`
  and the mapping of saved sessions with the `organizer` agent ID to the
  `Assistant` profile
  (`AgentProfileStore.retiredProfileReplacement(forSavedAgentID:in:)`), with
  `AgentRetiredRoleMigration` itself: legacy paths of this migration, to be
  removed in a later compatibility release (Migration Rule 7 in
  [Docs/architecture.md](Docs/architecture.md)).
- `TerminalChat.currentSessionConfiguration(allowedToolNames:includesActivePlanProgress:)`:
  the plan progress is no longer part of the session configuration, so the
  parameter has no effect; use `currentSessionConfiguration(allowedToolNames:)`.
  Source compatible; to be removed in a later compatibility release.

### Removed

- The dictation voice mode, in the terminal and in the macOS app: speech
  recognition from the microphone, the answers and the comments read aloud with
  macOS system voices and Piper voices, the dictated prompt draft, the Send mode
  (after a pause, or on a word), the voice instruction added to each turn, the
  reading of the comments of sub-agents, the voice dialogue of the live agent
  chat, and the choice of the macOS system voice. Live voice and the
  transcription of Telegram voice messages stay.
- The **Voice mode** section of `zen --setup`.
- **Breaking (outside the Chat API):** the public voice API of `ZenCODERuntime`
  for dictation is removed, without deprecated shells. `VoiceModeSession`: `init(makeController:)` and
  `ControllerFactory`, `turnInstruction()`, `speakCommentary`,
  `turnDidEnd(finalAnswer:)`, `handleUtterance`, `handleSharedChatMessages`,
  `answerDeadlineElapsed`, `dictationEnded(through:)` and `answerTimeout`;
  `setHost` and `targetDidChange` lose their `announcingMessagesSince`
  parameter. `VoiceModeSessionHost`: the requirements for dictation and for the
  shared chat. The types `VoiceModeUtterance`, `VoiceModeDictatedInput`,
  `VoiceModeSpeechRendering`, `VoiceModeOptions`, `VoiceModeSendKeyword` and
  `VoiceModePlatform`. `VoiceModeController`: `speak`, `setAwaitingShortAnswer`,
  `discardDictation`, `languageCode` and `isRealtime`. `VoiceModeCallbacks`: the
  fields `utteranceRecognized` and `dictationChanged`.
  `AgentVoiceSettingsManifest`: the properties and `init` parameters
  `macOSVoiceIdentifier`, `utteranceSilenceSeconds`, `sendMode` and
  `sendKeyword`, and the `SendMode` enum. What stays is `VoiceModeSession()`,
  `init(makeRealtimeController:)`, `RealtimeControllerFactory`, `host`,
  `setHost(_:followingSessionModel:)`, `followSessionModel(sessionChanged:)`,
  `targetDidChange()`, `handleCommand`, `resume`, `stop()`, `interruptPlayback`,
  `speakingChanged` and `state`/`stateUpdates()`; the host requirements for
  texts, lifecycle (`voiceModeDidStart`/`voiceModeDidStop`), live voice and
  `voiceModeDeliverSpeakingChanged`; and `AgentVoiceSettingsManifest(enabled:)`.
- **Breaking:** the `Organizer` role and profile. `AgentProfileRole.organizer`
  (a manifest that still says `"role": "organizer"` is read as `generic` and
  migrated, see Deprecated), `AgentProfileStore.organizerAgentName` and
  `AgentProfileStore.organizerToolNames` (replaced by `genericAgentName` and
  `genericToolNames`), and the three role flags `AgentProfileRole.usesGlobalMemory`,
  `delegatesByRole`, and `worksAcrossProjects`. The recommended profiles no
  longer include an `Organizer`.
- **Breaking:** the known projects. A session no longer records its folder in
  `<support>/projects/<project key>/project.json`, and nothing reads that file
  or lists `Known projects` in a session context: the files that earlier
  versions wrote stay on disk, unused, until you delete them. Public API
  removed: `KnownProject`, `KnownProjects`, `KnownProjectResolutionError`,
  `SystemPromptBuilder.knownProjectsSection(_:)`, and the `knownProjects:`
  parameter of `AgentStandaloneSystemPrompt.promptSections`,
  `AgentSessionComposition.standardPromptSections`, and
  `AgentSessionComposition.appProvidedPromptSections`.
- **Breaking:** the `project` argument of the memory tools, which let the
  `Organizer` read another project's memory. `memory.read`, `memory.search`,
  `memory.get`, `memory.write`, `memory.update`, `memory.archive`, and
  `memory.restore` refuse it, with `<tool> does not accept project: reading
  another project's memory was removed. Omit project to use the memory of your
  working directory.`; an absent or `null` `project` is accepted, and no
  descriptor advertises it. The global memory graph is no longer used by any
  session (see Deprecated).
- **Breaking:** `DirectSubAgentRuntime.parentProfileRole`, the `delegatesByRole:`
  and `worksAcrossProjects:` parameters of
  `SystemPromptBuilder.standalonePromptSections`, and the `worksAcrossProjects:`
  parameter of `SystemPromptBuilder.taskOrchestrationSection` and
  `SystemPromptBuilder.roleDelegationSection`. `agent.create` takes no known
  project as `workingDirectory` any more: it is a directory inside the
  coordinator's own for every profile.
- **Breaking:** `LaunchFolderProjects`,
  `SystemPromptBuilder.launchFolderProjectsSection(_:)`, and the deprecated
  `launchFolderProjects:` and `listLaunchFolder:` overloads of
  `AgentStandaloneSystemPrompt.promptSections`,
  `AgentSessionComposition.standardPromptSections`, and
  `AgentSessionComposition.appProvidedPromptSections`, deprecated since 8.0.0,
  removed with this major version. `AgentStandaloneSystemPrompt.promptSections`
  keeps its `selectedAgentRole:` parameter, which no longer changes the prompt.
- `Docs/organizer.md`: the `Assistant` agent is described in
  [Docs/agents.md](Docs/agents.md#assistant), with no guide of its own.

### Fixed

- In the TUI, with a live voice model (Gemini Live, OpenAI or xAI realtime),
  opening, switching or closing the `/subagent` detail, or replacing it with
  the `/artifacts` panel, no longer stops the answer the model is speaking:
  `Esc` inside a panel only closes it (or goes back to its list), and `Esc`
  outside a panel still stops the model.
- A background `local.exec` job (`background: true`) whose command redirects or
  closes its output (for example `server > log 2>&1`, `nohup`, or a daemon) no
  longer keeps two CPU cores busy for as long as it runs: its output readers
  stop once the pipes reach end of file (or a read fails), and a read no longer
  zero-fills a 64 KiB buffer each time.
- Cancelling a turn while its automatic memory recall is running now returns at
  once instead of waiting for the recall (up to the 6-second semantic limit); the
  cancelled recall records no maintenance and does not count as a failure.
- With Qwen4-35B on the in-process DS4 engine, `--mtp` (`mtp: true`) now
  speeds up generation as much as it does in `ds4` and `ds4-agent`. ZenCODE
  sampled without top-k, so every draw went through the whole vocabulary on
  the CPU, and exact MTP sampling makes up to three draws per draft. It now
  uses top-k 20 for this model, the same default as `ds4-agent`. Temperature
  and top-p do not change, and a `topK` set in the model's generation
  parameters still wins. On an M5 Max, MTP generation went from about 84 to
  about 104 tokens/s.

## [8.1.0] - 2026-12-09

### Added

- Three optional features are now bundled for macOS and Linux: `github-tools`
  for GitHub issues, pull requests, Actions, and releases; `gitlab-tools` for
  GitLab issues, merge requests, pipelines, and releases; and `debug-tools`
  for interactive debugging over the Debug Adapter Protocol.
- Optional usage statistics, off by default (`zen --setup` › **Usage
  statistics**): each model request whose stream completes adds its requests,
  tokens, and times to the totals of its day, provider, and model (no prompt or
  answer is stored); `/stats [today|week|month|all]` shows them. They are
  appended, as `"v":1` delta lines safe for concurrent processes, to
  `~/.zencode/usage/usage-YYYY-MM.jsonl`; Data management › **Clean usage
  statistics** deletes old months.
- `zen --setup` › **Diagnostic logging** sets the minimum level (off by default)
  of the redacted diagnostics written to the system log. Both settings are
  additive `settings.json` keys (`usageStatisticsEnabled`, `diagnosticLogLevel`;
  manifest version 15) that older versions ignore, though one that rewrites the
  file drops them. `zen` and the app apply them once at startup; an embedding
  host calls `AgentRuntimeSettingsApplication.applyPersistedSettings()`.

### Changed

- In the terminal, the frame of the shared-chat reader and its key hints
  (`↑/↓ scroll · ←/→ message · Home/End first/last`) now take the same colour
  as the `Chat · i/N` title in the dark theme too, instead of a different
  slate blue. The light theme already used a single colour.

### Removed

- **Breaking (outside the Chat API):** tool calls are no longer written to the
  system log: no records under the Unified Logging subsystem `com.zencode.zen`,
  category `tool-execution`, on macOS, and no syslog or systemd journal records
  (tag `zen`) on Linux/WSL, so a Console search or a `journalctl` query on them
  finds no new calls. The terminal's `/tools logs` now shows the in-memory
  history of the current session instead, and opens at once: only the calls of
  the running process (kept across model, agent, and working-directory
  changes), the latest 100 of each of the 32 sessions written most recently,
  those of its sub-agents included, also once they ended. The history exists
  only in the interactive terminal: headless runs, Telegram mode, ACP, the
  macOS app, and embedding hosts record no tool call. Nothing of it is written
  to disk. The opt-in diagnostics (`diagnostics-*` categories) are unchanged.
- The macOS app's `/tools logs`, which opened Console.app, is removed: the
  command now answers that it is not available in the app, and `/tools` no
  longer completes `logs` in the composer. Tool calls stay visible in the
  session window, each with its status, duration, and error.
- **Breaking (outside the Chat API):** `ZENCODE_LOG` is removed and ignored;
  `zen --doctor` warns while it is set. Choose its level (`debug`, `info`,
  `warning`, `error`; an unrecognised value meant `info`) in `zen --setup` ›
  **Diagnostic logging** and unset the variable. API:
  `ZenLoggerConfiguration.resolve(environment:)` and
  `ZenLogger.previewConfiguration(environment:)` are removed in favour of
  `ZenLoggerConfiguration(settingsLevel:)`; `configure(nil)` now means off.

## [8.0.3] - 2026-12-08

### Added

- `swift-tools` can locate Swift declarations (`swift.definition`) and uses of the same symbol (`swift.references`) in a SwiftPM compiler index. Both are read-only and do not require SourceKit-LSP.

- `zen --setup` > Providers and models > **Configure live voice for
  \<provider\>** now shows, before the voice menu, the provider's official page
  where you can listen to the voices: Google AI Studio for Gemini (it needs a
  sign-in with a Google account), OpenAI.fm for OpenAI and the table of voices
  of the xAI documentation for xAI. It is a line of text with the link: the
  setup plays no audio and does not open the browser. A custom endpoint has no
  such page and shows nothing.

- `VoiceModeSession.resume()` resumes a paused voice mode on command, the same
  path as `/voice resume`; a host app can call it from a button.

### Changed

- Live voice that stays quiet for 5 minutes now pauses itself instead of
  stopping. Before, the idle timeout failed the controller: it closed the
  provider connection and ended the audio, and `/voice on` was needed to start
  again. Now only the audio is suspended, as with `/voice pause`: the microphone
  is released, the status shows the paused state, and voice mode stays on. The
  connection with the provider stays open, so the tools the live model started
  and the agents they run are not interrupted and their results still reach the
  conversation; what the model says while paused is not read aloud.
  `/voice resume` (or a bare `/voice`) listens again and the 5 minutes start
  over. A pause for inactivity leaves no opt-out: only an error stops live voice
  by itself now. A controller reports such a pause through the new
  `VoiceModeCallbacks.autoPaused`.

- **Breaking (outside the Chat API):** `/feature <goal>` now creates a feature,
  and the creation wizard of `/feature` is gone, in the terminal and in the
  macOS app. Before, a bare `/feature` asked
  for the goal, the template, the id, the names, and the transport of an MCP
  bridge, scaffolded the package itself, and handed a prompt to the Builder.
  Now anything after `/feature` that is not a subcommand is the goal: the
  command asks nothing, scaffolds nothing, and runs a prompt at once that tells
  the Builder to check `feature.list` for an existing feature first, choose the
  id, the names, the tool name, and the template itself, scaffold a disabled
  draft, implement it, run `feature.validate` and `feature.build`, and call
  `feature.enable` only after both succeed. A bare `/feature` lists the features
  and prints the usage, interactive or not, instead of starting the wizard. The
  subcommands (`list`, `ls`, `status`, `reload`, `edit`, `modify`, `update`,
  `promote`, `enable`, `disable`, `delete`, `build`, `validate`) are unchanged
  and win over a goal: a goal that starts with one of those words, for example
  `build` or `list`, runs that subcommand, and an unknown word is no longer
  refused with "unknown /feature command" but taken as the start of a goal.
  `TerminalChat.featureCreationPrompt(goal:)` is the new prompt;
  `featureImplementationPrompt`, `featureMCPRepairPrompt`,
  `renderFeatureDraftCompletion`, and `renderFeatureWizardCompletion` are
  removed. An MCP bridge is no longer built, enabled, and selected for the
  session right after its scaffold: it is a disabled draft like any other
  feature, validated, built, and enabled by the Builder, and you expose it with
  `/tools`, so the automatic selection in `/tools` that the wizard gave a bridge
  is lost. Credentials are still refused where they were checked before:
  `feature.scaffold` rejects an endpoint URL with embedded credentials and
  non-empty `environment` or `env` values.

- When the model lacks a capability that none of its tools provides and the
  project sees a delegatable profile with the `builder` role, it no longer
  answers just that it cannot do it: it ends its reply with a short question
  asking whether you want a new feature developed, and delegates the
  construction to the Builder after you agree, or at once when you have already
  asked for such a tool. A sub-agent asks its coordinator with `agent.message`
  instead. It offers the feature only when its tools really cannot do the work.
  Before, the prompt let the model delegate it on its own initiative and only
  for a durable capability, and the model often settled for saying it could not.
  The conditions (`sub-agents` in the session, a delegatable Builder associated
  with the project), the exposure of the generated feature, and the security
  implication are unchanged.

### Fixed

- A delegated coordinator can now be created when the session already has a
  task graph, so it can actually delegate. Before, `agent.create` with
  `coordinator: true` was refused with "Task graph '…' is active" whenever the
  root had an active graph or a current draft. The root's task workflow policy
  asks it to create that graph first, so the delegate was never created. The
  root then fell back on an ordinary sub-agent bound to a task, which by rule
  cannot create sub-agents. Now the delegate takes the graph over: it reads it
  with `tasks.list` and assigns its tasks with `agent.create` and `taskID`.
  Creation is still refused while a task attempt is in progress, because its
  agent or direct work belongs to the root and the delegate could neither wait
  for it nor close it. It is also refused while a `/goal` workflow graph that
  the root drives is still open, and while another sub-agent without a task is
  open. Every other sub-agent, including the ones the delegate creates, still
  needs a `taskID` while a graph is active.

- A Gemini Live session whose prepaid credits or quota are depleted now says so:
  the provider closes the WebSocket with code 1011 right after the setup and a
  reason such as "Your prepayment credits are depleted", which was shown as
  "Gemini reported a server error. Try again shortly." and is now reported as
  "Gemini reports that the quota or billing limit has been reached. Check the
  plan and billing details." The close reason is only matched against a fixed
  list of tokens and is never kept or shown. The match applies to the close of
  every live provider. Trade-off: a close frame has no status code, so a rate
  limit that closes the socket with 1011 and a text that names the quota (for
  example the standard text of a Gemini 429) is reported as a quota too, and the
  user is told to check the plan and billing instead of to wait a moment, while
  the `error` message of a 429 is still a rate limit. Contract tests now pin the
  Gemini Live thinking levels, the blocking behavior of the tools and the quota
  reporting.

- A Gemini Live model in the fast mode (`/think` `off`, `minimal`, or no level),
  such as the Organizer's `gemini-4-live`, no longer stops after its first tool
  call: its tools are now declared blocking (`BLOCKING`), so the model waits for
  each result before it goes on. Before, `gemini-4-live` ran them as
  non-blocking and closed the turn while the tool was still running, so the
  result never reached it and a multi-step request (for example `agent.create`
  followed by `agent.wait`) ended after its first step.

## [8.0.2] - 2026-12-08

### Added

- `zen --setup` > Providers and models asks for the voice of each live model
  ("Configure live voice for <provider>"): the 30 preset voices of Gemini, the
  10 of OpenAI and the 28 of xAI, or any other voice ID for a custom or cloned
  voice. On custom OpenAI Realtime-compatible endpoints, such as local servers,
  it asks for the voice ID and for the input transcription model too (for
  example `whisper-1`). The choices are saved in the model's
  `generation.overrides` (`realtimeVoice`, `realtimeInputTranscriptionModel`),
  apply when the live session connects, and `-` goes back to the default;
  existing settings keep the provider's default voice.
- Gemini Live models think at the `/think` level: `low`, `medium` and `high`
  (`xhigh` and above count as `high`) let the model reason in the background
  while it talks, with intermediate phrases and non-blocking tools, and its
  reasoning summaries appear in the chat as thinking, in typed and voice turns,
  and are saved with the session. `off` and `minimal` keep the fast mode.
  Changing the level reopens the live connection, which receives the
  conversation so far as a summary. See [Docs/voice.md](Docs/voice.md#thinking-gemini).
- DS4 recognizes Qwen4-35B-A3B (`download_model.sh qwen4-35b-q4k`,
  `gguf/Qwen4-35B-A3B-Q4_K-Routed-BF16.gguf`): `zen --setup` shows it as
  "Qwen4 35B A3B Q4" and assigns the API model id `qwen4-35b-a3b` without
  asking for it, and `qwen4-35b-a3b` is also offered when the id of an
  unrecognized GGUF is asked.

### Fixed

- `zen --setup` no longer lists the DS4 vision encoders and DSpark support
  models (for example `DeepSeek-V4.1-Flash-Vision.gguf`,
  `GLM-5.3-Flash-Vision-Encoder.gguf` and
  `DeepSeek-V4-Flash-DSpark-support-0731.gguf`) among the GGUFs to add as
  models, so they cannot be selected as a model by mistake. They are still
  offered as vision projector and DSpark support model of a model.
- The `/think` level of a Gemini Live model was ignored: the session always ran
  in the fast mode (MINIMAL) and no reasoning appeared in the chat.
- `figma.get_screenshot` no longer attaches images that model providers
  reject: a render over 4096 px on a side, 2048x2048 px in area, or 3.5 MB
  (for example a long page beyond OpenAI's 30,000-patch limit) is rendered
  again by Figma at a lower scale, and the result names the scale used. A
  node too large even at scale 0.01 fails with an error instead of making
  every later request of the conversation fail. JPEG renders now report their
  size too.

## [8.0.1] - 2026-12-07

### Fixed

- The Features menu of `zen --setup` names the macOS feature `macOS`, no
  longer `Macos`, in the "Update installed" section and wherever the name is
  derived from the feature ID. Installing or updating the feature also writes
  `macOS` as its name, so the "Generated" section no longer turns into `Macos`
  after an update.

## [8.0.0] - 2026-12-07

### Added

- Local unified macOS features can expose `macos.run` with the same desktop
  approval policy as `desktop.run`. A persistent feature can check that the
  host applied this gate to the current call; old hosts provide no such signal.

- Gemini Live, OpenAI Realtime, xAI Grok Voice, and OpenAI Realtime-compatible
  endpoints configured as custom providers are recognized as live models and
  answer written prompts over a live WebSocket session with session tools,
  whose outputs reach the model cut to 16,000 characters, JSON included. The
  provider still generates the spoken answer to a written prompt, which
  ZenCODE plays only while live voice runs and otherwise discards, so a
  written prompt can cost as much as a spoken one. A prompt typed while a voice
  answer runs waits for it, and after 30 seconds fails with
  `The live voice answer is still running; send the prompt again when it ends.`
  Sub-agents cannot use a live model.

- Live models start live voice automatically in the interactive terminal and in
  the macOS app: talk to the model, hear its answer, and use session tools with
  the consent of the terminal or of the window. Speaking over an answer that
  still plays interrupts it at once, also when the provider has already
  finished sending it, unless the microphone is suspended during the reading
  (macOS without echo cancellation, Linux, WSL), where only `Esc` interrupts
  it; `Esc` also stops the generation of the answer (not with Gemini Live,
  which cannot cancel one: the rest is dropped). The model forgets the part of
  an interrupted answer you did not hear (OpenAI, xAI, and custom endpoints;
  Gemini keeps only what it had sent). After a reconnection in the middle of an
  answer, the queued audio finishes, the microphone listens again, and the
  5-minute idle timeout counts again; what was already said stays in the
  conversation.

- `/voice off` is kept with live voice: live voice that you switch off (also
  when it was already off), or that stops by itself after the idle timeout or
  an error, does not start again after `/sessions new`, `/tools`, a change of
  agent, a model preload, or a window change on the same model. `/voice on`
  starts it, and so does selecting another live model; a text model in between
  does not cancel the choice.

- Live voice turns are chat turns. A saved session that you load shows them
  like typed turns (the phrase you said, the answer, the tool calls with their
  result), they enter the checkpoint tree, and after a change of agent or
  `/models` the turns made only by voice stay in the model's context; a voice
  turn without a phrase of yours merges visually with the previous turn once
  the session is loaded. File changes made by voice show live as artifacts and
  in `/artifacts`, the turn ends with the `Summary` in the terminal and in the
  app, and `/undo` also reverts the last voice turn. Voice tool calls update the
  active plan and the task graph; in the terminal, a voice turn that completes
  the approved plan prints the `Plan status` table like a typed one, while the
  app shows it for neither. Each voice turn checks the worktree when it starts,
  and each voice tool waits for the baseline of the files before it runs.

- Live voice is available on Linux and WSL using `parec`/`pacat` or, on native
  Linux, `arecord`/`aplay`; WSL requires WSLg.

- macOS app: live voice follows the active window and its model, using that
  window's tool consent. A window that becomes active on a live model starts
  live voice, whichever window it comes from and whether its model was loaded
  before or after; a window on a text model starts nothing and leaves a
  dictation in progress running, while a live window replaces the dictation
  with live voice. A `/voice …` line typed in a window that is not active makes
  it active without starting live voice first.

- Known projects: a session opened in a folder records it, for any agent but
  the Organizer, in `~/.zencode/projects/<project key>/project.json`
  (`{"paths": [...], "version": 1}`), next to the project's `agents.json`, which
  is unchanged. The support directory, temporary directories, and anything
  inside them are never recorded, and writing is best effort. The known projects
  are those paths and the `workspacePath` of every `agents.json`, only the
  folders that still exist, sorted by name; folders with the same name are one
  project. See [Docs/zen.md](Docs/zen.md#known-projects).

- The Organizer reads the memory of a known project: `memory.search`,
  `memory.read`, and `memory.get` take an optional `project`, the name or the
  absolute path of a known project. The read is read-only (it creates and
  changes nothing, and a project with no memory reads as empty) and shows the
  entries of every author. `memory.write`, `memory.update`, `memory.archive`,
  and `memory.restore` refuse `project`, and no other role accepts it on the
  reads. The Organizer's own writes and automatic recall stay on the global
  graph.

- `zen --setup`, Agents: editing the instructions of a recommended profile
  whose instructions differ from the recommended ones (compared without the
  surrounding whitespace) offers `Use recommended instructions`, which shows the
  recommended text and asks `Replace the current instructions with the
  recommended ones?` (default No). Nothing is replaced without the
  confirmation; No keeps the current instructions and Esc cancels the edit. The
  agents menu marks the profiles whose instructions differ. It also works for
  an `Organizer` in a manifest on Linux, where it is not a recommended profile.

- `agent.create` takes a `coordinator` boolean in each `agents` item (`false`
  by default). With `true` the sub-agent becomes the delegated coordinator of
  the session: it owns the task graph, delegates by role (`profileRole` and
  `complexity`), and waits for and closes its own agents, while the root
  coordinator only supervises. The item must come from the root coordinator, be
  the only one of its batch, carry no `taskID`, and resolve to a profile that
  grants `agent.create`, and the session must have no delegated coordinator, no
  active task graph, no other open sub-agent without a task, and no current
  task graph that is not terminal; for a graph the refusal asks to complete,
  cancel, or archive it. The supervisor keeps `agent.list`, `agent.get`,
  `agent.message`, `agent.wait`, and `agent.close` over every agent; its
  `agent.create` and every change to the task graph or to the lifecycle of a
  task fail, as do `/goal <goal>`, `/plan approve` (when it creates or
  activates the graph), `/plan clear` (when the active plan has a graph, which
  it archives), `/tasks clear`, `/tasks retry`, and `/tasks cancel`, until
  `agent.close` closes the delegate and, with it, the agents it created.
  `/plan <goal>` and `/review` still start and use up a turn, and fail when the
  model calls `agent.create`. `/plan save` keeps working, but the internal
  restores of a graph, such as the rollback of `/plan approve`, are refused
  when they would displace the delegate's current graph or replace one with
  active attempts. For those agents `agent.message` `to: "coordinator"` reaches
  the delegate. The role ends with the delegate and is not saved with the
  session. See [Docs/agents.md](Docs/agents.md#delegated-coordinator).

### Changed

- Renamed the macOS SwiftPM package and its executable from `macos-tools` to
  `macos-tools-feature`. The feature ID remains `macos-tools`, and the `macos.*`
  tool names are unchanged.

- The Organizer no longer depends on the folder it is launched from: its
  context lists `Known projects`, with the name and path of each, in place of
  `Projects in the launch folder`, as a snapshot read when the agent is
  selected, when a session is restored, and when a new session starts. The roles
  listed under `Delegation by role` are those of every configured profile, not
  only those associated with the launch folder.

- The Organizer's `agent.create` `workingDirectory` is the name or the absolute
  path of a known project instead of a folder inside its working directory. It
  is required, except for an item with `profileRole: "builder"`, which works in
  the Organizer's folder when it is omitted; projects that share a name need the
  absolute path. Every other role is unchanged.

- The Organizer's recommended instructions describe an agent that works above
  the projects: its memory is the user's global journal, the state of a project
  is read from the project's memory with `project` and is no longer recorded as
  `entity` entries, it tells the user that a folder becomes known when a ZenCODE
  session is opened in it, and a delegated agent records the state of the
  project in the project's memory. An existing `agents.json` is not modified:
  use `Use recommended instructions` in `zen --setup` to adopt them.

- macOS app: the artifact cards you have not opened yet are marked only by an
  orange border, in the accent color, instead of an accent dot and a fainter
  border.

- Terminal: the key hints at the bottom left of the open chat reader
  (`↑/↓ scroll · ←/→ message · Home/End first/last`) take the color of its
  border instead of the white of the message text.

- Terminal `/artifacts` loads as `/tools logs` does: the panel opens at once
  with "Loading… please wait." and reads the session's file artifacts in the
  background, instead of reading them before it opens. `Esc` or `q` close the
  panel and stop the read; a session without artifacts closes the panel and
  writes `No file artifacts in the current session.`; a change reported while
  the panel loads is read again once it has loaded. The list now goes, like
  the `/tools logs` one, from the oldest file to the newest, with the turn in
  progress last, and opens focused on the last row, scrolled to the bottom,
  instead of listing the turn in progress and the most recent turns first.

### Deprecated

- `LaunchFolderProjects`, `SystemPromptBuilder.launchFolderProjectsSection(_:)`,
  and the `launchFolderProjects:` and `listLaunchFolder:` parameters of
  `AgentStandaloneSystemPrompt.promptSections`,
  `AgentSessionComposition.standardPromptSections`, and
  `AgentSessionComposition.appProvidedPromptSections`: the prompt builders ignore
  them, since a session that works across projects lists its known projects
  (`KnownProjects`, `SystemPromptBuilder.knownProjectsSection(_:)`, and the
  `knownProjects:` parameter). They stay source compatible and will be removed
  in a later release.

### Removed

- The standalone `desktop-tools` and `macOS` packages are no longer in the
  bundled feature catalog. On macOS, install and enable `macos-tools` in
  `zen --setup`, update any explicit feature selections to `macos-tools`, and
  change calls from `desktop.run` to `macos.run`. Existing installations and
  grants for the legacy features do not implicitly enable the unified feature.

### Fixed

- `/voice` on macOS no longer falls silent when a new text to read arrives
  while the previous one is still being prepared, for example the final answer
  right after a comment, or a reading that starts just after `Esc` stopped
  another. Asked for a new text while still preparing the previous one, the
  system synthesizer could deliver part of the previous text in its place and
  never prepare the new one, so the new text was not read. A reading stopped
  or replaced before it is ready now stops for good, and the new one is read
  whole, about a quarter of a second later than a reading that replaces
  nothing.

- `ZenCODE.app` in `/Applications` asks macOS for the Calendars, Reminders,
  Contacts, and Automation access of the `macos.*` tools, which the
  `Organizer` uses. Its `Info.plist` did not describe their use, so macOS
  refused them without asking, while the same tools worked from the terminal.
  The bundle gets the new `Info.plist` at the next `zen --ui` after a ZenCODE
  update.

- The git summary of the status bar, in the terminal and in the macOS app,
  counts every line of the new untracked files as added, as
  `git diff --numstat` does once they are added, instead of `+0`. The lines are
  read within limits: 8 MiB per file, 64 MiB in total, 10,000 files (a working
  tree with more reads none), and the 2-second timeout of the summary read.
  Binary, empty and oversized files, and the files past the limits, count as
  changed files but add no line.

- Terminal `/artifacts` no longer shows `No diff to show for this file.` for
  the files of a large turn. The panel shared 256 KiB of diff across the files
  of a turn, in path order, so in a turn of 400 KiB or more the later files had
  no diff at all. It now keeps each file's diff up to 64 KiB, whatever the
  other files of the turn took, and a longer diff shows its beginning with the
  truncation note. The history printed without the interactive terminal layout,
  the badge, and ACP keep their limits (64 KiB per text, 256 KiB per turn).

- Sub-agents, except the delegated coordinator (see Added), are no longer
  offered the delegation and task-graph tools reserved to the root session:
  `agent.create`, `agent.wait`, `agent.close`, `tasks.create`, `tasks.retry`,
  and `tasks.cancel` are hidden whatever the tool grant, and a call to one
  fails as not allowed. An ordinary sub-agent with no task also gets no
  `tasks.list`, `tasks.get`, or `tasks.update` and no *Task workflow policy*,
  and can no longer create a private task graph of its own: the orchestrator
  refuses every task-graph and task-lifecycle change from its session until
  the agent is closed, interrupted, cancelled, or shut down.

## [7.0.1] - 2026-12-05

### Changed

- Terminal `/tools logs` and its non-interactive snapshot show only the tool
  execution records of the current session, instead of the recent history of
  the whole system log. The records of the session's sub-agents (nested ones
  included, also once they have ended) appear with the session's own: a
  delegated agent's record gains the optional `rootSessionID` key, the root
  session that owns it, next to its private `sessionID` (unchanged); a
  coordinator's record and every record written before the key are read as
  they are. Records cut short by the system logger, not JSON, or without a
  certain owner are left out, and so are the records of another session even
  if recent. Unified Logging, the journal, and the syslog files are read as
  before, with the same bounds, and the limit of 100 records applies to the
  session's records after the filter.
- Terminal tool logs: each record's outcome is marked by a small, opaque
  one-column dot instead of the large emoji circles: a dim green for a call
  that completed, a dim red for any other outcome. The list rows are quieter
  next to the chat's accents.
- Terminal `/tools logs` keeps one blank row between entries, even when the
  list scrolls.
- Terminal `/artifacts` and `/subagent` keep one blank row between the entries
  of their list, whatever their number: a list longer than the panel no longer
  drops the blank rows.
- Terminal `/tools logs` lists records from oldest to newest and opens with
  focus on the newest record at the bottom.
- Terminal `/tools logs` shows timestamps in gray in the list.
- Terminal `/tools logs` opens its panel at once with "Loading… please wait."
  and reads the system log in the background, instead of seeming to ignore the
  command until the read ends. `Esc` or `q` close the panel and stop the read;
  an empty or unreadable log closes the panel and says why.
- Terminal `/attach` without arguments now picks more than one image or video
  file: Space (or `X`) ticks or unticks a file, `A` and `N` tick or untick every
  file of the folder shown, and the ticks stay while you move between folders;
  the title counts the files ticked so far and updates at every toggle, `A`
  and `N`. Enter opens the folder (or `..`)
  under the cursor and, on a file, attaches every ticked file, or just that
  file when none is ticked, as before; `Esc`/`Q` cancel without changing the
  pending attachments. Folders and `..` show no checkbox and cannot be ticked.
  `TerminalCheckboxMenuItem` gains `isSelectable` (default `true`),
  `TerminalCheckboxMenu.selectWithFocusOffActor` gains an optional
  `titleForSelection` that recomputes the title from the ticks at every
  redraw, and
  `ChatInteractionHost` gains `pickAttachments(startingAt:)`, whose default
  offers the file of `pickAttachment(startingAt:)`, so existing hosts keep
  working.
- macOS app `/attach` without arguments, and the composer's attach button that
  runs it, now pick more than one image or video in the file importer, as the
  terminal does. `ChatPendingRequest.Kind` gains `pickAttachments(startingAt:)`,
  resolved with the new `ChatPendingRequest.Answer.attachments(_:)`, and
  `ChatPendingRequestHost` implements `pickAttachments(startingAt:)` (an empty
  selection counts as a cancellation); `pickAttachment(startingAt:)` keeps
  publishing `pickAttachment(startingAt:)`, answered with `attachment(_:)`.
  An exhaustive `switch` over `ChatPendingRequest.Kind` or `Answer` in a client
  must handle the new cases (or have a `default`).

### Fixed

- File artifacts of a stopped turn (`Esc`, an ACP cancel, the app's stop
  button) keep their diffs. The turn's final file-change summary is now
  computed outside the cancellation of the turn, whose Git processes used to
  fail at once: `/artifacts` showed the line counts with "No diff to show for
  this file." and "Diff unavailable: text evidence is binary, uncertain, or
  outside the evidence byte limit.", and files changed by shell commands,
  sub-agents, or MCP tools were missing from the summary.

- Sub-agents: a delegated agent released from standby after the normal end of
  its work (for instance, the task graph completing) no longer shows
  "❌ Task graph … is completed." next to `[CLOSED]`. An error the agent really
  reported, such as a failed follow-up turn, is kept on the closed agent.

- Tool execution logs fit within the system logger's message limit. Long
  details are shortened before logging, so `/tools logs` can still identify
  the tool and show its outcome instead of an incomplete record.

- Binding presets: the ChatGPT Subscription defaults now point to GPT-6.2
  Astra for Builder, Planner, and Reviewer, and to GPT-6.1 Terra for Reporter.
  The DeepSeek Developer preset now uses the supported `high` thinking level.

- ZenCRON: on Linux, `zen --setup` retries the ZenCRON build once with SwiftPM's
  native build system if the linker's `ld -version_details` probe cannot be
  parsed as JSON. The retry uses the remaining build timeout.
- Optional features: a feature build that fails on the Swift Build
  `ld -version_details` JSON probe is retried once with SwiftPM's native build
  system, as the Linux installer already does for `zen`. This works around the
  failure observed on Omarchy Arch ARM with Swift 6.4.3 and GNU binutils 2.46.
  Other failures are not retried.
- Optional features: when a build fails, `zen --setup` and
  `zen --install-features` show the last lines of the SwiftPM output instead of
  the exit code alone.
- Linux installer: the `ld -version_details` probe error of the first build is
  no longer shown before the native build system retry; the retry message
  explains it. Other build output is unchanged.

## [7.0.0] - 2026-12-04

### Breaking

- `ChatPlanGenerationError` loses the cases `structuredTasksUnavailable` and
  `unexpectedStructuredTasksForQuestions`: a `switch` or a `catch` that names
  either one no longer compiles. `/plan` no longer emits them (see
  **Changed**), so nothing replaces them: delete those branches and keep a
  `default`, since the enum is not `@frozen`.
- A `ChatSessionStateReducer` with `defaultOrigin: .app` now keeps only the
  display metadata of each completed tool call (`summary`, `status`, and
  `elapsed`) in its log and in the `log` and `activity` of its snapshot: the
  `output` (and `modelOutput`), `attachments`, and `fileChanges` of the
  `DirectAgentToolResult` are emptied, and a failed call keeps its `output`,
  the description of the error, but still no attachments or file changes. The
  other origins keep the complete results, and the controller's transcript
  and the presenters are not reduced. A host that read those fields from the
  snapshot must read them from its primary presenter instead:
  `presentToolCallCompleted(_:result:)` for a live call and
  `presentRestoredLog(_:)` for a restored session. See
  [Migrating to 7.0.0](Docs/embedding.md#migrating-to-700).

### Added

- Binding presets (`binding-presets.json`, applied from `zen --setup` > Agent
  model bindings): a Builder preset for Claude Subscription, ChatGPT
  Subscription, and OpenRouter, and a new DeepSeek block with presets for the
  Builder, Developer, Planner, Reviewer, Reporter, Tester, and Organizer
  (`deepseek-flash` and `deepseek-v4-pro`). The ChatGPT Subscription presets of
  the Developer, Planner, and Reviewer now give `gpt-6.2-astra` capability 9
  instead of 10. Presets are still applied only when you choose **Apply
  binding presets**, for the providers you configured.

- `/tools logs` opens Console.app in the macOS app and a keyboard-driven log
  viewer in the terminal, including over SSH. The terminal shows recent tool
  executions from the system log, newest first. Use `↑`/`↓` to select a record
  (the selection stops at the first and the last record), `Enter` to inspect
  it, and `Esc` to return. Each row shows the tool's name and its main
  parameter in the colors the chat gives them (the selection colors only its
  `▸`), and a green (succeeded) or red (failed) dot in place of the
  status; a record's detail shows its JSON indented and highlighted,
  including records the system log cut short. The record of a failed call
  carries the description of its error in its `summary`, cut to fit the roughly
  1 KB the system log keeps of a message; the log does not carry results. On
  macOS a read that times out retries with narrower windows (1d → 1h → 5m, 20 s
  at most in total). Without an interactive layout, it prints a bounded
  snapshot to stderr. See
  [Docs/zen.md](Docs/zen.md) and [Docs/app.md](Docs/app.md#tool-logs).

- Terminal `/artifacts`: the rows of the files whose diff you have not opened
  yet carry a `●` in their first column until you open them. Opening the
  panel, moving the focus, and the panel's live updates do not count as
  reading; closing and reopening the panel keeps what you read, a new row of
  the same file starts unread, and a new or loaded session starts over. The
  state is never saved, and the output without the interactive layout is
  unchanged.

- Terminal: the top border of the composer carries two unread badges at its
  right end, `Chat N` for the shared-chat messages you have not read and
  `Artifacts N` for the `/artifacts` rows whose diff you have not opened, in
  the order of the app's toolbar. Each badge uses coloured text without a
  background fill, is hidden at zero and shows `99+` past 99. The frame stays
  whole on a narrow terminal, giving up Artifacts first and then Chat. The Chat
  count follows the reader while it is closed too; the Artifacts count is
  exact for the finished turns and counts the live paths of the turn in
  progress until it ends, so a file whose net balance went back to zero stays
  counted meanwhile and a change attributed only by the final reconciliation is
  counted at the end.

- macOS app: the artifact cards you have not opened yet show an accent dot and
  border until you open them, and the **Artifacts** toolbar button shows a
  badge with the number of unread artifacts, also while the sidebar is closed
  (hidden at zero, read by VoiceOver). A new card of the same file starts
  unread, and a new or loaded session starts over. Cards without a diff or an
  explanation now open too and say that there is no diff to show.

- macOS app: a **Chat** button joins the **Artifacts** button in the last group
  of the toolbar, on its left. It shows and hides the chat reader, as ⌃Y and the
  Session menu do (from a sub-agent tab it selects the Chat tab and opens the
  reader), and its badge counts the shared-chat messages you have not read,
  also while the reader is closed and from a sub-agent tab (hidden at zero,
  `99+` past 99, read by VoiceOver). The button stays available while a turn
  runs.

### Changed

- Terminal `/subagent` and `/artifacts`: `↑`/`↓` in the list stop at the
  first and last entry instead of wrapping around, as in `/tools logs`.

- macOS app: a conversation row keeps the display metadata of a tool call
  (status, summary, elapsed time) and no longer holds what the tool returned.
  A call that failed keeps the description of its error, which shows when you
  expand it; expanding a call reads nothing more. The state the app publishes
  stops carrying the attachments and file changes of a tool result, and the
  output of a call that succeeded, so a long session costs its metadata and its
  errors alone; the terminal, ACP, and the headless runner keep their full
  results. The transcript search finds the descriptions of the errors.

- macOS app: the Artifacts sidebar groups turns in an accordion with at most
  one turn open. It follows the latest turn as artifacts arrive: while a new
  turn has none yet, the previous latest stays open, and when the turn ends the
  last one stays. An earlier turn you open stays open across new artifacts and
  new turns; selecting the latest turn, or closing the chosen one, follows
  again, and the followed turn is not closed on its own. File cards and unread
  tracking are unchanged.

- Terminal `/artifacts`: the list title shows the number of unread artifacts
  and the total, updating as the list changes and after returning from a diff.

- Terminal: the composer's `Artifacts` badge uses a more muted orange in both
  light and dark themes.

- `/plan <goal>`: the coordinator only starts and waits for the Planner, whose
  output becomes the turn response; questions are no longer mandatory before a
  plan. Points are read from the plan text, or the plan remains text-only and is
  implemented as one task. If the coordinator finishes while the Planner is
  still running, the runtime waits for it. The former errors that a structured
  task list was not registered or that clarification questions accompanied
  registered tasks no longer occur. A Planner profile already saved in
  `~/.zencode/agents.json` keeps its own instructions until edited with
  `/agents`; even its old mandatory question phase now works as an ordinary
  discussion.

- macOS app: the chat panel has a darker background in Dark Mode, with its
  lighter border unchanged.

- macOS app: the ‹ and › buttons of the chat panel moved from its header to
  the right end of the line of the reader's keys, under the message. The header
  keeps the `⌃Y close` hint and the close button.

- Terminal and macOS app: the open chat reader's title shows the position in
  the history (`Chat · i/N`), not the unread count; the count stays on the
  Chat badge.

- macOS app: the compact row of the chat panel (`Chat · N messages · U new` and
  `⌃Y read`, above the composer while messages were unread) is gone: the panel
  shows only while the reader is open, and a message that arrives no longer
  makes anything appear there. The unread messages are the badge of the new
  **Chat** button of the toolbar.

- Terminal: the compact shared-chat reader is gone, as in the macOS app. A
  closed reader draws nothing and reserves no row, whatever the messages it
  retains, and leaves no `Ctrl+Y read` hint in the mode row: its unread
  messages are the `Chat N` badge of the composer. A resize that leaves the
  open reader without a payload row closes it instead of switching to the
  compact header.

## [6.3.3] - 2026-12-03

### Added

- macOS app: `/feature` manages the Swift feature packages as in the
  terminal, with the Builder agent only (any other agent answers that the
  command belongs to the Builder). The creation wizard, the enable/disable menu
  of `/feature list`, and the confirmations of `delete` and `promote` open as
  the window's request sheets and menus; the Builder's implementation or
  modification prompt runs at once when you gave the requirements, otherwise
  it is put in the composer for you to complete. The command runs on
  `ChannelFeatureCommand`, a public runner of `ZenCODECore` for channels
  without a terminal, with the terminal's reports and prompts. The composer
  suggests its subcommands, as the terminal's prompt editor does.
- macOS app: `/cron` schedules prompts in your crontab as in the terminal,
  with the same `list`, `add`, `remove`, `run`, and `mailto` on the same
  ZenCODE block, so the app and the terminal share the entries. `/cron add`
  schedules the prompt in the window's workspace; the report of `/cron run`
  arrives in the window that started it when the job ends, one run at a time
  in the app. The command runs on `ChannelCronCommand`, a public runner of
  `ZenCODECore`, which the terminal and the app declare with the same
  descriptor. The composer suggests its subcommands and, like the terminal's
  prompt editor, the operands of `add` (`-json`, `-agent`, the schedule
  aliases and examples, `-f`), of `remove`, `run`, and `mailto`, with guide
  rows such as `<minute>` or `<prompt>` that are never inserted.
- ACP: `/skills` is advertised with the session's commands, so an editor
  without a skill menu lists and selects the session's prompt skills, and
  installs one from a GitHub URL or a local path. A bare `/skills` answers the
  installed catalog — one numbered row per skill, the selected ones ticked, then
  the usage line — and never reaches the model; `all`, `none`, a skill name, a
  number, and `install <url|path>` run the shared command (`uninstall` keeps its
  terminal menu). The selection it applies belongs to the session: the following
  turns run it instead of the ones the agent profile declares, it is saved with
  the session and comes back when the client reloads the conversation, and a
  leading `@Agent` mention drops it, because the profile the session is routed
  to brings its own.

### Changed

- Setup: the Data management action is now called **Reset configuration**.
  What it resets has not changed.
- ACP: a tool call is `edit` only when it changes files of the project and
  names their locations (`ACPToolKind`), and `other` for everything else. Xcode
  draws a label of its own for any other kind and ignores our title
  (`AgentSearch`, `AgentRead`, `Terminal Command`), so a row now shows the
  tool's title, and only a changed file keeps the artifact and the diff badge.
  A directory creation is `other`, a `git.restore` is `edit` only when it
  discards worktree changes, and a permission request no longer sends a kind
  that could change the row's own. For a call the client already shows, the
  permission sends the details of the consent alone, so the row keeps the
  title, the location, and the arguments it was shown with, which the
  completion never repeats.
- Terminal: the voice-mode indicator of the status bar follows what voice mode
  is doing, as the app's does: `🎤` while it listens, `🎙️` while it starts and
  does not hear the microphone yet, the barred microphone `🎤⃠` while it is
  paused, and `🔊` while it reads aloud, which wins over the pause. It stayed
  `🎤` whatever voice mode was doing, and the status bar now takes the whole
  state of the session (`TerminalStatusBar.update(voiceMode:)`), with
  `update(voiceModeOn:)` left as the on/off form.
- Terminal: the preview of a file change drawn while the model streams its tool
  call paints the background of every row of an addition and of a removal, as
  the file artifacts that follow the call do, instead of coloring only the `+`
  and `-` in front of it. The tint reaches the right edge of the terminal, and a
  row that does not fit it is still drawn plain, as before.

### Removed

- Terminal: `/ds4` (`status`, `power`, `steer`, `hints`) is gone, and so are
  the DS4 power throttle and directional steering. DS4 itself applies the
  power throttle only to DeepSeek V4 on a GPU backend and refuses it for
  DeepSeek V4.1, GLM 5.2, and Qwen 3.8, and the values were lost whenever the
  session was rebuilt. The `power`, `steeringRelativePath`, `steeringFFN`, and
  `steeringAttn` keys of a model's `ds4Runtime` are retired: a settings file
  that still has them loads, they are ignored, and they are dropped on the next
  write, so the engine always runs at full power and without steering; setup
  no longer carries them. A KV checkpoint saved with `/ds4 hints on` still
  restores, and the next prompt tells the model that hints are disabled. The
  engine shim moves to ABI v3, without `zencode_ds4_session_set_power`,
  `zencode_ds4_session_set_directional_steering_ffn`, and the `power_percent`
  and `directional_steering_*` engine options: rebuild the DS4 engine library
  once (`zen --setup` > **DS4 local runtime (in-process engine)** > **Rebuild
  the DS4 engine**, or the command shown when the model loads). The runtime
  API behind the command is removed with it:
  `AgentCoreSessionRunner.ds4Control(_:sessionID:)`, the `ds4Control`
  requirement of `AgentRuntimeBackend` and its implementations,
  `AgentDS4ControlCommand`, `AgentDS4ControlResult`, `AgentDS4ControlError`,
  `AgentDS4Status`, and `AgentDS4LibraryState`, the `power` and steering
  members of `AgentDS4RuntimeManifest` and `AgentDS4RuntimeTuning`, and the
  `invalidPower`, `invalidSteeringFFN`, and `invalidSteeringAttn` cases of
  `AgentDS4RuntimeConfigurationError`.
- Setup: the main menu opens on its first entry, **Providers and models**,
  instead of **Finish setup** at the bottom, so the top of the list is
  highlighted when the menu appears.

### Fixed

- Linux installer: retry with SwiftPM's native build system when the default
  build fails on the `ld -version_details` JSON probe, as observed on Omarchy
  Arch ARM with Swift 6.4.3 and GNU binutils 2.46. Other failures are not retried.
- Terminal: the live preview of a file edit tints an empty row of an addition
  or a removal from its marker to the right edge, as it already did for a row
  with source text.
- macOS app: the composer suggests `on` and `off` after `/telegram`, as the
  terminal's prompt editor does.

## [6.3.2] - 2026-11-30

### Changed

- `/voice` on macOS no longer listens while an answer or a comment is read:
  what is said over a reading, the assistant's own voice included, never
  becomes part of the prompt. The dictation already in the draft stays, and
  voice mode hears the microphone again as soon as the reading ends, in a new
  recognition session. `Esc` stops the reading, also in the macOS app.

### Fixed

- `/voice`: a `walkieTalkie` mode saved by 6.3.0 selects "On a word" again
  with the word saved with it, since 6.3.0 wrote that value in place of
  `keyword` when it saved the settings. That value was read as "After a
  pause", so the word neither sent the utterance nor was removed from the
  prompt. A `walkieTalkie` mode without a word stays "After a pause", and the
  migrated mode is written back as `keyword` on the next save.

## [6.3.1] - 2026-11-30

### Changed

- `/voice`: the spoken send word returns, in the terminal and the macOS app:
  choose **On a word** in `zen --setup` > Voice mode and say the word at the
  end of an utterance to send it, with no key to hold and no pause that sends.
  The walkie-talkie mode of 6.3.0 is removed, with its F5 hold. A saved
  `walkieTalkie` mode selects "After a pause"; the word already saved is kept
  for when "On a word" is chosen again.
- macOS app: the live activity of a sub-agent tab is the `Thinking` block from
  the start of a phase. It no longer begins as the `🤔 thinking…` placeholder
  and turns into the block when the first reasoning arrives: the block, with
  its chevron, its streaming indicator and its title toggling it, appears at
  once and the reasoning grows inside it.

### Fixed

- macOS app: the composer suggests the `/voice` subcommands (`on`, `off`,
  `pause`, `resume`), as it does for the other commands. The argument catalog
  had no entry for the app's own command, so typing `/voice ` listed nothing.

## [6.3.0] - 2026-11-30

### Added

- Terminal: while voice mode is on, the status bar shows a microphone first,
  after the full-access dot, whatever voice mode is doing: it listens, starts,
  pauses or reads aloud, the indicator stays `🎤`. The input panel keeps naming
  the state at the end of its mode text.
- macOS app: the voice indicator of the status bar shows the voice state as an
  emoji for each state, after the full-access dot: `🎤` listening, `🎙️`
  starting, `🔇` paused, `🔊` reading aloud, with the tooltip and the VoiceOver
  label of the state.

### Changed

- `/voice`: Walkie-talkie replaces the spoken send word. Hold F5 to stop
  reading and dictate, then release to send, in the terminal or the macOS app.
  Existing keyword settings select walkie-talkie; silence remains the default.

- macOS app: a `Thinking` block no longer collapses as soon as the reasoning
  ends. It stays open until a later block opens, one block is open at a time,
  a click on its title closes it, and a loaded session starts with every block
  closed, so the end of a reasoning phase no longer shrinks the conversation
  under the view and leaves the last rows at the top, with a blank region above
  the composer. The same holds in a sub-agent tab, where the reasoning of the
  live phase opens at the ordinal its row takes. Switching blocks now waits for
  the collapsed layout to reach the bottom before expanding the next block.

### Fixed

- macOS app: F5 of the walkie-talkie works again in the composer. A focused
  text field binds F5 to the word completion of AppKit, so the key opened the
  completion menu instead of opening the microphone and voice mode never saw
  it. The window now takes F5 before the text system, for the press and the
  release, and drops it: the microphone opens while the key is held and the
  dictation is sent when it is released. A cancelled hold (another window
  becomes key, voice mode pauses) closes the microphone without sending.
- Linux: voice mode setup downloads the speech recognition model again. The
  Parakeet TDT 0.6B v3 archive grew upstream from 487,170,055 to 487,211,443
  bytes and its SHA-256 changed, so the pinned size stopped matching: the
  download ran to the old limit, aborted with `… has 487170056 bytes instead of
  the expected 487170055`, and left only the programs installed, which the
  Voice mode section reported as `incomplete download` with `/voice on` still
  refusing to start. The model is re-pinned to the current release asset, so
  choosing a voice completes the installation.
- Linux: setup can add an agent or edit its instructions again. The external
  editor of `$VISUAL`/`$EDITOR` — often a bare name such as `nano`, and the
  `vi` fallback — was passed to `Process` unresolved, so it was looked up in the
  current directory, failed to start, and took the whole agent step down with
  it. The editor name is now resolved through `PATH` (with `~` expanded and any
  arguments such as `code --wait` preserved), the fallbacks are `vi`, `vim`,
  then `nano`, and a system that provides none of them reports
  `No text editor found … Set $VISUAL or $EDITOR …` instead of a missing file
  error. The menus show the editor name instead of the resolved absolute path.
- Linux: the agent instructions editor now accepts keys. `Process` launches a
  child in a process group of its own, which left the editor in a *background*
  group of the terminal: its first read failed, so `vi` printed
  `Vim: Error reading input, exiting…` as soon as it was touched, and setup
  reported `Agents failed: Text editor … exited with status 1` and dropped the
  operator back to the setup menu. Setup now hands the terminal's foreground
  process group to the editor for as long as it runs, resuming it first, and
  takes it back when it exits, so the editor draws the instructions, accepts
  keystrokes and its saved text is read back. TextEdit on macOS, which never
  reads the terminal, is unchanged.

## [6.2.5] - 2026-11-29

### Changed

- ACP: tool-call kinds no longer depend on the client. Reads, searches, commands,
  and web fetches use the corresponding ACP kinds. File mutations with named
  locations use `edit`, `delete`, or `move` so clients can show file artifacts;
  changes to tasks, memory, or the Git index use `other`.
- TUI: the sub-agent detail panel leaves a blank row between its header metadata
  and the bottom border when there is room.
- Coding agents: the common prompt now says to write tests only when they are
  genuinely useful and relevant to a change; guidance to run existing tests is
  unchanged.

### Fixed

- Remote transport: shutting down a transport that owns its event-loop group
  (`RemoteTransportCore(owningEventLoopThreads:)`) now closes the channels,
  resumes the parked drivers and waits for the in-flight channel tasks before
  the loops go away, instead of letting them deliver a late channel close to a
  loop that already shut down. Every transport-side channel close goes through a
  gate that the shutdown of an owned group seals, so a late handle or a
  cancelled opener cannot reach a loop that has stopped, and the process-wide
  group used in production is unchanged.
- ACP: reloading a session restores the kinds of known tools, so a search stays
  a search. A delegated permission announcement no longer presents `git.push`
  as deleting the workspace. `xcode.XcodeMV` recognizes both paths with the
  `from`/`to` and snake_case aliases. `git.restore` marks named worktree files as
  edits, but not an index-only restore.
- macOS app: after a `Thinking` block collapses to its one-line preview
  (when the reasoning ends, or when its title is clicked), content shorter than
  the view stays just above the composer instead of at the top with the empty
  region under it, and an offset left past the end of the content is pinned to
  the bottom at once. The chat no longer stays blank until the next streamed
  update fills the view.

## [6.2.4] - 2026-11-29

### Added

- ACP: offers the `zencode-setup` terminal authentication method to clients that
  declare `clientCapabilities.auth.terminal: true`; the legacy
  `_meta["terminal-auth"]` remains a fallback only when the standard field is
  absent. ACP launches can append `--setup` to their usual supported launch
  options to open setup and exit when it completes.
- macOS app: File > New Session with Worktree prompts for a name, creates or
  reuses the worktree, and opens a session there. When its last session or window
  closes, Keep, Merge, or Remove is offered without closing other workspaces.

### Changed

- ACP: `session/load` and `session/resume` now return `resource_not_found`
  (`-32002`, with `data.sessionId`) for an unheld ID with neither a readable
  saved session nor non-empty client `history`. Restoring a session already held
  applies the supplied `mcpServers` list as a whole before replay and reply,
  including removals; reconfiguration during a prompt is rejected with `-32602`.
- ACP: tool-call titles now identify the tool and target, and their content
  describes the tool, delegated agent when applicable, and arguments; completion
  updates include results and file changes. Delegated calls are forwarded to
  their owning session as tool-call updates, and permission titles identify the
  tool and agent. Shared-chat messages and `/goal` workflow notices are also
  presented as ACP message updates.
- `Scripts/test-all.sh` runs the root, ZenCRON, ZenApp (macOS), and supported
  feature package suites with a configurable concurrency limit; CI and release
  jobs run suites in parallel on macOS and Linux.
- TUI sub-agent and artifact details, and the macOS sub-agent detail card, keep
  their headers at the bottom of the panel while their content scrolls.

### Fixed

- macOS app: the task-graph card remains visible after changing the model or
  agent, including while `tasks.*` tools update the graph.

## [6.2.3] - 2026-11-28

### Breaking

- The Swift ACP API is outside the Chat SemVer contract; this is not a change to
  the Chat API. `ZenCODEACPBridge.sendUserMessageChunk` now requires `messageID`,
  and `promptAttachments` is now async. `sessionLifecycleResult` adds
  `includeSessionID` with a default of `true`, so direct calls remain compatible.

### Changed

- ACP: `/tasks` sends its text before publishing the Tasks plan, while keeping
  both updates before the prompt's final response.

- ACP v1: `initialize` no longer returns `configOptions` outside its schema.
  Selected-agent `agentId` and `agentName` are informational fields in the
  session result's `_meta` alongside `models`; `session/new` returns its
  `sessionId`, while `session/load` and `session/resume` do not.
- ACP: the startup task-graph recovery offer uses a session-scoped
  `elicitation/create` form only when the client explicitly advertises
  `clientCapabilities.elicitation.form`. It no longer creates a synthetic tool
  call or permission request. Decline, cancel, invalid responses and errors leave
  checkpoints unchanged; deletion requires choosing **Delete all old tasks**.

- macOS app: darkened the composer background in Dark Mode without changing
  its border or footer divider colors.
- macOS app: aligned the conversation transcript and composer to the same
  16-point horizontal inset, with 16 points below the composer as well.
- macOS app: matched the sub-agent detail tab's horizontal inset to the
  main conversation's 16 points.
- Terminal and macOS app: while a sub-agent's detail is selected, voice mode
  reads that agent's live comments before tool calls instead of the main
  conversation. Switching views stops the previous reading without replaying
  past comments.
- Terminal: the `/subagent` and `/artifacts` panels are now modal and take the
  whole screen, as the sub-agent tabs of the macOS app do. While one is open,
  in its list and in its detail, the shared-chat dock, the input panel, and the
  status bar are hidden and their rows go to the panel; they come back whole
  when it closes, for the geometry of that moment. In an agent's or a file's
  detail the panel now takes every key, like its list: the keys it does not
  bind (text, `q`, `Enter`, `Tab`, a paste, `Ctrl+Y`, `Ctrl+G`) do nothing, so
  nothing is typed, completed, or sent behind it, and the draft comes back as
  it was. The keys of the mode move from the input panel's mode row to the
  left of the panel's bottom border, next to the `rows a–b/n` range, and the
  border shows `Chat: N new` while shared-chat messages are unread; messages
  that arrive while the panel is open stay unread.
- ACP: tool calls are described with standard ACP v1 fields again,
  because clients read `_meta` for nothing. This reverts the
  earlier change that made `rawInput` `_meta.rawInput`: the `tool_call` carries
  the tool's arguments as `rawInput` and the programmatic tool name as `name`,
  and `_meta` no longer holds `rawInput` or `rawOutput`. The same goes for the
  `toolCall` of `session/request_permission`, whose `rawInput` is `command`,
  `workingDirectory`, and `description`. The result goes out once, as the
  `content` of the completing `tool_call_update`, which repeats neither the
  arguments nor a `rawOutput`.
- ACP: the `title` of a tool call is readable and is set once, by the
  `tool_call`. The `tool_call_update` that completes a call has no `title`, so
  the title no longer ends with the elapsed time (` · 1.25s`, added in an
  earlier release) and Xcode no longer saves it in a command. The title of
  `local.exec` is the bare command (`git diff --check HEAD`, not `local.exec
  git diff --check HEAD`), the title of a tool with a presentation is
  `<action> <target>` (`Read Sources/App.swift`), and the title of a tool
  without one, such as the `xcode-tools` ones, is `<tool name> <target>`. The
  titles of Telegram, the terminal, and the macOS app do not change.
- ACP: the tool calls of a delegated agent are no longer forwarded to the
  session that owns the agent, for a client without a
  sub-agent contract: the client sees the agent as one tool call (its task
  attempt or its taskless row), not each call it makes, and its titles no
  longer start with the agent's name (`Worker — …`). A delegated call that asks
  the operator's consent is the exception, so that its permission, which stays
  on the root session, refers to a call the client knows: a `tool_call` (the
  bare command as the title for the shell, `kind`, `rawInput`, `name`,
  `pending`) comes right before the `session/request_permission`, a refused or
  dismissed request ends it as `failed`, and an allowed one goes `in_progress`
  until the tool's completion closes it, also after the prompt ended or was
  cancelled. The permission names the agent in its text (`Requested by
  <agent>`) instead of its title (`[agent <agent>] …`), which now follows the
  rules of the other permissions. In the terminal and Telegram the permission
  still names the agent in its title.
- ACP: every `agent_message_chunk`, `agent_thought_chunk`, and replayed
  `user_message_chunk` carries the standard `messageId`.
  The model's text is one message while it streams without interruption; the
  text that resumes after a tool call, a thought, a plan, or a new model round or
  turn is a new message, and a block of thought is a message of its own. The
  `Agent: … · Model: … · Thinking: …` line a session opens with (kept, so Xcode
  shows the model and the agent), the answer of a command, the notices of the
  task-graph offer, and the file-change summary are messages with ids of their
  own and are never merged with the model's answer; their text is unchanged.
  The prompt buffer only merges chunks of one message. A `session/load` replay
  gives each entry an id made of the session id and the position of the entry,
  so replaying the same history again gives the same ids.
- ACP: a `session/prompt` no longer echoes the prompt as a `user_message_chunk`:
  the client already shows the message it sent. The history replay of
  `session/load` still writes them.
- ACP: the session title (`session_info_update`) is born once from the first
  prompt of the conversation, and no longer changes. It was
  the name of the working directory at `session/new`, `session/load`, and
  `session/resume`, then the first line of every prompt. Now `session/new` sends
  none, the first prompt sends its first line (80 characters at most) and the
  next prompts do not rename the session. A restored session announces, once,
  the name it was saved under (the title `session/list` shows) or the first
  prompt of its history, and keeps it.
- Runtime: `AgentToolAuthorizationRequest` gains `delegatedAgentName`, the name
  of the delegated agent the runner resolved, with `namingDelegatedAgent(_:)`
  and `titleWithoutDelegatedAgent`, so a channel can show the agent outside the
  title; the title the runner sets is unchanged.

### Fixed

- ACP: a `session/load` replays the conversation the editor shows, tool calls
  included: every call of the history is the `tool_call` a live turn writes and
  its result the completing `tool_call_update`, paired by id with the call it
  belongs to (a result without an id with the oldest open call of its tool in
  its turn, a call that reuses an earlier call's id replayed under its own
  `<id>#replay-<position>`), so a restored conversation no longer shows the
  tools' work as plain text or leaves a call running. Each prompt is followed
  by one `user_message_chunk` per image the history holds, from the bytes the
  prompt saved (`session/prompt` now saves the bytes of every image, also of
  the one the request names as a file of the workspace), never from the file it
  names: an image is replayed after the workspace file is gone, and an image
  larger than one prompt attachment may be, or without bytes, is not replayed.
  `session/resume` replays nothing, as before.
- ACP: a prompt carrying two different images with the same name and size, both
  unnamed, no longer loses one of them: inline attachments are now told apart by
  their bytes, and only a block repeated verbatim is attached once.
- macOS app: aligned the composer's status line with the attachment button
  instead of the text field.
- ACP: cancelling a permission request takes precedence over any conflicting
  selection in the client reply. An invalid client error code no longer
  interrupts the session.
- ACP: slash commands and `@Agent` mentions are routed only from the operator's
  text, not from attached resources or assistant-only context.
- ACP: a cancelled prompt can no longer invalidate a later turn's command
  fence. `session/close` waits for the cancelled prompt's reply before
  answering.
- ACP: a `session/load` or `session/resume` of a session id the process does not
  hold claims the id before it suspends. A second request for the same id while
  the first is still opening it answers `-32602` instead of opening a second
  incarnation, whose host slot, MCP servers, and task-graph observer the last
  one to publish left orphaned. A `session/close` or a `session/delete` of the
  id invalidates the restore that is opening it, which answers `-32602` and
  releases its slot and MCP servers.
- ACP: a `_zencode/session/set_model`, a `session/set_config_option`, and the
  `session/load` of a session the agent still runs answer the request with the
  JSON-RPC error `-32602` when a `session/close` invalidates them while they are
  suspended, instead of never answering it. After `shutdown()` nothing is
  written, as before: only the close of a session is an error the client can
  see.
- ACP: a prompt that starts with an `@Agent` mention keeps the tool grant the
  session was created with — the tools of the MCP servers the client provided
  and its own `allowedTools` restriction — and only narrows it by the mentioned
  agent's policy. Before, the mention recomposed the grant from the agent's
  profile alone, which dropped the client's servers and could widen the
  request's restriction. The mention now also changes the session only once
  the slot admits the line: a line Telegram refuses no longer routes the
  session to another agent.
- ACP: the model reaching the session's tool-round limit ends the turn with the
  `max_turn_requests` stop reason instead of a `-32603` error response.
- ACP: a client that acknowledges `fs/write_text_file` with a response object
  carrying `_meta`, as ACP v1 allows, no longer makes a successful write look
  failed. The write keeps its diff.
- ACP: a client that closes the transport no longer kills the process with
  `SIGPIPE` or a `FileHandle` exception: `SIGPIPE` is suppressed before the
  bridge starts and an `EPIPE` write is dropped, so the session reaches the
  normal shutdown. `StdioLineReader` also resumes the search for a newline
  where it stopped, so a large line (a base64 image in a prompt) is scanned
  once instead of from its start after every 4 KB read.
- ACP: `session/cancel` that lands before a `/goal`, `/plan`, or `/review`
  command takes its turn fence now stops the command from writing its state,
  as a cancel landing after it already did.
- ACP: a reconfiguration whose rollback runs after `session/close` no longer
  re-creates the closed session in the runner.
- ACP: the Summary of the files a turn changed presents each path as a code
  span, so a name holding `*`, `_`, or `[` no longer changes how the client
  renders the section.
- ACP: the attachments of a prompt are the media the request declares: a
  `resource` carrying a document is no longer forwarded to the provider as an
  image. An attachment file is read outside the session actor, no larger than
  20 MB, and only from the session workspace or a system temporary directory.
- ACP: a turn's final `plan` and every other update it owes reach the client
  before its `stopReason` reply; nothing of the session follows the reply.
- ACP: a tool call whose creation never reached the client — one cancelled
  before it was shown, or a sub-agent's — is created before the update that
  completes it.
- macOS app: the Sub-Agents card no longer shows a sub-agent as running
  after it ended. The window publishes the overview again when a turn
  finishes, as the terminal and Telegram do, and keeps refreshing it while it
  shows a sub-agent at work, so one that ends after the turn, or after a
  shared-chat message woke it, leaves the card too.
- Changing the model (or the agent) of a session no longer restarts the Swift
  features: the rebuilt backend reuses the session's feature runtime, so
  `xcode-tools` keeps the Xcode connection it already holds authorized and
  Xcode does not ask for consent again. Before, the production backend factory
  used by `zen` and by the macOS app created a feature runtime for every
  backend, and releasing the old one closed the persistent feature processes
  and the `mcpbridge` connection.
- ACP: when Xcode provides its `xcode-tools` MCP server and the `xcode-tools`
  feature is installed, the session now uses the feature even if the agent's
  profile does not select it: the client's server is not started, and the
  session is granted the feature's `xcode.*` tools in its place. The changes
  those tools make to files now show their diffs and artifacts like local
  writes, and Xcode connects once, so it asks for its MCP consent once. Before,
  a profile without the feature ran Xcode's own server as a generic MCP server
  (`xcode-tools.*`), whose file changes produced no diff or artifact. Without
  the feature installed, Xcode's server is still used.

## [6.2.2] - 2026-11-25

### Added

- macOS: after each build of the app (first use and after each ZenCODE
  update), `zen --ui` also adds it to `/Applications` as `ZenCODE.app`, or
  replaces the one an earlier build added there: a self-contained copy of
  `~/.zencode/app/current` with the ZenCODE icon, bundle identifier
  `com.zencode.app`, signed ad hoc. Opened from the Finder, Launchpad,
  Spotlight, or the Dock, the app asks for the workspace folder before it
  starts, and offers the choice again after a cancel. Adding the bundle never
  stops `zen --ui` (a failure is a warning), never replaces a `ZenCODE.app`
  with another bundle identifier, and is skipped when
  `ZENCODE_SUPPORT_DIRECTORY` selects a support directory other than
  `~/.zencode`. The app executable gains `--write-app-icon PATH`, which writes
  that icon as `.icns` and exits without starting the app.
- With the in-process DS4 provider the terminal chat also draws
  `local.applyPatch` live while the model writes it: the text of `patch` (or
  `diff`) is shown as it is, each finished row repainted with the diff colors
  and the syntax colors of the file of its section. As for the other drawn
  tools, the compact block that follows can keep only its status row, whose
  target is the first file of the patch, then `(+N more)`.
- macOS app: **Open sessions** lists the sessions of the current window,
  indicates which ones are working or waiting for input, and selects one.
  See [Parallel sessions](Docs/app.md#parallel-sessions).
- macOS app: **File > Close Session** runs `/exit` in the current session.
- macOS app: in **Open sessions**, the sessions that are not selected show a
  close button in place of the checkmark, which runs `/exit` in that session.
  It is disabled while that session would refuse the line (a turn is running).
- `ChatSlotDescriptor.usesDedicatedRunner` (`false` by default) makes the host
  run the sessions of a slot on a runner of its own, a sibling of the host's
  that shares the tool authorization handler, the MCP runtime, the feature
  runtime, the backend factory, the task-graph store, and the memory and DS4
  registries, and has its own backend, sessions, access mode, shared chat, and
  task orchestrator. `ChatSessionHost.runner(in:)` returns the runner a slot
  runs on. `closeSlot(_:)` shuts a dedicated runner down without closing the
  shared MCP servers, and `shutdown()` shuts every dedicated runner down before
  the host's.
- `AgentCoreSessionRunner.setLocalExecAccessMode(_:)` sets the access mode of a
  runner to a given value instead of toggling it.
- `ChatSessionEnvironment(…persistsModelSelections:)` (`true` by default): with
  `false`, `/models` and `/think` change only the session and do not save the
  user's default model or thinking level.
- `ChatSessionEnvironment.launchWorkingDirectory`, `requestedAgentName`, and
  `startingAgent(forWorkingDirectory:)`: the agent a new session in a folder
  starts with, as a launch in that folder would select it. That is the launch
  agent in the launch folder, or in every folder when the launch requested an
  agent; otherwise the default developer of that folder's project. The
  sessions of a `ChatSessionHost` slot start from it.

### Changed

- macOS app: **File > Open Folder…** (⌘O) is now **File > New Window…** (⌘N),
  and the **File > New ZenCODE Window** item is removed.
- Renamed the core file tool `local.editFile` to `local.edit`. The argument
  schema is unchanged (`path`, `old`, `new`); prompts, tool routing,
  presentation, and docs now use the new name.
- Renamed the core read-only file tool `local.inspectFile` to `local.inspect`.
  Its argument schema and behavior are unchanged; prompts, tool routing, and
  docs now use the new name.
- ACP: the final file-change Summary no longer has horizontal rules before and
  after it. It starts after two blank lines instead, so it no longer runs on
  from the last line of the answer (`…text.---`).
- macOS app: **New Session** (⇧⌘N) now adds and selects a session in the same
  window instead of replacing the current conversation, even while a turn runs.
  It starts clean from the defaults of the window's folder, as a new window
  does, and never copies the selection of the current session. A
  typed `/sessions new` still replaces only its own session.
- macOS app: every session now runs on a runner of its own, so each session
  changes its model, agent, thinking level, tools, and skills without
  interrupting the turns of the other sessions. `/models` and `/think` in the app
  change only their session and no longer save the default model or thinking
  level: every new session starts from the saved defaults and the launch
  options (`--agent`, `--model`, `--skills`), as a launch on the window's
  folder. Full Access stays app-wide and also applies to sessions added
  later. The sessions still share the files of the workspace, and one local DS4
  model runs per process. See [Parallel sessions](Docs/app.md#parallel-sessions).
- A saved conversation already running or loading in another slot of the same
  `ChatSessionHost` can no longer be loaded a second time.
- macOS app: the status bar is now the last line of the composer, under a
  separator from edge to edge, as in the terminal's input panel. The key hint
  starts with `Prompt` (`Next prompt` while a turn runs) and is monospaced, and
  the open chat reader shows the line of its keys under the message; the text
  of the chat panel is monospaced, as in the terminal.

### Fixed

- macOS app: a window opened on another folder starts from that folder's
  project defaults, its default agent included, as a launch in that folder,
  instead of the agent of the folder the app was launched in.
- ACP routes `/changes` and `/undo` from the operator's text block even when
  the prompt also carries resource, assistant-only, or known Xcode context
  blocks, without interpreting those blocks themselves as workspace commands.
- ACP: commands picked from the Xcode command menu (`/goal`, `/plan`,
  `/review`, `/tasks`, `/telegram`, `/changes`, `/undo`, also after an agent
  mention) run again instead of going to the model. Current Xcode releases
  head their context block with `Project structure (these are Xcode
  workspace-relative paths …):`, which was not recognized as Xcode context,
  and only `/changes` and `/undo` were read from the operator's own block. A
  command that starts a turn passes Xcode's context to the model before its
  prompt, while the saved goal or plan keeps only the operator's text.
  A leading mention of a known agent (`@Planner analyze X`) typed in Xcode
  switches the session to that agent too, as in other ACP clients, and the
  model still receives Xcode's context. Prompts without Xcode's context are
  routed as before.
- ACP: a session that Xcode drives is no longer saved with Xcode's context as
  its name and conversation. The saved session was named after the first user
  message of the history (`<system-reminder>## Xcode You are`, `(2)`, …), and
  reopening it showed the `<system-reminder>` and `Project structure (…)`
  blocks that Xcode sends before the operator's text. The saved session is now
  named after, and presents, the operator's text alone, also after a restart
  of `zen --acp`. Only the saved transcript changes: the model still receives
  Xcode's context, the saved history is what it saw, and the saved-session
  format is unchanged. Sessions already saved keep their names and are not
  migrated; prompts without Xcode's context are saved as before.
- `local.applyPatch` applies unified diffs that end with a line feed, as
  `git diff` output does, including new-file diffs from `/dev/null` and CRLF
  payloads. That final line feed was read as an extra empty context line, so
  the patch failed with `Patch context ran past end of <file>` or a context
  mismatch.
- macOS app: the status bar names the model as the terminal does, by the
  provider's model id (`claude-opus-5-5`, not `claude:claude-opus-5-5`), and
  shows the context window from the start, with the limit set in the settings
  (`0.0k/1.0m`), instead of leaving it out until the first turn reports it.

## [6.2.1] - 2026-11-24

### Added

- `desktop.run` can act on the Accessibility elements of a window, so it also
  works with models that cannot see images. `list_elements` lists the
  elements of a window (the interactive ones by default), each with its role,
  texts, `frame`, `center`, and an `element_ref`; `query`, `role`,
  `interactive_only`, `max_depth`, and `limit` narrow the list. The window is
  selected with `window_id`, `title`, `pid`, `bundle_id`, or `app_name`;
  without them it is the focused window of the frontmost app.
  `press_element`, `focus_element`, and `set_value` act on one element, and
  `click` and `type_text` accept an `element_ref` or a `query` instead of
  coordinates. An `element_ref` becomes stale when its element disappears or
  moves, or its role, subrole, title, description, or identifier change. A
  stale `element_ref`, a `query` that matches several elements, or a `query`
  whose search stopped early (or skipped nodes that did not answer) without a
  single exact match fails with an error that says how to retry. An
  `element_ref` also works for elements served by another
  process than the app of their window (web content in Safari, the Open and
  Save panels), and does not accept `title` or `window_index`. `click` by
  `element_ref` or `query` checks, up to three times 100 ms apart, that the
  element itself is under its center, and is refused when another element or
  window covers it. When Accessibility cannot move the keyboard focus,
  `focus_element` and `type_text` fall back to a click only on text fields,
  text areas, combo boxes, and search or secure fields. `set_value` re-reads
  the value for up to half a second before it reports that the value was not
  applied, and then asks to re-read it with `list_elements` before using
  `focus_element` and `type_text`; a write that times out is reported with a
  note instead of an error. `scroll`, `drag`, and `move_mouse` do not accept
  `element_ref` or `query`.

- `desktop.run` has a `batch` action that runs up to 20 steps in order in one
  tool call, so a sequence such as `7 × 8 =` on Calculator, plus a final
  `list_elements`, takes one call instead of five. Each step is an object
  with the same fields as a `desktop.run` call and goes through the same
  checks, including the protection of the app that hosts zen. A step inherits
  `pid`, `bundle_id`, and `app_name` from the batch when it has none of them,
  and `window_id` and `title` when it has no window selector and no
  `element_ref`. `stop_on_error` (default true) stops at the first failed step
  and reports the rest as skipped; with false every step runs. A failed step
  never fails the call: the result lists every step with its index, action,
  `ok`, summary or error, note, and its elements, windows, apps, element,
  focused element, app, window, permissions, system information, clipboard text,
  count, and `next_offset`, and
  the summary reads "Ran 4 of 4 step(s)." or "Stopped at step 3 of 5
  (press_element): ...; 2 step(s) skipped.". Steps can use only a closed
  list of actions that never need operator approval and cannot hide a dangerous
  key sequence; `batch`, `screenshot`,
  `zoom`, `request_permissions`, `open`, `launch_app`, `terminate_app`,
  `activate_app` with `launch_if_needed=true`, `press_key` (Return or a shortcut
  such as Command-Q could submit a command or terminate an app), and `type_text`
  whose text has a
  line break or another control character than tab are refused, because
  ZenCODE asks for consent by looking only at the top-level action of a call;
  `press_key` must likewise be reviewed as a separate call because a batch
  cannot expose Return or shortcuts such as Command-Q to that top-level check.
  Every step's action and batch safety policy are validated before the first one
  runs, and a refused step fails the whole call naming its index. Each step's
  own arguments are validated when it runs, so a runtime argument error can
  leave earlier steps applied. A batch has a 60-second time budget: a step
  whose estimated duration (typing, `wait`, `wait_for`, `activate_app`, pointer
  movement) does
  not fit in the time left is skipped with the following ones, and a step
  estimated over 60 seconds is refused. The steps of the result are reduced
  to fit the response size budget (lists first, then elements in compact
  form, then the fields of the earlier steps), with a note.

- `desktop.run` `list_elements`, `press_element`, `focus_element`,
  `set_value`, and `click` and `type_text` on an element accept `identifier`,
  matched exactly and case-sensitively against the element's AXIdentifier
  (`list_elements` reports it with `include_details=true`). It filters
  `list_elements`, and selects the element of the other actions alone or with
  `query` and `role`, with the same rules for ambiguous matches and incomplete
  searches as `query`; it cannot be combined with `element_ref` or
  coordinates, and `scroll`, `drag`, `move_mouse`, and `press_key` refuse it.

- `desktop.run` has a `wait_for` action that waits until a condition holds
  instead of guessing a `wait` duration. `condition` is `app_active` (the app
  selected by `pid`, `bundle_id`, or `app_name` is the frontmost app),
  `window_present` or `window_absent` (a window selected by app and/or
  `window_id` and `title` exists, on screen or not, or is gone), or
  `element_present` or `element_absent` (an element selected by `element_ref`,
  `query`, `identifier`, and/or `role`, narrowed by `interactive_only` and
  `max_depth`, exists in the selected window, by default the focused window of
  the frontmost app, or is gone). It polls every 0.25 s up to `timeout`
  seconds (0-30, default 5) and returns a summary, `elapsed_ms`, and the app,
  window, or element found (compact unless `include_details`). When time runs
  out it fails with what it last saw, for example "window_present: no window
  matching title 'Save' of TextEdit after 5 s; frontmost app is Safari.".
  An absence is never confirmed on weak evidence: `element_absent` keeps
  polling while the visit of the window is incomplete (node or time budget,
  nodes that did not respond), and `window_absent` by `title` keeps polling
  without Screen Recording, which hides the titles of other apps' windows;
  the final error says why. A `wait_for` step in a `batch` is estimated at its `timeout` and an
  `activate_app` step at its activation timeout (both default to 5 s) for the
  batch's time budget.

- `desktop.run` has a `read_text` action for reading a window without images.
  It visits every Accessibility element, including static text and elements
  without a usable frame, selects the
  window like `list_elements`, and accepts the same `query`, `role`,
  `identifier`, `offset`, `limit`, and `next_offset` filtering and paging. Its
  compact `texts[]` entries contain `role` and `text` (`ref` and `frame` only
  with `include_details=true`); text comes from the value, except in secure
  fields, otherwise from the title, description, or placeholder. Blank and
  consecutive duplicate entries are omitted, and each text is capped at 500
  characters. `read_text` is allowed in a `batch`.

- `desktop.run` `screenshot` and `zoom` can capture an element selected by
  `element_ref`, or by `query`, `identifier`, and `role`. They capture its
  frame clipped to the display, return `artifact.scope` as `element`, and
  include the compact element in the result. Missing or off-screen frames and
  contradictory element/region/display arguments produce explicit errors.

### Changed

- `zen --setup` uses the ChatGPT Subscription catalog's `max_context_window`
  for newly configured models, falling back to `context_window` when no
  positive maximum is advertised. Existing model configurations are unchanged.

- `desktop.run` `screenshot` now chooses its scope when `scope` is omitted:
  `element` for element selectors, `region` for coordinates, `display` for
  `display_index`, and `window` for window or app selectors. Without selectors
  it captures the topmost visible layer-0 window of at least 100x100 points
  that does not belong to the app hosting zen, falling back to the display.
  A note explains the choice and how to request the whole screen explicitly.

- `desktop.run` `activate_app` no longer returns before the app is in front. It
  waits, up to `timeout` (default 5 s, 0-30), until the frontmost app is the
  activated one and, when the app has windows visible on screen, until the
  first layer 0 window in the stacking order of CGWindowList is its own, and
  returns its main or focused window in `window`. If the sources still
  disagree at the end (for example the app-state probe says the app is active
  but Accessibility names another app) it succeeds with a `note` that says so
  and `frontmost_app` naming the app Accessibility reports, so the model
  checks before acting; it still fails when the app does not become active at
  all. The frontmost app is now read in one place for `system_info`
  (`frontmost_app`), `list_windows` (`is_frontmost_app` and the summary),
  `screenshot` and `zoom` (`frontmost_app`), `activate_app`, `wait_for`, and
  the default window of the window and element actions: from the focused
  application of Accessibility when it is granted, otherwise, or when that
  read fails, from `NSWorkspace`, which can be stale in the one-shot worker.
  The check of the keyboard focus before input is unchanged.

- `desktop.run` relocates an `element_ref` whose element moved in its window's
  Accessibility tree, for example the buttons of Calculator after it adds a
  row: when the path of the reference no longer leads to the element, the same
  window is searched for elements with the same role and fingerprint, and a
  single match in a complete search is used, with a note that says so and the
  new reference in `element`. No match, several matches, or an incomplete
  search keep the stale-reference error, and a reference is never relocated
  into another window or app.

- In the macOS app, the sessions sidebar's filter field moved from the top of
  the sidebar to its bottom, and its placeholder now reads "Filter sessions...".

- Renamed the core file tools: `local.readFile` is now `local.read`,
  `local.writeFile` is now `local.write`, and `local.readFiles` is now
  `local.multiRead`. The argument schemas are unchanged (`path`/`file_path`,
  `offset`/`limit`, `content`, `createDirectories`); prompts, tool routing,
  presentation, docs, and the recorded-tool JSONL now use the new names.

- In the macOS app, the toolbar buttons whose command does not run while a
  prompt is running (agent, model, thinking level, tools, and skills), and the
  Changes menu, now appear disabled until the running line ends, instead of
  being refused when clicked. Tasks and Artifacts stay enabled, and the
  refusal of the same commands from the Session menu or the composer is
  unchanged.

- `desktop.run` now reports where an input landed. `click` and `scroll` return
  the element under the pointer, `drag` the element under its destination, and
  `type_text` and `press_key` return the app and the element that has the
  keyboard focus; they stop, without sending more input, when the keyboard
  focus moves to another app. The focus is checked before the first character,
  every 20 characters, before every line break or tab, and before every
  repetition of `press_key`; it needs Accessibility, and an Accessibility
  error counts as a lost focus, so the input stops.

- `desktop.run` no longer sends keyboard or element input to the app that hosts
  the zen session (Terminal, iTerm, ZenApp, an editor running ACP) unless that
  app is selected explicitly with its `pid`, its `bundle_id`, or its exact
  `app_name`; a partial `app_name` that matches the host is refused with a
  request for the exact name. This applies to `type_text`, `press_key`,
  `press_element`, `focus_element`, `set_value`, `click` with an `element_ref`
  or a `query`, and `close_window` on a window of the host; `element_ref`,
  `query`, `title`, and `window_id` do not count as an explicit selection.
  `click` at coordinates, `scroll`, and `drag` are not refused, but add a note
  when they land (or the drag ends) on the host app. The host is the nearest
  ancestor of zen that is a regular app; when there is none (for example under
  tmux), it is the single running regular app whose bundle identifier zen
  inherited in `__CFBundleIdentifier`, and when neither identifies one (for
  example over ssh), no protection applies. When `type_text` or `press_key`
  select an app or a window explicitly, they activate it before sending input,
  and send nothing if it cannot be activated.

- `desktop.run` `list_windows` adds `subrole`, `is_main`, `is_focused`, and
  `is_minimized`, read from Accessibility for the windows it can pair with a
  Quartz window, plus `is_frontmost_app` and `hosts_zen`. Its summary names the
  frontmost app and counts the windows that are not on screen. `screenshot` and
  `zoom` report the app with the system focus (the frontmost app without
  Accessibility) in a new `frontmost_app` field, and their note
  now says that the PNG is attached to the model's multimodal context, that
  models that cannot view images do not see it, and that ZenCODE replaces it
  with a text notice when it has to remove it.

- `desktop.run` `list_apps`, `list_windows`, `list_elements`, and `read_text`
  are paged and no longer overflow the model context. A new `offset` (0-5000) skips entries,
  and when more remain the response carries `next_offset`, to pass as `offset`
  in the next call; a note says so ("Stopped at limit 100; ... Continue with
  offset=100"). The entries of a response are also cut at 8,000 characters of
  JSON, always keeping at least one, with a note and `next_offset`, because
  ZenCODE truncates a tool output at 12,000 characters and the old message
  suggested an `offset` the tool did not have; `count` is the number of
  entries returned. `list_elements` now returns a compact element by default
  (`ref`, `role`, `label`, `value`, the actions AXPress, AXConfirm, AXPick,
  AXIncrement, AXDecrement, AXShowMenu, and AXCancel, `enabled` only when false,
  and `focused` only when true), where `label` joins the distinct title,
  description, and placeholder texts with ` | ` and `value` is left out when it
  equals the label; the new `include_details=true` returns every attribute
  (including `frame` and `center`) plus `label`. Projected text is reduced by
  its actual JSON size, including escaping, without changing the integral AX
  attributes used by `element_ref` fingerprints. The `element` and
  `focused_element` of the other actions are unchanged. Window titles and app
  names in paged output and summaries are also bounded; query matching still
  reads the full AX value, and output truncation never changes selectors,
  window anchors, or element fingerprints. `wait_for` uses the same full-value
  matching and does not treat an Accessibility timeout while selecting a
  window as proof that the window or element is absent. `list_apps` lists only
  regular apps by default (no daemons or helpers); the new
  `include_background=true` adds the accessory and prohibited ones, and the
  new `query` keeps the apps whose name or `bundle_id` contains it, ignoring
  case and diacritics.

### Fixed

- In terminal chat, `local.multiRead` lists each distinct requested file on
  its own row, followed by the status icon and elapsed time. As in the tool
  itself, `file_paths` is used only when `paths` has no nonblank entries. If
  the pending list is too tall to rewrite, the terminal shows a shorter
  pending block, or only the completed block if no status row fits. The
  compact sub-agent overview keeps the tool name and status together.

- `agent.create` now tells the model to omit `profileRole` when naming a
  profile, and to omit both `profile` and `model` when delegating by role.
  Its Responses tool definition opts out of strict normalization so the
  provider does not turn the two alternative selectors into required fields.

- When ZenCODE removed images from the conversation, they vanished silently:
  the model kept the text around them (for example a tool result saying that
  the PNG is attached) and could describe a screenshot it never received. Each
  removed image is now replaced by a text notice that tells the model it was
  there and was not seen, so it does not guess its contents. This covers a DS4
  model without a vision encoder, an image that cannot be read or encoded, and
  a provider that rejects image input (the retry without images). The notice
  also appears in the session history.

## [6.2.0] - 2026-11-22

### Added

- `ZenCODERuntime`, a new library product with the shared runtime (chat
  sessions, agents, remote providers, tools, memory, sessions, Telegram, voice,
  and features) without the terminal UI, the interactive setup, ACP, and the
  CLI composition, for integrators that need none of them. `ZenCODECore` is
  unchanged: it keeps the TUI, setup, ACP, and `Runtime/Launcher`, depends on
  `ZenCODERuntime`, and re-exports it, so `import ZenCODECore` still sees every
  public symbol with the same name, signature, and isolation. The fallback
  diagnostic texts (the system log of tool executions, and the
  `localizedDescription` of errors without a description of their own, so also
  the free text of such an ACP or Telegram error) now name
  `ZenCODERuntime.<Type>` instead of `ZenCODECore.<Type>` for the types that
  moved; schemas and error codes are unchanged.
- With the in-process DS4 engine, the terminal chat now draws `local.multiEdit`
  live as well, while the model is still writing the call, next to
  `local.writeFile`, `local.append`, `local.editFile`, and `local.replace`. The
  `old` and `new` text of every item of `edits` is shown with the `- ` and `+ `
  markers of an edit, in order and without a separator, and repainted in color
  at the end of each row as for `local.editFile`; the JSON of the argument is
  decoded as it streams and is not shown, and the drawing of the argument stops
  if the JSON is malformed. The compact tool block follows as before, and omits
  its header and target when it comes right after the preview of the same call.
  `local.applyPatch` still shows only its compact block. Only the terminal
  presentation changes: the runtime, `DirectAgentToolCallPreview`, and the
  persisted formats are unchanged.
- Memory: when a recalled entry of a workspace graph cites repository paths
  that no longer exist in the current checkout (for example
  `Sources/ZenCODECore/Memory/Engine` after the move to `ZenCODERuntime`), its
  bullet in the `<project-memory>` block now ends with the line `Not found in
  the current checkout (verify before relying on this entry): …`, and
  `memory.read`, `memory.search`, and `memory.get` with `detail` `full` add the
  same line after the entry. Only unmistakable repository paths are checked (a
  relative one needs its first folder, spelled exactly, in the workspace root),
  so URLs, globs, and prose such as `feat/x` are left alone. Ranking, the
  global graph, the `rawResult` of the tools, `detail: index`, the persisted
  graph, and the system prompt are unchanged.

### Changed

- DS4 setup: when DS4 models are already configured, **Manage DS4 models**
  (formerly **Reconfigure DS4 models**) opens a **DS4 models** menu instead of
  asking the questions of every model again. Each model is configured or
  deleted on its own, **Add models** offers only the GGUF files that no model
  uses yet, and **Done** keeps the result. Esc inside a step discards that step
  only; Esc on the menu discards every change. Done needs at least one model:
  DS4 itself is still removed by deleting its provider. The first
  configuration still goes straight to the GGUF selection.
- DS4 setup asks fewer questions per model: backend, context window, SSD
  streaming, the vision projector, and the speculative decoding of the model
  family. A DeepSeek model gets DSpark, turned on by choosing its support GGUF
  (and MTP off); the GLM and Qwen models get their built-in MTP (`--mtp`, and
  DSpark off, with no support file). The CUDA or ROCm architecture is still
  asked for those backends. Power, quality mode, warm weights, CPU threads,
  prefill chunk, MTP draft tokens and margin, directional steering, engine
  sessions, and extra engine arguments are no longer asked: a model keeps the
  values it has, and the `ds4Runtime` format is unchanged. When a different
  DS4 folder is entered, the saved models whose GGUF it holds move to it with
  their settings.
- The terminal chat streams Markdown prose more smoothly. A line that contains
  inline code, bold, italic, strikethrough, or a link no longer holds
  everything after its first marker until the line ends: each construct
  appears as soon as it is closed and followed by a space, and the rest of that
  line follows word by word. The final rendering is unchanged. A marker that
  stays open (`2 * 3`, `snake_case`, `[x]`, `<`, `|`, a backslash escape) keeps
  the previous behavior. A line that starts with an inline marker and has no
  leading pipe can no longer become a table header, just like a line that
  starts with plain text.
- Every terminal frame of the chat (transcript text together with the status
  bar, the input panel, and open menus) is now written as one Synchronized
  Output update (`ESC[?2026h` … `ESC[?2026l`), so terminals that support it
  (iTerm2, Ghostty, kitty, WezTerm, Alacritty, Windows Terminal) paint it at
  once without tearing or flicker; the others ignore the markers. A
  terminating signal that lands during a frame also ends the mode.

- With the in-process DS4 engine, in the terminal chat, the header of the live
  preview of a `local.writeFile`, `local.append`, `local.editFile`,
  `local.replace`, or `local.multiEdit` call now always shows only the icon and
  the canonical tool name, never the path, whatever order the model writes the
  arguments in (the path before the text, or after it as in `new`, `old`, then
  `path`). The path appears only on the status row that closes the preview
  (`/tmp/Example.swift ✅ 1.38ms`), which follows the last row of the preview
  without a blank row under the same conditions as before (same call, no output
  in between, an interactive terminal); in every other case the block keeps its
  header and target. A path that streams while other output interrupts the
  preview no longer reopens it: only the text of the call does, with the tool
  name alone.
- Terminal and `zen --telegram`: `/sessions new` now keeps the agent, model,
  thinking level, tools, and skills of the session it replaces, as **New
  Session** does in the macOS app, instead of starting over from the launch
  profile. The conversation, the file artifacts, the saved-session link, the
  plan, and the `/goal` workflow are still cleared. `/sessions load` still
  restores the selection saved with the session, and the first session of a
  launch still starts from the launch profile. ACP is unchanged.
- Memory: the `<project-memory>` block of automatic recall is smaller and more
  precise, because retrieval no longer expands over the graph: an entry that
  no query hit found, and that was only a neighbour of one through a link, a
  shared tag, or a cluster, is no longer recalled. On a copy of a real graph
  (353 active entries, 24 prompts, hybrid retrieval), the entries selected per
  prompt fell from 8.0 to 5.4 and their precision rose from 0.16 to 0.25, with
  MRR 0.57 (was 0.55) and recall@5 0.48 (was 0.46); none of the 41 entries that
  only the graph had brought in was relevant. `memory.search` no longer follows
  links either: it returns the direct hits, and its tool description and the
  memory guidance in the system prompt no longer say that retrieval follows
  links. The graph, the tags, and the links are still saved and maintained, and
  the persisted formats are unchanged.
- Memory: automatic recall no longer injects entries for prompts that carry no
  content of their own, such as "ok" or "procedi". Before the selector chooses,
  an entry must now have evidence for the prompt: a shared term rare enough in
  the corpus (at least 0.55 × the highest weight a term can have there, so the
  threshold scales with the number of entries and suits small projects as well
  as large ones) or, with an embedding provider, a cosine of at least 0.55, or
  of 0.45 together with that lexical evidence. The two cosine thresholds apply
  only to `qwen/qwen3-embedding-8b`, the model they were measured on
  (`recallSemanticThresholdModels`); other models keep the previous semantic
  gate. On a copy of a real graph (353 active entries, hybrid retrieval) the 14
  judged queries kept 12/14 hits with one more relevant entry selected
  (precision 0.25 → 0.29), the 10 short prompts 10/10, and the 20
  conversational prompts went from 6.9 to 1.05 selected entries, with 7 empty
  blocks (none before). `memory.search`, the ranking, and the persisted formats
  are unchanged.
- **Breaking:** Memory belongs to the agent profile that wrote it. Each entry
  records its author, the profile's `name` (not its role or id), and a profile
  sees and changes only its own entries: in automatic recall, in every
  `memory.*` tool (another profile's entry is not found), in duplicate checks,
  and in the automatic writer. Names compare without regard to case, and a
  session without a profile works as `Developer`. Existing entries are not
  migrated: in a project graph they belong to `Developer`, in the global graph
  they stay visible to every organizer profile. So every other profile,
  including read-only ones such as Planner and Reviewer, no longer sees the
  project's existing notes, and renaming a profile detaches its entries. The
  format change is additive: an optional `author` key written only when set
  (`graph_version` stays 4), `MemoryEntry.author`, an `author:` parameter on
  the `MemoryService` calls, and `Author:` / `author` in the tool results. See
  [Docs/memory.md](Docs/memory.md#ownership).

### Fixed

- With the in-process DS4 engine, in the terminal chat, when the model wrote
  several file writes or edits in one tool-call block (for example many
  `local.editFile` calls on the same file), the status row of the first call
  (`/tmp/Example.swift ✅ 1.16ms`) was attached, without its header, under the
  preview of the last call, and the other calls followed as full blocks. The
  calls of a block run only after the whole block is written, so the status
  row now joins the preview only when the block draws a single call; otherwise
  every call keeps its full compact block, with its header and target, after
  the previews.

- Terminal UI: while the `/subagent` or `/artifacts` panel was open, every tool
  the turn ran was written twice below the chat, first running (⏳) and then
  completed (✅), instead of being updated in place: the panel leaves the
  transcript too few rows to rewrite it. While a panel or an authorization
  card is open, a tool is now written once, when it completes; a tool still
  running when the panel closes is shown then and updated in place as usual.

- ACP (`zen --acp`, as launched by Xcode): a new or restored session without a
  client model now starts on the default model binding of its own agent, the
  developer associated with the session's working directory, instead of the
  launch agent's binding or the model selected in the settings. The session
  already picked the right agent, but its model was resolved before the
  agent. A model the client sends, a model saved with a
  restored session, `--model`, and the host's model for hosted configurations
  still win as before.

- With a Responses API provider (for example OpenRouter), a comment or answer
  that the stream and the completed text reported with different whitespace
  (for example a trailing newline) was shown twice. A snapshot that repeats
  the text already shown, apart from whitespace, is no longer emitted again.
  It was most visible with `/voice on`, which asks the model to comment while
  it works.

- Terminal UI: the Sub-Agents section, and a pending tool block, was sometimes
  repeated instead of being updated in place when the height of the bottom
  panel changed (a draft that wraps, typed or dictated with `/voice`, or the
  command suggestions). It is now updated in place; after the terminal is
  resized it is still rewritten below.

## [6.1.3] - 2026-11-21

### Added

- macOS app: the sessions sidebar filters saved sessions by name or model, and
  **Find in Transcript…** (⌘F) searches the visible conversation and live
  response, with previous/next navigation, a highlighted current match, and
  Esc to close.

- ACP: a turn that changed files now ends with the same Summary as the terminal
  and Telegram, as the last `agent_message_chunk` before the prompt's reply.
  ACP also advertises and answers `/changes` and `/undo` without sending them
  to the model: `/changes diff` includes each file's patch in a Markdown `diff`
  block, built from the same artifact evidence and unified-diff rendering as
  the terminal, and `/undo` reverts the changes of the last turn. A turn ended
  by an error or a provider cancellation still presents its Summary; an
  explicit `session/cancel` fences it as a late update, while `/changes` and
  `/undo` retain access to the changes.

### Changed

- ACP: the final file-change Summary is now a visually separate Markdown
  section, with horizontal rules, a bold heading, and highlighted `/undo` and
  `/changes diff` actions.

- macOS app: the light theme uses readable text and status colors with at
  least 4.5:1 contrast on their surfaces, while the dark theme is unchanged.
  Streaming coalesces visual updates of the current block, syntax highlighting
  runs off the main actor, and image attachments use downsampled thumbnails
  decoded off the main actor. Session and attachment controls that would be
  refused while a line runs are now disabled in advance.

- Figma: the bundled `figma-tools` feature now talks to the Figma cloud REST
  API (`api.figma.com`) directly instead of requiring the Figma desktop app's
  MCP server, so it works without the Figma app running and is installable on
  Linux too. Authentication is managed by the feature: `figma.login` opens a
  local sign-in page where you paste a Figma personal access token with the
  `current_user:read` and `file_content:read` scopes. The token is verified
  with Figma and stored in the support directory with owner-only permissions,
  never in environment variables or hand-written token files. The tools start
  the sign-in automatically when no login is stored or Figma rejects the
  stored one, and `figma.logout` deletes the stored login (revoke the token
  on Figma to invalidate it). The sign-in page is served only on `127.0.0.1`
  and opens in the system browser on macOS (`open`) and Linux (`wslview`,
  then `xdg-open`); when no browser can be opened the address is logged so it
  can be opened by hand. A terminal entry point
  (`figma-tools-feature --login`) starts the same sign-in on both platforms.

### Removed

- **Breaking:** Figma: the desktop-MCP tools that the new REST implementation
  does not cover are gone (Code Connect, design-system rules, FigJam, and
  acting on the app's current selection). Tools now take a Figma URL, or a
  `fileKey` plus `nodeId`, instead of the current selection, and
  `figma.get_design_context` returns a textual layer tree instead of
  generated code.

### Fixed

- `zen --setup`: a model configured through the Kimi Code preset now stores
  at most a 256K-token context window instead of the 1M tokens the `/models`
  catalog advertises for `k3.1-pro`. A standard Kimi Code plan rejects
  requests above 256K with an HTTP 400 before the model can reply, so a
  freshly configured Kimi Code session failed on its first turn. Other
  providers are unchanged, saved configurations are not rewritten, and the
  metadata prompt of a reconfiguration can raise the limit on plans that
  support 1M.
- Remote providers with an API key (Chat Completions, Responses, Anthropic
  Messages) now compact the conversation automatically as it reaches the
  context limit, deciding with the prompt tokens the provider reports, and
  retry once with the compacted history when the provider rejects a request
  for its context length. Before, only the subscription providers and DS4 did
  this, so a Kimi Code session grew to 256K and was then rejected. For every
  provider, automatic compaction now also starts at exactly 95% of the budget,
  not only above it, and applies to any level past it.

## [6.1.2] - 2026-11-17

### Added

- **ZenCODECore API:** public helpers that the terminal and the macOS app now
  share instead of keeping their own copies: `StatusMetricsFormatting` (the
  text of the status metrics: token counts, the context window, speeds,
  subscription usage, durations), `CodeSyntaxVocabulary` (the keywords, types,
  and constants each code-block highlighter colors per language family),
  `TerminalGitStatusSummary.read(in:timeout:)` with
  `numstatSummary(from:)` and `untrackedFileCount(fromPorcelain:)`,
  `ToolMutationClassifier.isFileMutationTool(_:)`,
  `TerminalSubAgentSnapshotMailbox` (now with `throttle(interval:sleep:)`)
  with `TerminalSubAgentLifecycle` and `TerminalSubAgentReloadKey`, and
  `ResponseLanguageResolver.lockedDisplayName()` and `configuredDisplayName()`.
  `FeatureKit` adds `FeatureURLRedaction` and
  `FeatureIPAddress.normalizedHost(_:)`, which the Browser and Web features now
  share, and `FeatureMCPBridgeKit` adds `MCPClientError.indicatesPermissionDenied`
  and `messageIndicatesPermissionDenied(_:)`, which the host and the Xcode
  feature now share. The output of `zen`, of the macOS app, and of ACP is
  unchanged.

### Changed

- `zen --setup`: the first page of the provider menu now lists the providers
  that offer both an API and a subscription or a coding plan: OpenAI,
  Anthropic, Kimi, Z.ai, and Qwen. Z.ai API and Z.ai Coding Plan are condensed
  into the single Z.ai entry, which opens both. "Other API providers" keeps the
  API-only presets (OpenRouter, Grok API (xAI), Gemini, DeepSeek, NVIDIA API,
  Modal) and Custom. New presets: Grok API (xAI), Kimi Code, Qwen API
  (QwenCloud), and Qwen Token Plan, with the provider keys `xai`, `kimi-code`,
  `qwen`, and `qwen-token-plan`. Grok can be configured only with an xAI API
  key.
- `/artifacts` in the terminal chat lists each changed file on a single row
  with aligned columns (its turn, `in progress` for the turn in progress, then
  its status, its `+`/`-` counts, and its path), instead of a title and a
  second, misaligned row; the artifact's explanation stays in the header of
  the file's diff. `Esc` in a file's diff now goes back to the list, on that
  file, when the diff was opened from the list (the input panel's help says
  `Esc back`); the list's `Esc` and `q` still close the panel, and so does
  `Esc` in the diff that opens directly for a single changed file.
- `/subagent` in the terminal chat: `Esc` in the detail of a sub-agent picked
  from the list now goes back to the list, focused on that agent, instead of
  closing the panel (the input panel's help says `Esc back`). The list's `Esc`
  and `q` still close the panel, and so does `Esc` in the detail that opens
  directly, for the sub-agent named in the command or the only one in
  progress. The list keeps its layout and, as before, does not follow live
  updates: it comes back as it was opened, and the agent is followed again
  only when you open it.

### Removed

- **Breaking:** in the public API of `ZenCODECore`, symbols that nothing used
  any more, or that only forwarded to another API:
  `DirectToolExecutor.init(outputLimit:authorizationHandler:mcpRuntime:swiftFeatureRuntime:preferredWorkspaceRootURL:borrowedSubAgentToolExecutor:toolExecutionContext:subAgentContextualBackendFactory:subAgentProfileResolver:subAgentModelCatalogProvider:)`,
  which nothing called (the initializer with `subAgentProfileResolver:` reads
  the live model catalog); `ZenCODEACPBridge.handleMessage(_:)` (send the
  message as one JSON line with `handleLine(_:)`); the `workspaceRootURL:`
  methods of `MemoryService` (`readEntries`, `searchEntries`, `updateEntry`,
  `setArchived`, `deleteEntry`, and `archiveEntry`): use the `target:`
  variants with `.workspace(url)`, where `includeArchived`, `offset`, and
  `filter` now have defaults; `writeEntry(content:workspaceRootURL:category:tags:)`
  becomes `writeEntry(content:target:category:tags:)`, and
  `archiveEntry(id:workspaceRootURL:)` is `setArchived(true, id:target:)`; and
  `AgentSettingsModelManifestFactory.agentThinkingSelection(from:)`, which no
  longer converted anything: `ThinkingSelection` is now a type alias of
  `AgentThinkingSelection`, with the same cases and raw values, so the encoded
  model metadata is unchanged.
- **Breaking:** in `FeatureMCPBridgeKit`, the browser OAuth flow of the HTTP
  transport, which no feature package, template, or document used:
  `MCPBrowserOAuthConfiguration`, the case `MCPHTTPAuthentication.browserOAuth`,
  `MCPClientError.browserAuthenticationFailed`,
  `MCPBrowserOAuthCallbackServer`, the `MCPOAuth…` types, and the OAuth members
  of `MCPHTTPTransportClient` (`shouldUseBrowserOAuth`,
  `ensureOAuthAccessToken(requiringFreshLogin:)`, `performBrowserOAuthLogin()`,
  `loadOAuthMetadata`, `registerOAuthClient`, `makeAuthorizationURL`,
  `exchangeAuthorizationCode`, the PKCE, form-encoding, browser, and
  registration-persistence helpers, `defaultOAuthMetadataURL(for:)`,
  `isAuthorizationHeader(_:)`, `hasStaticAuthorizationHeader`,
  `oauthMetadata`, `oauthClientRegistration`, `oauthAccessToken`, and
  `oauthAuthenticationFlight`). `MCPHTTPAuthentication` keeps `.none`: the HTTP
  transport authenticates with the configured headers, as every feature of the
  repository already did. The target no longer depends on swift-crypto. Tool
  names, feature IDs, and wire formats are unchanged.

### Fixed

- Telegram: a response no longer loses parts of its Markdown on the way to the
  chat. Tables arrive as tables, with their header row, the alignment of each
  column, and their empty cells; quotations arrive as quotations, with the
  lists and code blocks they hold; `---` arrives as a divider; `~~text~~` is
  struck through; task-list items keep their box, ticked or not; and an
  ordered list that does not start from 1 keeps its numbers. HTML written in a
  response stays visible as text, so `Array<Int>` outside backticks no longer
  arrives as `Array`. An `http` link is still not clickable, but its address
  now follows its text, as `text (url)`, or stands alone when the text is the
  address; `https` and `tg` links are unchanged. An image arrives as a link
  labelled with its description, or with its address when it has none. A
  table with more than 20 columns arrives as a preformatted block with one
  line per row, and content nested deeper than Telegram accepts arrives as
  plain text. When Telegram refuses the rich message, the plain-text message
  sent instead keeps all of this too: the lines of a quotation start with
  `> `, a divider is `———`, a table has one line per row with its cells
  separated by ` | `, task items start with `☑` or `☐`, and ordered lists keep
  their numbers.
- Telegram: a long response is no longer cut without a word. The final
  response used to stop at 3,600 characters, and a response written before a
  tool call, a sub-agent's response, a permission request, or the change
  summary at 3,900, and a response lost its blocks after the hundredth; they
  now arrive whole. One longer than a Telegram message arrives as several
  messages, in order, split between paragraphs, list items, table rows (each
  part of a table repeats its header and alignments), or lines of code, and an
  ordered list split this way keeps counting; a response that would need more
  than four messages stops at the fourth, which ends with
  `… Response truncated.`. When Telegram refuses the rich message, the text
  sent instead is split into as many messages as it needs rather than cut at
  4,000 characters. The preview that shows a response while it is written no
  longer stops at 4,000 characters: it shows the part being written. The
  reasoning, the tool activity, the sub-agent status, and the task-graph card
  keep their 3,900-character limit.

## [6.1.1] - 2026-11-16

### Added

- ACP: `/tasks` shows the session task graph and controls its tasks, as the
  terminal and Telegram do: the bare command (also `status`, `list` and `ls`)
  answers with the graph as text, `/tasks show <id>` (also `get`) with one task,
  and `/tasks retry <id>`, `/tasks cancel <id>` and `/tasks clear` run the action
  and answer with the graph it left. The command is listed in
  `available_commands_update` and never reaches the model. Its answer also
  publishes the standard ACP `plan` update with one entry per task, so a client
  that renders the plan as the session's tasks shows that section on demand.
- ACP: the session's task graph drives the client's Tasks section by itself, as
  the terminal and the host app show it. A session keeps an observer of its
  graph for the whole incarnation, so the `plan` update follows every change — a
  graph restored with the session, a turn run from the linked Telegram chat, a
  change between two turns — and not only the changes a generating prompt
  publishes. A turn publishes the section through its own update pipeline, so it
  never overtakes the content that turn produced, and keeps that pipeline until
  the final section drained; the session's observer takes over from there, and a
  turn that ended by cancellation publishes its last graph at its end. Both
  paths share the session's projection, so a section is written once per change
  and never goes back to an older graph.

### Changed

- `local.delete` no longer asks for consent when the target stays inside the
  session's working directory, the folder the session is already authorized to
  modify. It still asks when the target escapes that directory: an absolute
  path outside it, a relative path that climbs out with `..`, a path that
  reaches outside through a symlinked parent, or the working directory root
  itself. Deleting a symlink that lives inside the working directory stays
  ungated, because removing the link does not touch its target.

- With the in-process DS4 engine, in the terminal chat, the header of the live
  file write or edit preview names the tool canonically (`local.writeFile`,
  `local.append`, `local.editFile`, `local.replace`) instead of the short labels
  `write`, `append`, `edit`, and `replace`. The compact tool block that follows
  omits its own header and target only when it comes right after the preview of
  the same call, with the same tool and path and no other output in between,
  and the channel is an interactive terminal: the block does not repeat the
  path and keeps only its status row (`⏳`, then `✅` or `⚠️` with the elapsed
  time). When a message, an overview, or any other output lands between the end
  of the preview and the start of the block, when the path differs or was never
  shown, or on a non-interactive channel, the block keeps its header and target
  as before. This applies only to those four tools: `local.multiEdit` and
  `local.applyPatch` are unchanged, and ACP, Telegram, the macOS app, saved
  sessions, and sub-agents do not receive the preview.

- Conversation compaction reduces the context more. Its target is now 30% of
  the available prompt budget (after output, overhead and wire-inflation
  reservations) instead of 50%, for every context window. At 50% a compacted
  session was back at the trigger after little new work, so it compacted
  often: a 256k-token window kept up to 128k tokens and now keeps at most
  76.8k, and a 1M-token window up to 300k instead of 500k. The 95% trigger is
  unchanged, and the target is not a guarantee: indivisible system context and
  tool-safe recent turns keep the existing material-progress fallback.
- Compaction no longer renders the recent windows that cannot fit its target
  before the ones that can. The result is the same; on a long session the
  search takes a fraction of the time (a 3,000-message, 850k-token history went
  from seconds to about 0.2 s in a debug build).

- macOS app: the artifacts sidebar groups the file artifacts of a session as a
  `List` with one section per artifact turn, so the `Turn N · K files` header
  of a turn sticks at the top of the sidebar while its section scrolls. The
  cards, their spacing, and the empty state are unchanged.

- In the agent list that `/subagent` opens when more than one sub-agent is in
  progress, each agent now shows its fields one per row, in the order of the
  agent's detail (`id:`, `agent:`, `task:`, `model:`), with the labels muted
  and the values aligned on the same column. `task:` and `attempt:` are new in
  the list: the task id comes with its attempt on the same row when it is
  known (`task:  parser-core · attempt: 2`). The `id:` of an agent whose name
  another agent shares is a row of its own, the first of its block, and no
  longer follows the name, which is shown alone. A field the agent does not
  have is left out, and an agent without fields shows only its name. The list
  still shows what the agents had when it opened, with no status, activity, or
  counters; the keys are unchanged.

- macOS app: the menus of the commands (`/models`, `/think`, `/agents`,
  `/tools`, `/skills`, `/sessions`, `/open`, and the others) now open in a
  popover instead of a sheet of the window. The menus of a command launched
  with a toolbar button (agent, model, thinking, tools, skills, tasks) open
  under that button, with the arrow pointing at it; all the others (a typed
  command, a menu item, a button chosen from the toolbar's overflow menu)
  open above the composer, with the arrow pointing at the composer. Esc or a
  click outside the popover cancels the menu; ↑, ↓, typing, Return, and Space
  are unchanged. The list grows with its rows up to a maximum height and then
  scrolls, and it does not shrink while you filter. A menu that waits while a
  sub-agent tab shows opens again when you select the Chat tab. The tool
  consent and the request for a line of text stay sheets of the window, over
  any tab.

### Removed

- The free-form `role` of sub-agents: the string the coordinator passed to
  `agent.create` (`worker` by default), which models filled with the profile
  name, so it repeated the `agent:` line. The `role:` line is gone from the
  `👥 Sub-Agents` overview in the terminal, from the `/subagent` detail and
  list, and from the sub-agent card and tab of the macOS app. The
  `agent.create` schema no longer has `role`, and a `role` the model still
  sends, in an item or at the root, is ignored without error. The system prompt
  of a delegated sub-agent no longer has its `Role:` line, the sub-agent list in
  the results of `agent.create`, `agent.list`, `agent.get`, `agent.wait`, and
  `agent.close` no longer has `role=`, and the ACP tool call of a sub-agent
  without a task is titled with the agent's name alone instead of
  `<name> — <role>`. The coordinator's system prompt and the hidden `/plan` and
  `/review` prompts no longer ask for a role; a Planner is recognized by its
  name `plan-author` and the `planner` role of its profile.
- **Breaking:** in the public API of `ZenCODECore`,
  `DirectSubAgentRuntime.AgentSnapshot.role`,
  `DirectSubAgentRuntime.RequestedAgentPayload.role`, and
  `DirectSubAgentRuntime.BackendContext.requestedRole` are removed, with the
  `role:` and `requestedRole:` parameters of their initializers, and so is the
  `role:` parameter of `DirectSubAgentRuntime.systemPrompt(...)`, with no
  replacement. The profile role (`profileRole`) is unchanged.

## [6.1.0] - 2026-11-15

### Added

- With the in-process DS4 engine, the terminal shows a file while the model is
  still writing it, as ds4-agent does. For `local.writeFile`, `local.append`,
  `local.editFile`, and `local.replace`, a header row with the target path is
  followed by the text of the call as it is generated; the old and new text of
  an edit start with `- ` and `+ `. A finished row is repainted with the syntax
  colors of the file's extension when it is plain ASCII and narrower than the
  terminal, and stays as written otherwise. Nothing is cut: a long file scrolls
  in full. The compact tool block follows as before once the call is complete,
  and every other tool, `local.multiEdit` and `local.applyPatch` included, is
  unchanged. The preview is drawn only by the terminal chat: other providers do
  not produce it, and ACP, the headless and JSONL output, Telegram, the macOS
  app, saved sessions, and sub-agents do not receive it. For host apps,
  `DirectAgentEvent` gains the case `toolCallPreview` and
  `ChatSessionPresenter` the method `presentToolCallPreview(_:)`, with a no-op
  default.
- `/sessions memory` prints the project-memory block that was sent to the model
  with the last prompt of the current session, exactly as it was sent, followed
  by one line with its size in characters and an estimate of the tokens it
  takes (four characters per token, not the model tokenizer's count), or says
  that the prompt was sent without one. It also works in a session loaded from
  a saved one, whose prompts keep the block they were sent with. `memory` is
  now a keyword of `/sessions`, so `/sessions memory` no longer saves a session
  with that name.
- ACP clients can delete a conversation with `session/delete`, which
  `initialize` now declares in `sessionCapabilities` next to `close` and
  `resume`. The session is closed as `session/close` closes it, if the agent
  still runs it, and the saved sessions that ACP saved for its id are deleted
  from every project, each with its DS4 checkpoint and its entry in
  `sessions.json`; a saved session the user saved with `/sessions` under the
  same id stays. Deleting a session that does not exist, or was already
  deleted, succeeds; a saved session that cannot be removed fails the request.
- ACP clients can list the conversations they can reopen with `session/list`,
  which `initialize` now declares in `sessionCapabilities` too. It lists the
  sessions that ACP saved by itself, the ones `session/delete` deletes, so a
  deleted session is no longer listed: one entry per session id, the most
  recently saved first, with its `sessionId`, its `cwd`, the name of its saved
  session as `title`, and the time it was last saved as `updatedAt`. A `cwd`
  lists only the sessions saved in exactly that working directory, resolved as
  `session/new` and `session/load` resolve it; without it every project is
  listed. A page holds 50 sessions, and `nextCursor` leads to the next one.
  The sessions saved with `/sessions` and a session without turns are not
  listed, and listing restores or changes nothing.
- An agent can have a tool it lacks built on its own initiative. When its
  session has the `sub-agents` tool and the project sees a delegatable profile
  with the `builder` role, the system prompt lets the model delegate the
  construction of a missing, reusable tool to that profile with `agent.create`,
  instead of stopping or asking you to switch to `/agents Builder` and run
  `/feature`. The Builder sub-agent scaffolds a disabled feature, implements it,
  runs `feature.validate` and `feature.build`, enables it only after both
  succeed, and reports the tools it built; when a generated feature already
  provides the capability, it rebuilds that one (`feature.validate`,
  `feature.build`) and makes sure it is enabled instead of duplicating it, and
  when a bundled or optional feature provides it, it rebuilds nothing and
  reports that you have to select it with `/tools`. Every profile with the
  `builder` role works this way, an existing `agents.json` included.
  `feature.scaffold`, `feature.build`, `feature.install`, and `feature.enable`
  refuse a delegated Builder, before it writes, builds, or enables anything, a
  feature whose tool names, aliases, or prefixes start with the namespace of a
  core tool (`local.readFile.pdf`) or collide with another loaded feature, and a
  reload of the bundles drops the exposure of a feature whose loaded routing no
  longer passes; the `mcp-bridge` template is available on macOS only. A
  Builder you run yourself is not checked. The generated feature it built and
  enabled is exposed to the session that delegated it: its tools are in the
  tool list from the model's next round, in the same turn, without `/tools` and
  without a new session, and the result of the next `agent.*` call announces
  them once, naming only the tools the session can call (at most 20 per
  feature, then `and N more`). Only a generated feature qualifies: one whose ID
  is not a catalog ID (never a bundled or optional feature, nor a local copy
  that keeps its ID), built under `~/.zencode/features/` and loaded from the
  executable that build produced; an existing generated feature qualifies only
  if the Builder rebuilt it in that delegation. Only that session gets the
  tools; a sub-agent created with the same profile sees them by reading that
  session's exposures, and a revocation reaches it at once, while a sub-agent
  with another profile does not. They never include a `feature.*` management
  tool or the name of a core tool. They last until the conversation ends (a
  full reset or the shutdown of a runner ends the sessions of that runner), the
  session's agent changes, or the feature is disabled or deleted; a build whose
  task was cancelled registers nothing.
  Only the exposure is transient: the feature stays built and enabled on disk,
  so a session with no tool restriction sees it like any other enabled feature,
  and after a restart you select it from `/tools`. `/tools` shows an exposed
  feature ticked, and the selection you confirm is authoritative: a feature
  left ticked stays selected, and one you untick is no longer exposed.
  **Security:** a generated tool that the Builder sub-agent wrote or rebuilt
  becomes callable in the session without the explicit `/tools` step, without
  the workspace access request that selecting a generated feature in `/tools`
  brings, and without a consent request of its own; `local.exec` and the
  destructive tools still ask, but nothing asks before the new tool first runs.
  The namespace check is not a sandbox: the Builder can rewrite the package
  files, `feature.json` included, after the build, and a restart or the reload
  of another session can load the new manifest, whose feature can then claim
  another namespace for the sessions that select it or whose tool list makes it
  relevant, as with a Builder you run yourself.
  To turn the capability off, remove the Builder profile from the profiles
  associated with the project with `/agents`, or remove `sub-agents` from the
  session's tools. See [Docs/builder.md](Docs/builder.md#autonomous-feature-development).
- The terminal now shows what voice mode does: while it is on, the input panel
  names its state at the end of the mode text, for example `Prompt · voice on`:
  `voice starting` until it hears the microphone, `voice on` while it listens,
  `voice reading` while it reads aloud, and `voice paused`. On Linux `voice
  starting` also shows while the speech recognizer loads again after a reading,
  so you can see when you can speak. The app's status bar shows the start too,
  as an outlined microphone (`Voice mode: starting`). For apps that embed
  ZenCODE, `VoiceModeSessionState` has the new `isStarting`, and a voice
  controller reports whether it hears the microphone with the new
  `VoiceModeCallbacks.listeningChanged`; both are additive.

### Changed

- The agent list that `/subagent` opens when more than one sub-agent is in
  progress shows more than their names. Each agent takes a block: its name,
  followed by its id, muted, when another agent has the same name, then,
  indented, its role and, on the next row, its agent and its model, labeled
  as in the agent's detail; a field the agent does not have is left out, and
  a long role is cut at the edge of the panel. The focused agent is marked on
  every row of its block, a blank row separates the agents when the whole list
  fits, and otherwise the list shows only whole agents around the focused one,
  with the bottom border counting the agents shown (`3–5/8`). The list shows
  what the agents had when it opened; the keys are unchanged.
- In the terminal chat the file artifacts of a turn are no longer written in
  the conversation, neither the ones of each tool call while the model works
  (the delegated ones included) nor the ones that only the end of the turn
  finds: they are seen with `/artifacts`. The `Summary` at the end of a turn,
  `/changes`, and `/changes diff` are unchanged, and so are the app, Telegram,
  and ACP clients.
- `/artifacts` in the terminal chat opens a panel above the input panel, with
  the layout and the keys of `/subagent`, instead of printing every artifact.
  It lists the changed files, one entry per file and turn, the turn in progress
  first (marked `in progress`) and then the most recent turns: the status, the
  path, and the `+`/`-` counts of the file, its turn, and the artifact's
  explanation when it has one. `Enter` opens the diff of the file, numbered and
  colored as the artifacts were in the chat, with the changed lines and their
  context; with a single changed file the diff opens directly. `↑`/`↓`, `PgUp`,
  `PgDn`, `Home`, and `End` scroll it, `Esc` closes the panel (`q` too in the
  list), and the prompt stays usable below the diff. The panel works while the
  model is working and follows the new artifacts and the end of the turn,
  keeping the focused file and the scroll position. It replaces the `/subagent`
  detail and is replaced by it, and closes like it for a consent request, a
  menu or a line prompt, and the end of the session. Without the interactive
  terminal layout `/artifacts` still prints the artifacts of the finished
  turns; it still accepts no arguments.
- In voice mode on macOS, with the Send mode "After a pause", a yes or no that
  answers a live-chat question ("Do you want me to read it?", "Do you want to
  reply?") no longer waits for the pause, 5 seconds by default: it is sent as
  soon as speech recognition has finalized it, as it already was with the Send
  mode "On a word". On Linux it is still sent after the pause.
- `/voice pause` on macOS now closes the microphone instead of discarding what
  it hears, and `/voice resume` opens it again.
- In voice mode on macOS, what you say over a long answer is no longer taken
  for the echo of the answer. The residual-echo filter dropped recognized text
  when most of its words occurred anywhere in the answer being read, which a
  long answer made true of nearly any short sentence; it now drops text only
  when its words repeat a passage of the answer in order.
- The instruction that voice mode adds to a prompt (short sentences, comments
  while working) is no longer sent while voice mode is starting, before it
  first hears the microphone, since nothing is read aloud yet.

### Removed

- **Breaking:** the public API of `Sources/ZenCODECore/Chat` that no package of
  the repository used is removed, as an announced exception to its semantic
  versioning (see "Announced migration: unused Chat API" in the Compatibility
  Contract of `Docs/architecture.md`):
  `ChatSessionHost.init(configuration:toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:userHomeDirectoryURL:sleepAssertionReason:)`
  (build the runner with
  `ChatSessionRuntimeFactory.makeSessionRunner(toolAuthorizationHandler:featureRuntime:mcpRuntime:backendFactory:)`
  and pass it, with a
  `ChatSessionEnvironment(configuration:featureRuntime:userHomeDirectoryURL:)`,
  to `ChatSessionHost(runner:environment:sleepAssertionReason:)`);
  `ChatSessionStateReducer.init(controller:defaultOrigin:epoch:)` (use
  `init(sessionID:workingDirectory:defaultOrigin:state:epoch:)` with the
  controller's `sessionID`, its `workingDirectory` and a `ChatSessionState` of
  its `selection` and `savedSessionState`);
  `ChatToolConsentAuthorizer.recordAlwaysDecision(for:)`, with no replacement;
  `ChatModelCatalog.providerGroups()` (use the static `providerGroups(_:)`
  with `availableModels()`); `ChatSessionEnvironment.persistsSelections` (a
  selection is persisted exactly when `hostedModels` is `nil`); and the enum
  cases `ChatSessionNotice.agentSelectionUsage` and `ChatTurnOrigin.headless`,
  which no operation and no turn used any more, with no replacement. A
  `switch` over `ChatSessionNotice` or `ChatTurnOrigin` that has a case for
  them no longer compiles: drop it. This changes source compatibility only:
  the output of `zen` and the ACP wire are unchanged.
- **Breaking:** public symbols of the library modules `FeatureKit` and
  `FeatureMCPBridgeKit` that no feature package of the repository used are
  removed, so an external feature package that used them must adapt.
  `FeatureKit`: the variadic overload `buildInputSchema(required:_:)` (use
  `buildInputSchema(_:required:)` with an array of `SchemaProperty`);
  `WorkingDirectoryInput.resolvedWorkingDirectory()` (use
  `firstNonBlank(input.workingDirectory, input.path)`);
  `FeatureInvocationResponse.init(output:)` (use
  `FeatureInvocationResponse(ok: true, output: value, error: nil)`); and
  `FeatureManagedProcess` with `FeatureManagedProcessOutput`,
  `FeatureManagedProcessExit` and `FeatureManagedProcessError`, the owner of a
  resident child process, with no direct replacement (`FeatureProcessRunner`
  runs one-shot processes and `FeaturePersistentProcess` drives children that
  speak the JSON-lines protocol). `FeatureMCPBridgeKit`:
  `MCPServerConfiguration.usesHTTPTransport` (use `endpointURL != nil`) and
  `MCPNotificationWithoutParams` (use `MCPNotification<Params>`). Tool names,
  feature IDs, JSON envelopes, wire and persisted formats, and `--list-tools`
  output are unchanged.
- **ZenCODECore API:** unused `public` symbols without callers in ZenCODE, its
  macOS app, or its feature packages are removed:
  - `TerminalChat` forwarders that `ChatSessionController` superseded:
    `activeSessionCacheKey`, `activeSessionHistory`, `activeSessionTranscript`,
    `activeSessionSystemPromptOverride`, `activeSessionDynamicContextOverride`,
    `activeCheckpointTree`, `manualModelIDOverride`,
    `manualThinkingSelectionOverride`, `selectedSkillNames`,
    `lastFileChangeSummary`, `queuedPlans`, `taskGraphObserverTask`,
    `availableSkillsCache`, `effectiveModelID(selectedAgent:manualModelIDOverride:manifest:)`,
    `effectiveThinkingSelection(manualThinkingSelectionOverride:hostedModel:explicitModelID:agentModelID:agentThinkingSelection:manifest:)`,
    `splitAttachmentCommandArguments(_:)`, and the file-change helpers
    `publishFileChangeSummaryIfNeeded(from:)`,
    `collectFileChangeSummaryIfNeeded(from:sessionID:history:turnID:)` and
    `renderFileArtifacts(_:columnWidth:isEnabled:)`, whose width and ANSI
    parameters were already ignored.
  - `TurnFileChangeCoordinator.latestFileChangeSummary()`,
    `replaceLatestSummary(_:)`, `clearLatestSummary()` and
    `undoLatestChanges()`: `/undo` reverts through
    `TurnFileChangeUndoService.undoLatest(summary:baseDirectoryURL:)`, which is
    unchanged.
  - More `TerminalChat` adapters that `ChatSessionController` and the session
    host superseded: agent selection (`handleAgentsCommand(_:)`,
    `applyAgentSelection(_:)`, `applyAgentProfile(_:)`, `agentSelectionItems()`,
    `agentSelectionDetail(_:)`, `agentSelectionKey(_:)`,
    `parseAgentSelection(_:availableAgents:)`, `printAgentSelectionStatus()`,
    `renderAgentList(agents:)`, `renderSelectedAgent(_:)`,
    `renderAgentSelectionUsage()`,
    `renderAgentModelBindings(agents:selectedAgent:)`,
    `renderProjectAgentAssociation(associated:projectName:)`,
    `projectAgentMenuHelpLines`,
    `projectAgentMenuInitialAssociation(_:savedSelection:)`,
    `projectDisplayName(_:)`), model and thinking menus
    (`selectModelInteractively()`, `selectThinkingInteractively()`,
    `selectableModelManifests()`, `selectedAgentModelBinding(for:)`,
    `promptForModelSelection(models:message:)`,
    `promptForThinkingSelection(model:)`, `renderModelList(models:message:)`,
    `renderThinkingList(model:options:selected:)`, `modelSelectionItems(_:)`,
    `thinkingSelectionItems(_:)`, `modelThinkingSuffix(_:)`,
    `modelThinkingDetail(_:)`, `thinkingSuffix(_:)`), saved sessions and
    checkpoints (`handleSessionsCommand(_:)`, `handleSavedSessionList()`,
    `handleSavedSessionDelete()`, `startNewSession()`, `saveActiveSession()`,
    `saveCurrentSession(named:)`, `compactCurrentSession()`,
    `recordSavedSessionIndex(_:)`, `renderSavedSessionList(_:)`,
    `savedSessionSelectionItems(_:)`, `savedSessionDetail(_:)`,
    `savedSessionDisplayHistory(_:)`,
    `savedSessionCacheKey(name:workingDirectory:)`, `savedSessionTimestamp(_:)`,
    `savedSessionTokenCountText(_:)`, `renderSessionSelectionUsage()`,
    `restoreFromCheckpoint(_:entryID:)`, `restoredAgent(for:)`,
    `loadSavedSession(_:)`, `loadSavedSession(_:checkpointEntryID:)`), and
    prompt and rendering helpers (`activePlan`,
    `currentSystemPrompt(allowedToolNames:)`,
    `currentPromptSections(allowedToolNames:)`,
    `selectedToolSelectionNames(_:)`,
    `toolSelectionChangedMessage(previousAllowedToolNames:currentAllowedToolNames:)`,
    `toolCompletionSummary(toolCall:result:)`,
    `terminalColumnCount(forceRefresh:)`, `renderActiveTools(_:)` (the
    `renderActiveTools(_:items:selectedKeys:)` overload remains) and
    `renderSubAgentOverview(_:modelTitleResolver:)`). The two public
    initializers,
    `init(configuration:stdinIsTerminal:sessionHost:permissionAuthorizer:)` and
    `init(configuration:stdinIsTerminal:sessionRunner:permissionAuthorizer:)`,
    are internal now: start the chat with
    `AgentRuntimeLauncher.runTerminalChat(…)`.
  - Terminal and process helpers:
    `TerminalCheckboxMenu.promptLineOffActor(title:prompt:defaultValue:allowEmpty:help:reservedBottomRows:)`,
    `TerminalInteractiveLineReader.readLine(prompt:)`,
    `TerminalGitStatusSummary.zero` and `adding(_:)`,
    `ZenCODECommandLineRunner.shouldRunAsCommandLine(arguments:)` and
    `main(backendFactory:)` (`main(arguments:backendFactory:)` remains),
    `ZenCODECommandLineArgumentSanitizer.containsCocoaLaunchArguments(_:)`, and
    `StdioLineReader.readLine()` and `drainBufferedLines(waitMilliseconds:)`.
  - Session runner:
    `AgentCoreSessionRunner.streamPrompt(_:configuration:attachments:authorizeTool:onToolWillExecute:borrowedSubAgentToolExecutor:toolProviders:)`,
    `cancelActivePrompt()`, `isAvailable`, `resolveSharedChatMentionHandle(_:)`,
    `resumeTaskGraph(_:workingDirectory:)` (it stays on
    `SessionTaskOrchestrator`), `taskGraphSnapshots(sessionID:)` (use
    `SessionTaskOrchestrator.graphSnapshots(sessionID:)`), the
    `AsyncThrowingStream` variant `preloadModel(configuration:)`
    (`preloadModel(configuration:onEvent:)` remains), the
    `replaceSessionHistory(id:history:)` overload without a session generation,
    `saveSession(id:named:…)` and `savedSessions(for:supportDirectoryURL:)` (use
    `TerminalSessionStore`, or `ChatSessionController` to save a session), and
    the `AgentCoreSessionRunnerError` enum (`cannotCompactDuringActivePrompt`,
    `missingSessionSnapshot`). `AgentCoreBackend.activeToolDescriptors()` (use
    `activeToolDescriptors(sessionID:)`) and the public
    `AgentCoreBackend.init(configuration:mcpRuntime:swiftFeatureRuntime:backendFactory:)`:
    the backend can only be created inside the module.
    `AgentSharedChatCoordinator.reset(roomID:)`,
    `AgentSharedChat.maximumParticipantNameUTF8Length` (names stay limited to
    `maximumParticipantNameLength` Unicode scalars),
    `AgentEngineCheckpointSaveOutcome.wroteCheckpoint` and
    `AgentRuntimeAttachment.init?(kindRawValue:fileURL:data:contentType:originalFilename:)`.
  - Task graphs, checkpoints and file changes:
    `SessionTaskGraphStore.save(_:workingDirectory:fileManager:)` (use
    `compareAndSwap(_:replacing:workingDirectory:fileManager:)`),
    `SessionTaskOrchestrator.recordAttemptProgress(sessionID:graphID:taskID:attemptID:output:)`
    and the public `checkpoint(sessionID:)` and
    `restoreCheckpoint(_:interruptActiveAttempts:)`,
    `TaskStatus.init(normalizing:)`, `SessionCheckpointTree.activePath`,
    `SessionCheckpointEntry.message`, `SessionFileArtifactHistory.reset(for:)`,
    `TurnFileChangeCoordinator.init(workspacePath:)` and
    `TurnFileChangeTracker.init(workspacePath:)` (use
    `init(baseDirectoryURL:)`), `TurnFileChangeSummary.decode(from:)` and
    `encodedString()`.
  - Compaction, prompts and configuration:
    `AgentConversationCompactionPolicy.defaultRecentMessageCount`,
    `minimumSummaryCharacters`, `priorMemoryBudgetFraction`,
    `minimumPriorMemoryCharacters` and
    `priorMemoryCharacterBudget(forSummaryCharacters:)`;
    `AgentConversationCompactionSupport.compactedMessagesIfNeeded(_:maxTokens:force:)`
    (use `compactedMessagesIfNeeded(_:budget:force:)` with
    `AgentConversationCompactionBudget(contextWindowTokens:)`) and
    `conversationMemorySummary(priorSummary:olderMessages:maxCharacters:)`;
    `AgentSessionComposition.standardSystemPrompt(…)` and
    `appProvidedSystemPrompt(…)` (use `standardPromptSections(…)` and
    `appProvidedPromptSections(…)`);
    `AgentCoreAppSessionFactory.resolvedSystemPrompt(…)` and
    `memoryToolEnabled(_:)`, and the ignored `selectedSkillNames:` parameter of
    `resolvedPromptSections(…)`; `AgentCoreAppSessionRequest` and
    `AgentCoreAppSessionFactory.makeConfiguration(request:)` (compose a session
    configuration with `AgentCoreSessionConfigurationBuilder`, as the chat
    does; `resolvedPromptSections(…)` is the only member of the factory left),
    and with them the cache key format `app-session-cache-v2:<hash>:<hash>`,
    which only that method produced and no code read;
    `AgentStandaloneSystemPrompt.prompt(cwd:…)`
    (use `promptSections(…)` and `combinedPrompt`);
    `SystemPromptBuilder.prompt(_:)` with `SystemPromptRequest`,
    `standalonePrompt(cwd:…)`,
    `appendingTaskOrchestrationSection(to:allowedToolNames:)` and the two
    `delegatableAgentsSection` overloads without a `snapshot:` argument;
    `SystemPromptBuilder.defaultAgentInstructions(memoryToolEnabled:)`, now
    `defaultAgentInstructions()`, and the ignored `memoryToolEnabled:` argument
    of `standalonePromptSections(…)`;
    `AgentProfile.promptSection(memoryToolEnabled:)` (the `promptSection`
    property remains); `AgentConfiguration.runtimeConfiguration`, already
    deprecated.
  - Settings, profiles and delegation: `AgentProfile.capability`,
    `defaultModelID` and `modelProvider` (use `defaultModelBinding`, `modelID`
    and `thinkingSelection`), `AgentProfileStore.isReviewerAgent(_:)`; the
    typealiases `AgentDS4Backend`, `AgentDS4PathGuardError` and
    `AgentDS4RuntimeManifestError`, `AgentDS4RuntimeManifest.Backend` and
    `resolveModelURL(fileManager:)` (`resolvedModelURL(fileManager:)` remains);
    `AgentPermissionsManifest.appendingLocalExecAllowedCommand(_:)` and
    `AgentPermissionsManifestStore.save(_:to:)`;
    `AgentModelProviderKind.displayTitle`, the `runtime` alias of `ds4Runtime`
    on `AgentRemoteProvider`, `AgentModelSelection`,
    `AgentSettingsModelManifest` and `AgentSettingsProviderManifest`,
    `AgentSettingsManifest.isEmpty` and
    `AgentProviderKeyMigration.Report.didMigrate`;
    `AgentDelegationCatalog.liveModels()` (use `liveSnapshot()`),
    `canonicalModelID(forReference:providerHint:models:)`,
    `roster(agents:models:)` and `resolvedBindings(for:models:)` (use the
    `snapshot:` variants with `.available(models:)`),
    `AgentDelegationCatalogSnapshot.isAvailable`,
    `ResolvedAgentModelBinding.providerID` and
    `ProjectAgentSelectionStore.isAssociated(_:workspaceRootURL:fileManager:)`
    (use `isAssociated(_:selection:)`).
  - Memory and thinking: `MemoryService.restoreEntry(id:workspaceRootURL:)` (use
    `setArchived(false, …)`), `graphURL(workspaceRootURL:)` and
    `graphURL(target:)`; `MemoryEntryFilter.isEmpty` and the public
    `matches(_:)` over a `MemoryEntry`;
    `MemoryService.entry(id:workspaceRootURL:)` (use `entry(id:target:)`) and
    `MemoryService.toolUsagePromptSection()`;
    `MemoryToolContext.init(workingDirectory:currentDate:currentTimeZone:)` and
    `MemoryToolContext.workingDirectory` (use
    `init(graphTarget:currentDate:currentTimeZone:)`);
    `ThinkingSelection.displayTitle` and `menuTitle`;
    `ThinkingBoundarySpacingNormalizer.normalized(_:startsInThinking:)`.
  - The synchronous memory API deprecated since 1.1.x no longer exists: the
    blocking `MemoryService` wrappers
    `readEntries(scope:workingDirectory:includeArchived:limit:)`,
    `readEntries(scope:workspaceRootURL:includeArchived:limit:)`,
    `searchEntries(query:scope:workingDirectory:includeArchived:limit:)`,
    `searchEntries(query:scope:workspaceRootURL:includeArchived:limit:)`,
    `writeEntry(content:scope:workingDirectory:)`,
    `writeEntry(content:scope:workspaceRootURL:)`,
    `updateEntry(id:content:scope:workspaceRootURL:updatedAt:timeZone:)`,
    `replaceEntry(id:content:scope:workspaceRootURL:)`,
    `archiveEntry(id:scope:workingDirectory:)`,
    `archiveEntry(id:scope:workspaceRootURL:)`,
    `setArchived(_:id:scope:workspaceRootURL:)` and
    `deleteEntry(id:scope:workspaceRootURL:)`, the synchronous
    `MemoryTool.execute(_:context:memoryService:)`,
    `MemoryEntry.normalizedContent(_:)` and `MemoryLegacyBridgeError` are
    removed. Use the async `MemoryService` methods with `workspaceRootURL:` and
    `try await` (`readEntries`, `searchEntries`, `writeEntry`, `updateEntry`,
    which also replaces `replaceEntry`, `archiveEntry`, `setArchived` and
    `deleteEntry`), `MemoryTool.executeAsync(_:context:memoryService:)` and
    `MemoryContent.normalized(_:)`.
  - Remote providers and catalogs:
    `RemoteGenerationClient.chatCompletionsWireHistoryMessages(from:requiresReasoningContentPlaceholder:)`
    (use `chatCompletionsWireHistoryMessages(from:replayPolicy:)`) and the
    public `responseFunctionCallPayload(from:)` overload;
    `RemoteModelCatalogClient.fetchModelMetadata(baseURL:modelID:apiKey:)` with
    `OpenRouterModelMetadata`;
    `ChatCompletionsStreamParser.toolPayloads(from:)`,
    `ResponsesStreamParser.toolPayloads(from:)`,
    `RemoteToolWireCatalog.binding(forToolName:)` and `wireToolCall(from:)` (the
    wire payloads come from `RemoteToolWireCatalog`);
    `AnthropicSubscriptionGenerationClient.isAvailable`,
    `ChatGPTSubscriptionGenerationClient.isAvailable` and
    `testIngestStreamObjects(_:)` (debug builds only); the console sign-in flows
    `AnthropicSubscriptionAuthService.signIn()` and
    `ChatGPTSubscriptionAuthService.signIn()` (the setup uses `startSignIn`),
    `ChatGPTSubscriptionAuthService.signInWithDeviceCode(notifyUser:)`,
    `AnthropicSubscriptionAuthService.removeCredentials()`,
    `AnthropicSubscriptionSignInSession.waitForCredentials()` and `cancel()`,
    `ChatGPTSubscriptionSignInSession.waitForCredentials()` and
    `submitAuthorizationInput(_:)`;
    `ChatGPTSubscriptionWebSocketPool.closeAll()` (use `shutdown()`, which is
    terminal and closes the transport only when the pool built it: a closed
    pool is not reused, build a new one); the typealiases `MCPClient`,
    `MCPErrorResponse` and `MCPRemoteTool` (use the types of
    `FeatureMCPBridgeKit`).
  - DS4: the typealiases `DS4InstalledModel` and `DS4InstallationReport`;
    `DS4InstallationSnapshot.totalDiskBytes`, `contains(relativePath:)` and
    `artifact(relativePath:)`; `DS4InstallationScanner.scan(rootDirectory:)`
    taking a `URL` and `scan(_:)` taking an `AgentDS4RuntimeManifest` (use
    `scan(rootDirectory:)` with a `String` path); `DS4ModelCatalog.entry(id:)`.
  - Tools, sub-agents and features:
    `DirectToolExecutor.isSubAgentCoordinationToolName(_:)`,
    `chatCompletionToolPayloads(sessionID:allowedToolNames:)`,
    `responsesToolPayloads(sessionID:allowedToolNames:)` and the initializer
    taking `subAgentBackendFactory:` (use `subAgentContextualBackendFactory:`);
    `DirectAgentToolCall.init(validating:name:argumentsObject:argumentsJSON:descriptorTitle:presentation:)`,
    `DirectAgentToolCallError` and `DirectToolError.category`;
    `DirectTodoRuntime.todosSnapshot(sessionID:)` and
    `isTodoOrTaskToolName(_:)`;
    `DirectMCPToolRuntime.discoverDescriptors(allowedToolNames:preferredWorkspaceRootURL:)`
    and `discoveryFamilies(allowedToolNames:)`;
    `ExternalToolAvailability.discoverableToolPrefixes(_:)` and the
    `resolvedAllowedToolNames(_:unavailableToolPrefixes:)` overload;
    `DirectToolCatalog.coreMutatingDescriptors`,
    `coreMutatingLocalFileAndTextDescriptors`, `coreMutatingMemoryDescriptors`,
    `coreMutatingTodoTaskDescriptors` and `coreMutatingSubAgentDescriptors` (the
    mutating core tools are `coreDescriptors` minus `coreReadDescriptors`);
    `DirectSubAgentRuntime.messageAgents(arguments:parentAllowedToolNames:)`,
    `defaultProfileResolver(for:)` (use `liveProfileResolver(for:)`),
    `recordCompletion(_:agentID:)`, `firstArray(_:in:)`,
    `resolvingModelBinding(for:profile:)` (use the `snapshot:` overload), the
    initializers `init(backendFactory:)`,
    `init(backendFactory:profileResolver:modelCatalogProvider:profileCatalogProvider:)`,
    `init(contextualBackendFactory:)`,
    `init(contextualBackendFactory:profileResolver:parentProfileID:parentProfileName:)`
    and
    `init(contextualBackendFactory:profileResolver:modelCatalogProvider:profileCatalogProvider:parentProfileID:parentProfileName:)`
    (`init(backendFactory:profileResolver:)` remains),
    `BackendContext.capability` (use `modelBinding?.capability`) and
    `RequestedAgentPayload.thinkingSelection` and `applying(modelBinding:)`;
    `SwiftFeatureRecord.isAdopted`, `SwiftFeaturePromotionReport.promotedPath`,
    `SwiftFeatureGeneratedManifest.promotable` (use `promotionReady`) and
    `SwiftFeatureRuntime.executeIfAvailable(toolCall:workingDirectory:)` and
    `canExecute(toolName:)`.
  - Telegram: `TerminalTelegramRouteRuntimeState` with its `ReplyTarget`;
    `TerminalTelegramControlService.init()` (the type has no public initializer
    left), `pendingConsentArtifact(offerID:chatID:)`,
    `inboundAttachmentFilenames(chatID:)` and
    `discardInboundAttachment(filename:chatID:)`;
    `TerminalTelegramPairingService.init(botToken:)` and `issuePairingGrant()`
    (use `issuePairingDeepLink(botUsername:)`);
    `TerminalTelegramRemoteCommand.init?(text:)` (use
    `invocation(text:)?.command`); `TerminalTelegramCommandRegistry.resolve(_:)`
    (use `resolveInvocation(_:)`) and `recognizedFormsByCommand`;
    `TerminalTelegramCommandSpecification.allForms`;
    `TerminalTelegramWireFence.validate(chatID:)` (use
    `validate(chatID:topicID:)`); `TerminalTelegramSessionRouter.delete(_:)`;
    `TerminalTelegramControlError.retryAfter` (the value stays in the
    `apiFailure` case);
    `TerminalTelegramInboundAttachmentGate.allowedImageMIMETypes`; and
    `TerminalTelegramPresenceLeaseManager.heldLease` and `isActive(_:)`.
  - Diagnostics and support: `ZenLogger.activeLevel`, `isEnabled`,
    `destinationDescription`, `disable()` and the
    `previewConfiguration(environment:supportDirectory:)` overload
    (`previewConfiguration(environment:)` remains); 21 `ZenLogCategory` cases
    that nothing logged under (`assistantBackend`, `applicationDelegate`,
    `cloudChatWorker`, `cloudKit`, `contentViewModel`, `installedModelCatalog`,
    `viewActions`, `remoteModelCatalogClient`, `remoteNotification`,
    `remotePrompt`, `bashToolExecutor`, `mcpClient`, `taskListSync`,
    `taskExecutionCoordinator`, `taskExecutionEngine`, `toolBackendResolver`,
    `toolDescriptor`, `turnGeneration`, `userInput`, `viewModel`,
    `conversationHistory`; `memory`, `sessionService`, `taskLifecycle`,
    `turnFileChangeTracker`, `viewModelRuntime` and `diagnostics` remain, and
    the `diagnostics-<name>` system-log categories do not change);
    `ZenDoctorReport.hasWarning`, `ZenDoctorStatus.label`,
    `SetupStatus.message`; `ZenFileService.saveSettings(_:fileManager:)` and the
    public
    `ensureRequiredFiles(settingsManifest:overwriteSettings:fileManager:)`.
  - ACP, headless JSONL and setup: `ZenCODEACPBridge.SessionOperationState`,
    `restoredACPClientSessionConfiguration(sessionID:params:workingDirectory:acpMCPDescriptors:selectedAgent:)`,
    `sessionConfiguration(from:allowedToolNames:)`,
    `toolCallProgressUpdate(for:workingDirectory:)`,
    `toolCallProgressJSONUpdate(for:workingDirectory:)`,
    `isAppSuppressedDiagnostic(_:)`, `isMetricsDiagnostic(_:)`,
    `toolKind(for:workingDirectory:)`, `toolIcon(for:)`,
    `displayToolTarget(for:)`, `patchDisplayTarget(from:)` and
    `compactJSONString(from:)` (the presentation functions remain on
    `ToolCallPresentation`); the typealiases `HeadlessJSONLProtocol` and
    `HeadlessJSONLWriter`; `ZenCODEHeadlessJSONLProtocol.version` (an alias of
    `schemaVersion`), `errorCategories` (use `ErrorCategory.allCases`),
    `error(_:runID:)` (use `error(runID:_:)`), `category(for:)` and
    `message(for:)` (use `publicError(for:)`), and
    `ZenCODEHeadlessJSONLWriter.write(_:)` and `write(response:)` (use
    `write(event:)` and `write(result:)`), with the JSONL format unchanged;
    `ZenCODEAgentProfileSetupRunner.configureInteractively()`.
- Internal code that nothing reached any more, and helpers only tests used:
  the `TerminalChat` forwarders `activeSessionTranscriptRetainedByteCount`,
  `launchFolderProjectsCache` (with its `LaunchFolderProjectsCache` alias),
  `fileArtifactHistory`, `planBrainstorming`, `pendingPlanApprovalPlanID`,
  `activeWorkflow`, `subAgentOverviewRefreshTask`,
  `subAgentOverviewRefreshInterval` and `onSubAgentOverviewTick` (tests set
  the controller's sub-agent overview refresher directly),
  `beginFileArtifactTurn(coordinator:)`, `modelReferences(for:)`,
  `isSubAgentDetailOpen` and the `FileArtifactTurnContext` alias; the unused
  `unavailableLocalSlashCommandMessage(for:)`,
  `renderHelpTextForCurrentAgent()`, `isTelegramCommandVisible()` and
  `isVoiceConfigured()`, with the
  `TerminalOptionalCommandAvailability.voiceEnabled` flag that only the last
  one read, and the test-only
  `visibleCommandDescriptors(builderAgentEnabled:telegramEnabled:ds4ModelEnabled:)`;
  the ignored `columnWidth` and `isEnabled` parameters of
  `renderFileArtifacts(_:includeHistoryHeadings:diffPresentation:)`; and
  `TerminalInteractiveLineReader.setPanelOverlay(_:isProcessing:)`, since a
  panel override is always set with its key routing.
- More internal code that nothing reached any more, and helpers only tests used:
  - Session runner and shared chat: the prompt registry of
    `AgentCoreSessionRunner` (`AgentCorePromptTaskRegistry`, its registration
    gate and `AgentCorePromptOutcomeTracker`), always empty in production, with
    the waits and cancellations built on it (`waitForPromptTasks(for:)`,
    `cancelAllPromptTasksAndWait()`, `clearActivePromptTask(id:)`) and
    `normalizedSavedSessionName(_:)`; the `AgentSharedChatCoordinator`
    inspection helpers `turnsInFlight(roomID:)`,
    `isAwaitingSourceRebuild(roomID:)`, `droppedEventCount(roomID:)`,
    `activeAutoTriggerID(roomID:)`, `activeAutoTriggerMessageCount(roomID:)`,
    `hasConsumedClaim(roomID:)` and `busyObserverCount(roomID:)`, with the
    write-only `Room.droppedEventCount`.
  - Chat controller, host and channels:
    `ChatSessionController.installSkillCommand(from:)`, `projectAgentChoices()`,
    `taskGraphObserverTask` and
    `currentSystemPrompt(allowedToolNames:responseLanguageSection:)`,
    `ChatSessionHost.removeIncarnationObserver(_:from:)`,
    `ChatSlotInteractionHost.activeHostGeneration`,
    `ChatSlotPresenter.isTurnOpen`, and `TelegramChannel.hasPendingReader` and
    `incarnationObserverToken`.
  - Planning, review and goal: the single-profile overloads
    `PlanningCommandKernel.planStartPrompt(goal:planner:)`,
    `planContinuationPrompt(state:planner:)` and
    `reviewDelegationPrompt(scope:reviewer:…)`,
    `planFromLatestAssistantMessage(in:createdAt:)`,
    `PlanningPointCollector.finalPlanPoints(forFinalText:)`, and
    `WorkflowCommandRuntimeState.disarm()` and `pendingCoordinatorMessage`.
  - `TerminalChat` command handlers and forwarders that
    `ChatSessionController.handleCommandLine(_:context:)` replaced:
    `handlePlanCommand(_:)`, `handleWorkflowCommand(_:)`,
    `handleReviewCommand(_:)`, `handleTasksCommand(_:)`,
    `handleRestoreCommand(_:)`, `handlePlanApprovalGoalReply(_:)`,
    `handlePlanBrainstormingReply(_:)`, `handleWorkflowContinuationReply(_:)`,
    `recordPlanIfNeeded(responseText:purpose:createdAt:points:)`,
    `recordWorkflowTurnOutcome(graphID:coordinatorMessage:)`,
    `synchronizeActivePlanStatus(from:result:)`, `isSubAgentToolEnabled`,
    `launchFolderProjectsForSelectedAgent()`, `plannerProfilesForDelegation()`,
    `reviewerProfilesForDelegation()`, `planID(from:)`,
    `savedPlanDeletionTarget(_:in:)`, `taskGraphOverviewSignature(_:)`,
    `savedSessionCommandAction(rawArguments:)`, `derivedSessionName(…)`,
    `boundedActiveSessionTranscript(_:maximumBytes:)`,
    `sharedChatMentionRoute(from:readableHandles:)`, the fixed texts of those
    commands (`planMissingGoalMessage`, `workflowResumeMarker`,
    `planDeleteUsageMessage` and similar) and the plan, workflow and review
    prompt builders. The files `TerminalChat+Review.swift`,
    `TerminalChat+Checkpoints.swift`, `TerminalChat+SessionUtilities.swift` and
    `TerminalChat+TranscriptRetention.swift` are gone.
  - Terminal rendering and input: `TerminalCheckboxMenu.renderMenuSequence(…)`,
    `renderFrameSequence(…)`, `clearFrameSequence(…)`, `RenderedFrame`,
    `readInputLine(rawInput:)`, `readKey(rawInput:)` and
    `readByte(rawInput:shouldCancel:)`;
    `TerminalInteractiveLineReader.readKey(pollTimeoutMilliseconds:)`,
    `homeCursorIndex(in:cursorIndex:)`, `endCursorIndex(in:cursorIndex:)` and
    `matchingPanelCommandSuggestions(text:cursorIndex:suggestions:)`; the plain
    `TerminalStatusBar.generationTokenCountsFragment(_:)`,
    `generationThroughputFragment(_:)` and `subscriptionUsageFragment(_:)` (the
    styled variants the bar draws remain) and `renderStatusOverlay()`;
    `TerminalResizeCoordinator.requestRefresh()` and
    `reservedBottomRows(fallback:)`; the `TerminalChatTextFormatting` adapter
    overloads; `ToolSnippetRenderer.numberedCodeSnippetLines(_:indentation:)`;
    `TerminalPressAndHold.supportedBases`, `TerminalPromptDictation.isActive`,
    `TerminalStyle.FileChange.hunk` and
    `TerminalOutputSynchronization.writeOverlay(_:output:sink:)`; and the
    final-response branch of the sub-agent overview in
    `TerminalSubAgentOverviewLayout`, which production always disabled (complete
    answers still appear through `markdownResponses(_:)`).
  - Memory engine: `MemoryEngine.save()`, `insert(_:persist:)` (with the
    `needsSave` flag, always false without it, and the branches that tested
    it), `recall(_:scope:)` and `searchReadOnly(_:scope:)`;
    `EngineMemoryScope.includesProject` and
    `includesGlobal`; `EngineMemoryEntry.reinforce(sessionID:messageIndex:)`,
    `touch()` and `supersede(with:)`; `MemoryGraph.memoryCount`, `nodeCount`,
    `edgeCount`, `updateMemory(_:)`, `addTag(_:to:)`, `addCluster(_:)` and
    `markContradiction(_:_:)`; `MemoryCleanupPolicy.hasActiveRule`;
    `MemoryGraphStore.saveGraph()`, `backupURL`, `vectorsBackupURL`,
    `entries(includeArchived:limit:)` and
    `write(content:category:tags:generatedTimestamp:)`;
    `GraphEntry.presentationTitle`, `isArchived` and `normalizedContent(_:)`;
    `MemoryEntryMetadata.timestampDate`; the workspace-URL forms of
    `MemoryTurnCoordinator.memoryBlock(sessionID:workspaceRootURL:prompt:)` and
    `isRecallPaused(sessionID:workspaceRootURL:)`; and
    `Reinforcement.init(sessionID:messageIndex:timestamp:)`.
  - Remote providers and DS4:
    `AnthropicSubscriptionGenerationClient.compactedMessagesForContextLimitRetry(_:maxTokens:maxOutputTokens:overhead:)`,
    `ChatGPTSubscriptionAuthService.testDecodeDeviceCodeResponse(_:)` and
    `issuer`, `ChatGPTSubscriptionCallbackServer.submitAuthorizationInput(_:)`,
    `ChatGPTSubscriptionGenerationClient.sessionID(from:)` and
    `SessionIdentity.storageKey`,
    `ChatGPTSubscriptionWebSocketPool.clearHTTPFallback(scopeID:)`,
    `serverMaximumConnectionAge`, its `httpStreamDrainTask` and
    `httpStreamEpoch` state and the `acquire(sessionID:request:)` overload
    without a scope, `RemoteModelCatalogClient.modelsRequest(apiKey:)` and
    `contextLength(fromText:)`; `DS4EngineABI.ToolSyntax` (it duplicated
    `DS4ToolSyntax`), `DS4EngineRegistry.shutdown()` with its epoch,
    `DS4SessionPool.contains(_:)` and `settings(for:)`, the string API of
    `DS4ThinkSplitter`, `DS4ToolCallStreamParser.feed(_:)`, `currentToolName`
    and `currentParameterName`, `DS4GeneratedOutputParser.isInsideToolCall`,
    `DS4EngineError.isLibraryUnavailable` and `buildHint`,
    `DS4EngineLibraryLocator.expectedURL(manifest:supportDirectory:)`,
    `DS4PreparedRound.operations` and `DS4ToolCallReplay.init(_:)`.
  - Tools and sub-agents: `DirectMCPToolRuntime.discoverIfNeeded(…)` (its body
    was empty), `discoveryServerFamilies(allowedToolNames:)` and the `figma`
    server family, which nothing registered;
    `DirectSubAgentRuntime.adoptOverviewWave(_:for:)` and the
    `mutatingToolDescriptors` lists of the todo and sub-agent runtimes;
    `DirectToolExecutor.toolPayloadInputs(sessionID:allowedToolNames:)` with
    `DirectToolPayloadInput`; the `startedAt`, `finishedAt` and
    `workingDirectory` fields of an `exec` job;
    `SharedChatMentionCatalog.participantID(forHandle:)` and
    `handleToParticipantID`;
    `LocalExecPermissionAuthorizer.presentDialog(for:)`;
    `ToolExecutionLog.linuxTag`; and
    `SwiftBundledFeatureCatalog.retiredFeatureIDs`.
  - Telegram and voice:
    `TerminalTelegramControlService.sendMessageDraft(_:to:draftID:fence:)` and
    `waitForCommandMenuPublication()`,
    `TerminalTelegramEditableMessageLedger.currentMessageID()`,
    `TerminalTelegramInboundAttachmentStore.storedCount(chatID:)` and
    `discard(filename:chatID:)`,
    `TerminalTelegramPermissionMessageResult.isHandled`,
    `TerminalTelegramPermissionOutcome.isApproved`,
    `TerminalTelegramPollBackoff.redactToken(in:)`,
    `TerminalTelegramSharedChatRelay.waitUntilProducerIsBlocked()`,
    `TerminalTelegramTurnProgressReporter.shutdown()`,
    `TerminalTelegramUpdateOffsetStore.load(botID:from:fileManager:)` and
    `TerminalVoiceTranscriptionRegistry.cancelAll()`;
    `VoiceKeywordCollector.hasPendingText`, the `VoiceModeController.speak(_:)`
    extension, `VoiceAudioDevice.pendingPlaybackBuffers` and
    `SherpaOnnxAudioDecoder.available(for:searchDirectories:fileManager:)`.
  - Session factory: the internal
    `AgentCoreAppSessionFactory.resolvedAllowedToolNames(selectedToolKeys:explicitAllowedToolNames:selectedAgent:)`
    and
    `resolvedThinkingSelection(_:explicitModelID:agentModelID:agentThinkingSelection:manifest:)`,
    a forwarder to `AgentSettingsStore.thinkingSelection(…)`, and the private
    helpers `resolvedAgentConfiguration(for:)`,
    `intrinsicAllowedToolNames(for:)`, `scopedCacheKey(…)`,
    `cacheKeyBaseHash(from:)` and `stableHash(_:)` that served them.
  - Setup, configuration and support: `SetupSection.ds4`,
    `AgentBindingPresets.init(providers:)`,
    `AgentProfileBindingReconciler.reconcileStoredAgents(with:fileManager:)`,
    the `AgentConfiguration` conformance to
    `AgentRuntimeConfigurationProjecting`,
    `SupportDirectoryArchive.export(from:to:fileManager:)` (callers use
    `exportReplacingExisting(from:to:)`) with its `archiveExists` and
    `missingSourceDirectory` errors, `ZenLogOverride.disabled`,
    `ACPPermissionBroker.cachedDecisionCount(sessionID:)` and its other
    permission-cache forwarders, `ZenCODEACPBridge.arrayValue(from:keys:)` and
    `TaskStatus.normalized(_:)`. `DeterministicHashEmbeddingProvider`,
    `MemoryEngine.open(…)` and `remember(…)`,
    `AgentPermissionsManifestStore.save(_:to:)`,
    `ZenCODEACPBridge.installSession(configuration:selectedAgent:)` and the v3
    encoder of `EmbeddingWireCoding` live in the test targets now.
- Capabilities removed because production never used them; what the user sees
  does not change unless stated:
  - Telegram rich messages no longer have blocks for buttons, details and
    documents: `PresentationBlock.details`, `.buttons` and `.document`,
    `PresentationButton` (with its callback and URL actions and its styles),
    `PresentationDocumentReference`, the matching branches of
    `TerminalTelegramRichMessageRenderer` (with `renderButton(_:)` and
    `maximumCallbackBytes`), `TerminalTelegramRichMessageError` and the two
    plain-text fallbacks that handled it, `PresentationDocument.init(blocks:)`
    and `PresentationText.init(_:)`. The wire types behind those blocks are
    gone too: the `details`, `buttons` and `document` cases of
    `TerminalTelegramInputRichBlock` with their keys,
    `TerminalTelegramRichMessageButton`, `TerminalTelegramInputMediaDocument`
    and `TerminalTelegramRichBlockCaption`. Production only ever sent
    Markdown, so replies on Telegram look the same and what ZenCODE sends to
    Telegram does not change.
  - `TerminalTelegramRouteRuntimeState`, the per-route runtime state of the
    Telegram channel: nothing ever filled it, and its teardown did nothing. The
    lifecycle gate of `TerminalTelegramControlService`, which was only written
    and never read, is gone too.
  - The memory engine's recall pipeline one turn ahead:
    `MemoryEngine.submitContext(_:scope:)`, `takePending()`,
    `waitForBackgroundTasks()` and the pending store behind them. Production
    never used it: recall is retrieved per prompt, so a result is never handed
    to a session other than the one whose prompt asked for it, and recall is
    unchanged.
  - The memory engine no longer has an extraction layer or LLM-backed models:
    `learn(from:)` and `extract(from:)` (also on `MemoryGraphStore`),
    `MemoryExtractor`, `NoopMemoryExtractor`, `MemoryDraft`,
    `LLMMemoryExtractor`, `LLMMemoryQueryAnalyzer`, `LLMMemorySelector`,
    `MemoryLanguageModel`, `OpenAICompatibleChatModel`,
    `OpenAICompatibleChatError`, `MemoryIntelligenceError` and `MemoryJSON`. No
    setting, manifest or string selected them at runtime; the analyzer, selector
    and formatter layers stay, and memories are still written and recalled as
    before.
  - `AgentCoreSessionRunner.streamPrompt(…)`, the prompt entry point that
    returned an event stream, and the per-session cancellation of the prompts it
    started (`cancelActivePrompt()`,
    `AgentCoreSessionRunnerError.cannotCompactDuringActivePrompt`, the prompt
    registry). No production code called it, so prompts and their cancellation
    behave as before.
  - The ACP helpers `toolCallProgressUpdate(for:workingDirectory:)` and
    `toolCallProgressJSONUpdate(for:workingDirectory:)`: no client ever received
    what they built, so the wire format is unchanged.
  - Setup sections carry no aliases any more (`SetupSection.matches(_:)` and the
    `Descriptor.aliases` lists): no production path chose a section by alias.
  - `DirectSubAgentRuntime.messageAgents(arguments:parentAllowedToolNames:)`,
    the old implementation of the `agent.message` tool: the tool already goes
    through the shared chat, so it behaves as before.
  - `subscriptionUsage(fromHeaders:)` and `rateLimitsObject(fromHeaders:)`, the
    `x-codex-*` response-header readers of the ChatGPT subscription client:
    only tests used them, since production reads the usage from the inline
    `codex.rate_limits` event.
- macOS app: `public` helpers shared between its modules that nothing called are
  removed, such as the plain-text status wrappers of `ZenStatusFormatting`
  (`gitStatusText(_:)`, `throughputText(_:)`, `statusText(for:now:)` and others,
  with `ZenStatusFragment.text`),
  `View.zenGlassCard(tint:cornerRadius:padding:)`, `ZenPalette.menuBorder`,
  `ZenFileChangeFormatting.summaryHeaderText(_:)`,
  `ZenCommandSuggestions.completion(for:)`,
  `ZenMentionSuggestions.startsMention(_:)`,
  `ZenSharedChatReader.selectedMessage`, `ZenVoiceDictationDraft.isActive` and
  `ZenWindowTab.agentID`, together with two cache `removeAll()` methods. The app
  looks and behaves the same.
- Feature packages: apart from the symbols of the **Breaking** entry on
  `FeatureKit` and `FeatureMCPBridgeKit` above, no `public` symbol of
  `ToolCore`, `FeatureKit`, `FeatureMCPBridgeKit`, `LocalToolsSupport` or of a
  feature changes. Unused internal code is removed from BrowserTools,
  WebTools, MacOS, FeatureKit, FeatureMCPBridgeKit and LocalToolsSupport (for
  example the synchronous
  `BrowserNetworkRequestPolicy.validateRequestURL(_:)`,
  `WebHTMLNode.attribute(_:)` and `MCPClient.serverError(_:requestMethod:)`).
  Tool names, descriptors and `--list-tools` output are unchanged.
- Tests that only verified removed code are deleted (for example those of the
  memory extractor and LLM models, of `streamPrompt(…)`, of the synchronous
  memory API, of `FeatureManagedProcess`, of the `app-session-cache-v2` cache
  key and of the Telegram rich-message buttons and documents); the others now
  go through the production API instead of the removed forwarders and helpers.

### Fixed

- In ACP clients such as Xcode, a conversation reopened after `zen --acp`
  was restarted keeps its history. A client reopens a conversation with
  `session/load` (or `session/resume`) and only its `sessionId`, `cwd`, and
  `mcpServers`, as ACP specifies, so keeping the conversation is up to the
  agent; `zen` kept it only in memory, opened an empty session with the same
  id, and answered with success, so the next prompt reached the model without
  the earlier turns. The conversation of every ACP session is now saved at the
  end of each turn, including the turns the linked Telegram chat runs, as a
  saved session of its project, named after its first prompt (with ` (2)`,
  ` (3)`, … when another session already has that name) and marked as saved by
  ACP: `/sessions` lists it, loads it, and deletes it like any other saved
  session. `session/load` of a session the process no longer holds finds it
  by the session's id, replays it to the client, and restores it, with the
  session's model, agent, and thinking level while they are still available;
  `session/resume` restores it without replaying it. A `history` or a model,
  agent, or thinking level that the client sends still wins. A session
  without turns saves nothing, `session/close` deletes nothing, and a session
  id that has no saved session still opens an empty session.
- In ACP clients such as Xcode, a session whose agent has the Xcode tools
  enabled no longer asks for the Xcode MCP consent twice when its first prompt
  is sent. Xcode passes its own `xcode-tools` MCP server to every session, and
  `zen` connected to it in addition to the connection of the `xcode-tools`
  feature, so the model was also given the same tools twice (`xcode-tools.*`
  and `xcode.*`). An MCP server that the client provides is no longer started
  when it has the name of a feature enabled for the session's agent: the
  feature alone connects, and Xcode asks once. A session whose agent does not
  have that feature still uses the client's server.
- In ACP clients such as Xcode, the second prompt of a session no longer
  rebuilds the session's backend. After each turn the session took the model
  id its provider client reports, the bare id sent on the wire
  (`claude-fable-5-2`), in place of the id it was configured with
  (`claude:claude-fable-5-2`). The next prompt therefore built a new backend
  for the bare id, with two effects. The features of the session started
  again and asked again for their consent, the Xcode MCP consent for a
  session with the Xcode tools. And the bare id was resolved to the first
  configured model with that name: when two providers offer the same model,
  such as an Anthropic API provider and the Claude subscription, the prompt
  could be sent to the other provider and fail with "Remote provider failed:
  Not found". The session now keeps the model it was configured with.
- With a DS4 model, the prompt after a turn in which the model called several
  tools in one round no longer evaluates the whole session again. At the end
  of a turn the session is compared with a copy recorded from the turn's
  events, and rebuilt from that copy when it looks incomplete. The copy held
  one assistant message for each tool call of a round, while the session
  holds one for the round, so a complete session could look shorter than the
  copy and be rebuilt from it. The rebuilt session lost the exact text and
  tokens of the turns the model had generated, the next prompt rendered them
  again from their content, and the engine, which reuses its KV cache only
  when the new prompt starts with everything it holds, evaluated the prompt
  from the start. The copy now holds one assistant message for a round, like
  the session. The same applies to every provider: the session is no longer
  rebuilt after such a turn, so its history, also when it is saved, keeps the
  calls of a round in one assistant message.
- Loading a saved session no longer removes the working directory section,
  and the Git worktree section, from its system prompt. The section that
  describes the prompt skills was replaced up to the response language
  section, and the two sections in between were dropped: the model was no
  longer told its working directory, and the request no longer started with
  the system prompt the session was saved with. With a DS4 model the KV
  checkpoint of the saved session was therefore loaded and then discarded by
  the first prompt, which evaluated the whole session again.
- In voice mode, a yes or no said to a live-chat question is no longer sent to
  the model as a prompt when an answer has just replaced that question. An
  answer that completes while the question waits is read first; the yes or no
  said to the question could then arrive with no question left and run as a
  prompt, which the model could take for a consent. It is now dropped when it
  arrives while that answer is being read, in the terminal and in the app, and
  on macOS also when it had already been recognized, or was begun within 3
  seconds of the answer starting. A "Do you want me to read it?" question is
  asked again once the answer is over, as before.
- In voice mode, a dictation that the terminal or the app refuses is no longer
  lost. A voice send takes the whole draft, the typed text included, without
  adding it to the prompt history, and only then is the line admitted: when
  Telegram drove the session, or the prompt queue was full, the text was gone.
  The terminal now records the refused text in the prompt history, as it does
  a refused typed line, and says `Voice: the dictation was not sent. Press ↑ to
  recall it.`; the app puts it back in the draft as ordinary text, as the draft
  keeps a typed line that is refused. A live message by voice refused while
  Telegram drives the session is still not kept.
- Voice mode on macOS follows a change of the audio device, for example
  headphones connected or disconnected. The audio engine stops when the
  hardware changes, and voice mode stayed on without hearing or reading
  anything. It now stops the reading in progress, starts its audio again on the
  new device, and says `Voice: the audio device changed; listening again.`; if
  the audio cannot start again it turns off with a message. Nothing is played
  on a stopped audio engine any more.
- Voice mode on Linux no longer stays on without listening when the speech
  recognizer does not start: a recognizer that prints nothing within 60
  seconds turns voice mode off with `speech recognition could not start: no
  answer from the recognizer after 60 seconds`. `/voice off` and leaving `zen`
  now wait until the recognizer and the reading program have ended, so neither
  is left running with the microphone open. A `/voice off` or a `/voice pause`
  that arrives while voice mode starts no longer leaves a recognizer running,
  and a reading that could not start after another one no longer leaves voice
  mode deaf.
- When voice mode stops on its own, for example because the microphone
  permission is denied, a live-chat question that was pending and the
  announcements waiting are now dropped, as after `/voice off`.

## [6.0.1] - 2026-11-13

### Changed

- The instructions sent for the sub-agent tools (`agent.*` and `tasks.*`) are
  about 2 300 tokens shorter, measured on the first request of a session
  (Claude tokenizer, four delegatable profiles): from about 9 000 to 6 700
  tokens for the `sub-agents` tool group. The schemas of `tasks.create`,
  `tasks.list`, `tasks.get`, `tasks.update`, `tasks.retry`, `tasks.cancel`, and
  `agent.message` now show the model only their canonical fields, as
  `agent.create` and the file edit tools already did: no snake_case aliases,
  root-level single-task fields, legacy `items` array, or `target`, `prompt`,
  and `input` aliases. Those forms are still accepted when a model sends them.
  Rules that the task workflow policy, the delegation roster, the collaboration
  policy, and the tool descriptions each repeated are now stated once, in a
  place that is shown whenever the rule applies. The agent selection policy is
  no longer repeated in the `complexity` field of `tasks.create` and
  `tasks.update`. No rule was dropped, and the roster keeps its format.
- The instructions sent for the memory tools (`memory.*` and `todo.*`) are
  about 400 tokens shorter on the first request of a session (Claude
  tokenizer): from about 2 870 to 2 450 tokens for the `memory` tool group. The
  `Memory tools` prompt section no longer repeats what the tool descriptions
  already state (how `memory.update` keeps an entry's id and dates, what
  `memory.archive` and `memory.restore` do, how `memory.search` ranks, and how
  `memory.read` pages and filters), and states once the rule to verify entries
  against fresh evidence. The tool descriptions are unchanged; they are also
  the only memory guidance that delegated agents receive. The `todo.write`
  schema now shows only the canonical `todos` array; the root single-item form
  and the `items`, `title`, and `depends_on` aliases are still accepted.
- The prompts of earlier turns are now resent with the recalled
  `<project-memory>` block and the turn instruction they were first sent with,
  so the request prefix stays stable from one turn to the next for the
  provider's prompt cache. Before, both were merged only into the outgoing copy
  of the last user message, so the next turn resent the previous prompt without
  them and the prefix changed from that message on. The text now travels with
  the conversation history, in an optional `turnAddition` field of the history
  message that is separate from its content, so it also holds after a saved
  session is loaded and after any rebuild of the session from history (model or
  agent switch, dynamic-context change, snapshot restore, `/plan`). Saved
  sessions therefore contain the memory text recalled for every turn, each up
  to the per-turn recall budget (`ZENCODE_MEMORY_RECALL_MAX_CHARACTERS`,
  default 4 000 characters), and so do the archives that include them. The
  field is an optional addition: the saved-session version is unchanged,
  sessions without blocks produce the same files as before, and files saved
  earlier still load, without blocks. The displayed transcript and the session
  cache key do not change. One limit remains: restoring from a checkpoint-tree
  entry rebuilds the session from the transcript and resends earlier prompts
  without the text. The in-process DS4 path renders earlier prompts with their
  blocks even in a session loaded without a usable KV checkpoint, where the
  prompt is evaluated again in full. The blocks of earlier turns stay in the
  context until compaction removes their messages.
- With an embedding endpoint configured, a memory retrieval (the automatic
  recall before a turn and `memory.search`) sends the embedding request while
  it ranks the graph locally instead of after, so the turn no longer waits for
  the lexical ranking on top of the endpoint. Measured on a graph of 320
  entries, the wait beyond the endpoint's own latency drops from about 120 ms
  to about 25 ms. The recalled block is unchanged.
- The default semantic recall bound (`ZENCODE_MEMORY_RECALL_SEMANTIC_TIMEOUT_MS`)
  is 6000 ms again, as documented; releases since v2.3.6 used 8000 ms. An
  explicit value keeps overriding it.
- When the model asks for several tools in one response, consecutive calls to
  core tools that only read (the read-only Files tools, Search, Text, the
  read-only memory tools, `skills.list`, `skills.read`, `todo.read`,
  `tasks.list`, `tasks.get`) now run at the same time instead of one after the
  other. Every other tool still runs alone, in the order the model asked for
  it, and the calls are shown and recorded in that order. Measured in a debug
  build on three `search.grep` over the ZenCODE sources, the batch takes about
  65 ms instead of about 155 ms.

### Fixed

- On Linux, `zen` no longer leaves two file descriptors open for every process
  it runs to completion, such as a `local.exec` command or a feature tool call.
  They were closed only when the pipes of the process were released, which on
  Linux never happens for a process that is not waited for with
  `waitUntilExit()`. A long session could therefore reach the limit of open
  files ("Too many open files"). Above about 1350 open descriptors, starting
  one more process could also crash `zen`, because `Process.run()` in Swift
  6.4 reads past a buffer there (swift-corelibs-foundation#5472). The
  descriptors are now closed when the process ends. A background job of
  `local.exec` releases its two descriptors when it drops out of the 16
  finished jobs that `exec.job` keeps.

## [6.0.0] - 2026-11-11

> **Breaking release:** compared with v5.0.2, v6.0.0 identifies prompt skills
> by their name only. An `agents.json` that still saves the skills of a
> profile by `id` is invalid until `zen --setup` rewrites it, sessions saved
> earlier load without their selected skills, and `/skills` and `--skills` no
> longer accept a title or a hash prefix. For code that integrates
> `ZenCODECore` directly, the public Chat API renames
> `ChatSessionSelection.skillIDs`, `ChatSessionController.selectSkills(ids:)`,
> and `ChatSessionController.uninstallSkills(ids:)` to `skillNames`,
> `selectSkills(names:)`, and `uninstallSkills(names:)`. See the **Breaking**
> entry below.

### Added

- `ChatSessionController.startInitialSession()` creates a channel's first
  runtime session and loads its model through the same channel hooks as a
  later recreation, which receive the new
  `ChatSessionRecreationReason.sessionStarted`. The macOS app calls it at
  startup (see **Fixed**).

### Changed

- The default Developer profile asks only when a decision is really needed and
  cannot be inferred from the request, the code, or tool evidence, with one
  short question and one line per option; otherwise it proceeds with the most
  conservative option and says which one it chose. It no longer stops to ask
  whenever more than one approach is possible.
- **Breaking:** prompt skills are identified by their name everywhere, and the id is gone.
  The id was the hash of the `SKILL.md` content, so every edit of a skill
  broke the profiles and sessions that referred to it; the skill's name (the
  `name:` of its front matter) is now the only identifier. The skills of a
  profile in `agents.json` are matched by name, without regard to case:
  `"skills": [{"name": "swift-review"}]`. `title`, `summary`, and `symbolName`
  stay as optional metadata and no longer take part in the match. There is no
  migration: an `agents.json` that still saves skills by `id`, as
  `{"id": "<hash>"}`, is now invalid, and `zen --setup` offers to rewrite it
  (as it does for an unknown `role`); select the skills again there. The
  catalog deduplicates skills by name (the first search root wins) instead of by
  content hash, and a skill is selected by its name only, without regard to
  case: `/skills` and `--skills` no longer accept a title or a hash prefix.
  `skills.list` no longer returns an `id` (only `name` and `description`) and
  `skills.read` takes the skill name, exactly or without regard to case.
  Sessions saved before this change load without restoring the selected
  skills; select them again with `/skills`. For hosts embedding `ZenCODECore`:
  `PromptSkill` is no longer `Identifiable`; `AgentProfileSkill(name:)`
  replaces `id` and `canonicalName`; and `ChatSessionSelection.skillIDs`,
  `TerminalChat.selectedSkillIDs`, `selectSkills(ids:)`,
  `uninstallSkills(ids:)`, and `TerminalSavedSession.selectedSkillIDs` are now
  `skillNames`, `selectedSkillNames`, `selectSkills(names:)`,
  `uninstallSkills(names:)`, and `selectedSkillNames`.
- The system prompt now tells the agent to honor a tool's own precedence: when a
  tool's description asks to be preferred over the generic shell, file, search,
  text, or build tools within a scope, that tool takes precedence there. The
  Xcode tools already ask for this, so the agent now uses them by default for
  the workspace open in Xcode instead of the generic file, search, shell, and
  SwiftPM tools. The generic tools remain for paths outside that scope, for
  commands that the project instructions explicitly require, and as a fallback
  when the preferred tool fails. The rule names no specific tool and is part of
  the stable system prompt, so it applies on every platform and also when such
  tools connect to a session that is already open.

### Fixed

- The first window of the macOS app now creates its runtime session and
  preloads its model at startup, as the terminal does. Its initial tool
  discovery therefore uses the live backend, so runtime-discovered tools such
  as Xcode are available immediately and can request authorization without a
  preliminary `/sessions new` or prompt.
- Anthropic API: the provider setup now reads each model's thinking
  `capabilities` from `/v1/models` and saves the right thinking mode and
  levels, as the Anthropic Subscription setup already does. Models with
  adaptive thinking only (Claude 5.x) no longer fail with HTTP 400
  (`thinking.type.enabled` is not supported for this model): the request now
  sends `thinking.type: adaptive` with `output_config.effort`. "Off" is
  offered only when the catalog says the model accepts disabled thinking, and
  OpenRouter metadata no longer replaces this native thinking support. Models
  already configured keep their old thinking metadata: remove them and add
  them again from the catalog in setup.
- The composer of the macOS app no longer crashes when the app replaces the
  draft with a shorter one containing non-ASCII characters (accented letters,
  emoji), for example while voice dictation revises its preview, and the
  field still holds the cursor of the previous draft: a cursor outside the
  new draft now counts as the end of the draft.
- A failed discovery of the tools of an optional feature is no longer
  remembered for the rest of the session: it is retried on the next request
  until it succeeds, and only a successful discovery stays cached. The Xcode
  tools, for example, stayed off until `zen` or the app was restarted when, at
  the first attempt, Xcode was closed, had no project open, or the connection
  was refused. While the discovery keeps failing, Xcode may ask for
  authorization again at each attempt. The feature does not need to be
  reinstalled: the fix is in the `zen` runtime.

## [5.0.2] - 2026-11-11

### Added

- `generic` agent role: a neutral role with no runtime effect, for custom
  agents that fit none of the other roles (a documentation writer, a
  translator, a researcher). It is a valid `role` in `agents.json` and a valid
  `agent.create` `profileRole`, and it has no recommended profile.

### Changed

- The `👥 Sub-Agents` overview always keeps a blank row between the agents
  shown on more than one row. With many agents the presentation with two rows
  per agent (status and the current activity) now has the blank row too; the
  compact presentation without its blank rows, added in 5.0.0, is removed, so
  from the compact presentation the overview steps straight to two rows per
  agent. Only the one-row-per-agent presentation stays without blank rows.
- The sub-agent tabs of the macOS app keep a 24 pt margin below their last
  row instead of 16 pt, so it sits further from the window's edge.
- In the conversation of the macOS app, the prompts and the echoed slash
  commands no longer start with the `❯` marker: only the rows that expand
  (tool calls, thoughts, file changes) show their disclosure chevron.
- The stop button of the macOS app's composer is orange, the color of the
  work in progress, instead of red.

### Removed

- The `promoter` agent role and the recommended `Promoter` profile are
  removed, together with the `promoter` blocks of `binding-presets.json`.
  `promoter` is no longer a valid `role` value or `agent.create`
  `profileRole`: an `agents.json` that still has a profile with
  `"role": "promoter"` is invalid, so setup is required and `zen --setup`
  offers to rewrite the file. There is no automatic migration.
- The `minimal` agent role and the recommended `Minimal` profile are removed;
  `generic` replaces the role. `minimal` is no longer a valid `role` value or
  `agent.create` `profileRole`: an `agents.json` that still has a profile with
  `"role": "minimal"` is invalid, so setup is required and `zen --setup`
  offers to rewrite the file. There is no automatic migration. To keep an
  existing `Minimal` profile, change its `"role"` to `"generic"` by hand: it
  then counts as a custom profile (its ID no longer equals its role), so it
  stays selectable as the active agent, but a project without a saved agent
  selection no longer delegates to it until it is ticked with `/agents`.

### Fixed

- Jira: the browser setup page accepts its own form again. The page was served
  with `Referrer-Policy: no-referrer`, which makes browsers send `Origin: null`
  on the form submission; the setup server rejected that origin, so every
  attempt to connect ended with "The submission did not come from this Jira
  setup page". The page is now served with `Referrer-Policy: same-origin`: the
  submission carries its loopback origin, and the Atlassian help link still
  receives no `Referer`.
- In the macOS app, `/tasks` typed while a turn generates no longer shows the
  task card twice. The session state's `ChatSessionSnapshot.taskGraph`
  followed the explicit overview of `/tasks` as well, so the window added the
  card of the turn right after the card of the command. `taskGraph` now follows
  only the automatic overviews of the task-graph observer; the explicit one
  reaches the presenter of the channel where the command runs and nothing else.

## [5.0.1] - 2026-11-10

### Fixed

- `local.exec` authorization no longer mistakes long shell options that
  contain a `c` (such as `--norc`, `--rcfile`, or `--restricted`) for `-c`:
  `bash --norc -c 'rm -rf x'` now asks to authorize `rm`, instead of taking
  `-c` as the command to authorize. Only short option groups such as `-c`,
  `-lc`, or `-ec` start a `-c` payload; when a long option takes an argument
  (`--rcfile FILE`), the command conservatively asks to authorize the shell.
- Tool-name alias resolution no longer depends on the process locale: ASCII
  names are matched without regular expressions or Unicode folding, and other
  names use locale-independent folding, so an upper-case alias such as
  `TASKS.LIST` resolves under every locale (it did not under a Turkish one).
- `feature.promote` no longer duplicates the rest of
  `SwiftBundledFeatureCatalog.swift` after the inserted entry: the new
  definition is inserted in front of the insertion marker instead of
  replacing the marker with the entry followed by the whole tail of the file,
  which produced a runtime catalog that did not compile.
- A delegated sub-agent closed while its turn was starting no longer comes
  back as an idle agent, with its backend already shut down, when the task
  graph rejects the start of its attempt. More generally, when the task graph
  rejects the start, failure, cancellation, close, or interruption of an
  attempt, the error is added to the agent's current record instead of
  rewriting a copy taken before the update, which could undo a close or bring
  back a record already removed.
- In ACP, a `session/close` or a shutdown that lands while `session/new` is
  still creating the session no longer leaves that session in the runner: it
  is closed there too, as `session/load` and `session/resume` already did.
- Narrowing the terminal window no longer leaves background-only rows below
  code blocks and below the diffs of changed files in the transcript: the
  background is now extended to the right edge by the terminal (`ESC[K`)
  instead of being written as padding spaces, which the terminal wrapped into
  extra rows when the window shrank. Rows longer than the new width still wrap,
  like any other text already printed.
- A thinking marker followed by a multi-byte character (a CRLF, an accented
  letter, an emoji) no longer crashes the stream or drops characters: the
  opening marker of a thinking block was normalized with a string index kept
  across a mutation, so `<think>` followed by `\r\n abc` lost the `a`, and
  other inputs stopped the process with an out-of-bounds index. A space
  carrying a combining mark after the marker now loses only the space.
- In the macOS app, a `$` inside an HTML or XML tag (`<a $x>`) in a code block
  no longer hangs the window: the highlighter did not advance past it.
- On Linux, a memory entry whose `Timestamp:` names a time zone that the
  system has no data file for (legacy names such as `Asia/Calcutta` without
  `tzdata-legacy`), or a current time zone with such a name, no longer crashes
  `zen`: these timestamps are now rendered and parsed without `DateFormatter`,
  with the same result as on macOS.

### Changed

- Anthropic Messages (API key) streaming appends text, thinking, and
  signature deltas to per-block buffers instead of rebuilding the accumulated
  string on every delta, which copied the whole response so far each time.
- The core local Files, Search, and Text tools and their descriptors are built
  once per process instead of on every tool call, and each distinct tool input
  schema is decoded once (bounded cache) instead of on every request payload.
- Sub-agent registry updates write in place and publish one snapshot update
  per change; superseding a standby resident and pruning terminal records each
  publish a single update.
- Memory retrieval tokenizes the journal once per recall and ranks all the
  queries of that recall over the same corpus (`MemoryIndex` gains a batch
  `search(queries:…)` requirement with a default implementation that searches
  query by query; scores and order are unchanged), and the learning privacy
  filter and the voice send grammars compile their patterns once.
- `AgentSettingsStore` reads the settings manifest once per model selection
  instead of re-reading it to resolve the provider API key.
- Turn file-change summaries run a single `git diff --no-index --numstat
  --binary` per changed file instead of two, writing the temporary inputs once.
- `SwiftFeatureRegistry.featureRecord(id:)` reads the canonical
  `<root>/<id>/feature.json` directly and falls back to the full scan; when
  several packages declare the same id, the canonical one now wins instead of
  the first the filesystem enumerated. Optional-feature update detection
  compares relative paths, then sizes, then contents with early exit instead
  of loading both package trees into memory, and the bundled feature catalog
  definitions are built once.
- The terminal render coordinator no longer allocates a scalar array on every
  write to check for visible content and skips the check for standard error;
  the interactive line reader computes the prompt layout once per keystroke
  instead of twice; `PresentationSanitizer` builds its forbidden-scalar set
  once.
- Jira: the issue parser compiles its regular expressions once instead of for
  every line, URL scan, and issue key lookup. Web: `web.search` compiles the
  DuckDuckGo result and pagination-form patterns once per endpoint, and
  `web.fetch` compiles the charset-sniffing pattern once. The output is
  unchanged.
- Code lines that wrap no longer start with the `↳` marker: the text
  restarts at the code column (file diffs keep the line-number gutter).
- `search.glob` does not list the contents of `.git`, `.build`, `.swiftpm`,
  `node_modules`, and `DerivedData` unless the requested path is inside one of
  them or the pattern names one of them (`.build/checkouts/**/Package.swift`);
  the directory itself is still listed. `search.grep` and `search.locate` stop
  grep once `maxResults` is reached, so errors in files not yet searched are
  not reported.
- `agent.wait` and `agent.message` with `awaitReply` return as soon as the
  state of a sub-agent changes or a message arrives, instead of at the next
  poll; polling remains as a fallback.
- Live file artifacts no longer take the git checkpoint after a core read-only
  tool (file reads and listings, `search.*`, `text.*`, memory reads, skills,
  `todo.read`, `tasks.list`, `tasks.get`) completes without file changes; every
  other tool still takes it, and the final turn summary is unchanged.
- `browser.open` with a URL, `browser.goto`, and ephemeral tabs no longer wait
  for the page they are about to leave to settle before navigating.
- Less repeated work, with no change of output: the remote transport reuses
  its TLS context for up to 10 minutes instead of building one per
  connection; listing saved sessions decodes each session file once instead
  of twice; the terminal lays out a streamed paragraph incrementally; the
  latest thought paragraph of a sub-agent is tracked incrementally instead of
  rescanning the whole thought on every delta; the page
  extractor of `browser.read` and `browser.visit_page` no longer rejoins the
  collected text for every block.

### Removed

- **ZenCODECore API:** unused `public` symbols without callers in ZenCODE, its
  macOS app, or its feature packages are removed:
  - `TerminalChat` forwarders and command adapters that `ChatSessionController`
    superseded: tool and skill selection (`applyToolSelection(_: String)`,
    `shouldDiscoverExternalTools`, `parseToolSelection`, `toolSelectionItems`,
    `intrinsicAllowedToolNamesForSelectedAgent`, `toolSelectionKeys`,
    `handleSkillsCommand`, `installSkill(fromGitHubURL:)`,
    `installSkill(fromLocalURL:)`, `applySkillSelection`,
    `printSkillSelectionStatus`, `skillCheckboxItems`, `availableSkills`,
    `selectedPromptSkills`, `githubSkillInstallURL`, `localSkillInstallURL`,
    `isSkillInstallRequest`, `isSkillUninstallRequest`, `skillInstallValue`,
    `parseSkillSelection`, `skill(matching:in:)`, `selectionKey`), command
    handlers (`handleOpenCommand`, `handleAttachCommand`,
    `deletePendingAttachments`, `writePendingAttachments`,
    `handleChangesCommand`, `handleArtifactsCommand`,
    `handleUndoFileChangesCommand`; slash commands are routed through
    `ChatSessionController.handleCommandLine`), and rendering helpers
    (`renderSelectedSkills`, `renderToolSelectionUsage`,
    `renderSkillSelectionUsage`, `renderAttachmentUsage`,
    `renderAttachmentDeleteUsage`, `renderAttachmentLine`,
    `renderFileChangeEntry`, `fitInline`, `padded`, `inlineText`,
    `memoryToolEnabled`, `terminalBoxHorizontalInset`,
    `subAgentModelNameStrippingRemoteAPIPrefix`,
    `strippedModelNameForBinding`).
  - `ProjectContextFileService`, `ProjectContextFileKind`,
    `ProjectContextDocument`, `AgentsContextService.fingerprint(workspaceRootURL:)`
    and `AgentsContextDocument.digest`; `AgentJSONSupport.object(from:)` and
    `jsonCompatible`; `AgentSettingsStore.generationParameterOverrides(forModelID:)`,
    `apiKey(providerID:)` and `modelSelection(forLLMID:)`;
    `AgentCoreBackend.makeRemoteBackend` (use
    `AgentRemoteBackendFactory.makeRemoteBackend`);
    `ToolExecutionError.noToolExecutorAvailable` and
    `.executionContextUnavailable`; `ModelThinkingSupport.fromMetadataFiles(in:)`
    and `fromSparseRemoteModelIdentifier`; `ThinkingSelection.openRouterReasoningJSON`,
    `openRouterReasoningPayload` and `openRouterReasoningSelection(from:)`
    (`AgentThinkingSelection.openRouterReasoningPayload` is the supported entry
    point); `SessionCheckpointTree.children(of:)`, `hasChildren`, `rootEntry`,
    `branch(from:kind:)`, `attachBranchSummary` and
    `SessionCheckpointEntry.participatesInContext` (the persisted
    `branchSummary` and `modelChange` entry kinds are unchanged);
    `AgentThinkingPayloadStyle.thinkingObject`.
  - `DirectToolExecutor.executeThrowing` (it duplicated `execute`),
    `DirectToolCatalog.localSearchDescriptors` and `filesystemDescriptors`,
    `LocalExecPermissionAuthorizer.isAlreadyAuthorized` and the other unused
    local-exec authorization helpers (a single
    `persistedCommandPermissionIdentities` remains; the persisted format is
    unchanged); `ZenCODEACPBridge.memoryToolEnabled(_:)` and
    `resolvedSystemPrompt(...)` (use `AgentSessionComposition`);
    `TerminalTelegramPairingService.consumePairingGrant(payload:)` (use
    `consumePairingGrant(payload:chatType:)`) and
    `TerminalTelegramPairingGrantStore.liveGrantCount`; the deprecated
    `ZenCODEAgentProfileSetupRunner.configureAgentModels()` and its
    `configureAgentModels(currentManifest:)` overload; the single-argument
    `PromptSkillToolProvider.renderedGuidance(for:)`,
    `PromptSkillSessionProvider.currentSkills()`,
    `SystemPromptBuilder.selectedSkillSection(skills:)`;
    `SwiftFeatureRegistry.discoverFeatureBundles` (use `discoverFeatureRecords`
    and filter by `enabled`).
- **ToolCore API:** `ToolSecretRedactor` (no callers), `assignJSON`, and
  `ToolDescriptor.promptDescription()`, `compactPromptDescription()`,
  `toolCallDescription()`, `requiredInputArgumentNames()`.
- Internal code that nothing reached any more: the Telegram channel flag
  `refusesMessagesWhilePrimaryTurnEndingPresents` (never assigned, so messages
  arriving while the primary channel presents a turn ending always queue),
  the never-thrown `ChatGPTSubscriptionGenerationError.cancelled`, the unused
  `onEvent` parameter of `remoteToolCatalog`, the test-only
  `compactedMessagesForEstimatedContextIfNeeded` and
  `compactionPolicyMaxTokens` compaction helpers, and the dead
  `MemorySearch.lexicalBM25(graph:…)` and
  `reciprocalRankFusion(semantic:lexical:)` overloads.
- Unreachable code of the macOS app: the transcript artifact views
  (`ZenFileArtifactsView`, `ZenFileArtifactRow`, `ZenFileArtifactsHistoryView`)
  that the artifacts sidebar replaced, the `ZenAppTranscriptModule` namespace
  marker, and `ZenWindowSession.promptHistory`, which only tests read. The
  artifact-history notice is now drawn as plain text, like any other notice.
- Xcode: the `xcode-tools` package no longer exposes its integration helpers as
  `public`, and the unused ones are removed (MCP server candidate detection,
  workspace-root matching, allowed-tool-name canonicalization, and the
  duplicated tool alias list). Tool names and `--list-tools` are unchanged.
  Web: `web.fetch` no longer resolves the page's `<link rel=canonical>`, which
  it never put in its output.

## [5.0.0] - 2026-11-09

> **Breaking release:** compared with v4.1.0, v5.0.0 makes `zen --setup` the
> only way to configure ZenCODE: the TUI command `/setup` is removed, a start
> without a valid configuration exits with status 1 instead of opening the
> setup (ACP still answers `initialize`), and the ACP `zencode-setup`
> authentication method runs `zen --setup`. The `ZENCODE_AGENT_MODE`
> environment variable is no longer read, so an ACP client configured with it
> alone must pass `--acp`. For code that integrates the libraries directly, it
> removes the setup handler and the in-process restart state of `ZenCODECore`,
> the `keepingExternalTools:` parameter of `ChatSessionHost.shutdown`,
> `AgentRunMode.automatic`,
> `DirectSubAgentRuntime.AgentSnapshot.accumulatedOutput`, the
> `TerminalChatActor` alias deprecated since v4.0.0, and public symbols with
> no callers in `ToolCore`, `FeatureMCPBridgeKit`, and `ZenCODEACPBridge`;
> some entries under **Changed** also change public signatures. See the
> **Breaking** entries below.

### Added

- `ToolCallPresentation.elapsedTimeText(_:)` formats the elapsed time of a
  tool call (`1.25s`, `420ms`) for every client: the terminal, Telegram, ACP,
  and the macOS app now share this one formatter instead of a terminal helper
  and a copy of it in the app.
- `DirectSubAgentRuntime.AgentSnapshot.currentToolIsRunning` tells whether the
  call `currentToolName` names is still running: it is `true` from the start of
  the call to its completion, while the name and the target stay until the
  next model state, so a live presentation can tell a running call from the
  one that just completed.
- `DirectSubAgentRuntime.AgentSnapshot.currentThought` holds the reasoning of
  the thinking phase in progress, every paragraph included, while
  `currentActivity` keeps only the paragraph in progress for the overview. It
  stays while the agent writes the message that follows its reasoning and is
  cleared when a tool call starts or the turn changes; it is kept in memory
  only.
- `AgentRuntimeBackend.knownToolDescriptors(sessionID:)` (with a default
  implementation that returns `activeToolDescriptors(sessionID:)`),
  `SwiftFeatureRuntime.knownDescriptors(allowedToolNames:excludingFeatureIDs:)`
  and the `discoversFeatureTools:` parameter of
  `DirectToolExecutor.descriptors(...)` read the tool descriptors already
  known without starting a feature's tool discovery.
- `DirectAgentToolResult.replacing(modelOutput:fileChanges:)` derives a result
  from another; `withElapsed(_:)` and it share the one field-by-field copy.
- `TerminalSubAgentDetailAction.closeList` is the `q` of the sub-agent list, an
  action distinct from `Esc` so a `q` typed right after `Enter` (type-ahead)
  cannot close the detail it just opened.
- `zen --setup` opens the interactive setup and exits. It is now the only way
  to start the setup, for the first configuration and for every later change:
  it always opens the setup menu, also when ZenCODE is already configured,
  never enters a chat, and ends with exit status 0 when a valid configuration
  exists at the end and 1 when it does not (for example Esc on the first menu
  during a first setup) or on error. A reset of the configuration or the import
  of a backup reopens the setup in the same run. It requires an interactive
  terminal and cannot be combined with other options (`Options --setup and
  <option> cannot be combined.`, exit status 1); `--help`, `--version`,
  `--doctor`, and `--install-features` keep precedence over it. `zen --help`
  lists it. See [Docs/zen.md](Docs/zen.md#first-setup).
- `zen --worktree NAME` works in the Git worktree `NAME` of the repository that
  contains the launch directory, in the terminal chat and with `zen --ui`; it
  is refused with `--acp`, `--telegram`, `-p`/`--prompt`, `-f`, and `--jsonl`.
  The worktree lives in
  `<support>/worktrees/<project key>/<NAME>/<repository folder name>` on the
  branch `NAME` (checked out if it exists, otherwise created from `HEAD`), and
  keeps the repository's project key, so the project memory, saved sessions,
  task graphs, and project agents are shared with the main checkout. The
  terminal startup summary shows it (`Worktree: <name> (branch <name>)`) and
  the system prompt of the sessions working in it gets a `Git worktree:`
  section. When the terminal chat ends, a menu offers to merge the branch into
  the main branch and remove the worktree, to keep it (the default), or to
  remove it without merging; the app asks the same in a `Worktree` window when
  its last window closes or on a quit. The new public API is `AgentWorktree`,
  `AgentWorktreeManager`, `AgentWorktreeError`, `AgentConfiguration.worktree`,
  `ChatSessionEnvironment.worktree`,
  `SystemPromptBuilder.worktreeSection(name:path:)` (with the
  `worktreeSection:` parameter of the prompt-section builders), and
  `ZenWorktreeClosure` with `ZenAppRuntime.worktreeClosure` in the app package.
  See [Docs/zen.md](Docs/zen.md#git-worktrees).
- `AgentCoreSessionConfiguration.responseLanguageSection` (with the
  `responseLanguageSection:` parameter of its initializers, of
  `AgentCoreSessionConfigurationBuilder`, and of
  `AgentCoreBackend.createSession`/`updateSessionOptions`) carries the
  channel's locked response-language section; it is outside the session
  identity, so it never recreates the backend or the session.
  `AgentRuntimeBackend.updateSubAgentResponseLanguageSectionProvider(_:)` (with
  a default implementation that ignores it), the
  `DirectSubAgentResponseLanguageSectionProvider` type,
  `DirectToolExecutor.updateSubAgentResponseLanguageSectionProvider(_:)`,
  `DirectSubAgentRuntime.updateResponseLanguageSectionProvider(_:)`, and the
  `responseLanguageSection:` parameter of `DirectSubAgentRuntime.systemPrompt`
  give delegated agents that section.
- `FeatureKit` offers shared network primitives for features
  (`Sources/FeatureKit/Network`): `FeatureIPAddress` (parsing and
  classification of numeric IP addresses, with no policy of its own),
  `FeatureSystemHostResolver`, `FeatureSingleResumeBox`, and
  `FeatureBlockingOperation`. Web Tools and Browser use them instead of their
  own copies, while the access policies stay in the features.
- `ChatConsentCommandLine` gives the command of a tool-consent request on one
  line, sanitized as on the terminal card, split into runs that mark every
  occurrence of every executable the consent covers: for `local.exec` the
  identities of the authorization (not built-ins such as `cd`, decorative
  `echo`/`printf`, wrappers, assignments, arguments, or heredoc bodies; for
  `bash -c '…'` the commands of the payload), for another tool its first word.
  It is presentation only. See
  [Docs/embedding.md](Docs/embedding.md#host).

### Changed

- The `👥 Sub-Agents` overview has a presentation between the compact one and
  the dense one: the compact presentation without its blank separator rows.
  With many agents it keeps each agent, its model, its metrics, and the row of
  the tool it runs, instead of dropping straight to two rows per agent.
- The response-language rule of the system prompt, locked or generic, also
  asks to write in the session language the text the model writes for other
  agents: the `agent.create` prompts, the task descriptions and acceptance
  criteria, and the `agent.message` messages. The system prompt prefix
  changes once, so the first turn after the update does not reuse the
  provider's prompt cache; a saved session keeps the prompt it was saved with.
- `agent.create` no longer caps a single request at 8 sub-agents: the
  `maxItems: 8` of its schema, the "1–8" of its description, the
  `DirectSubAgentRuntime.maximumAgentsPerCreate` constant and the
  `DirectSubAgentRuntimeError.agentLimitExceeded` case are removed. The bound
  that remains is the 64 participants of a session's shared-chat room, the
  coordinator included: a batch that would exceed it is rejected whole.
- `ChatSessionController.presentSubAgentToolEvent(_:sessionID:history:)` is
  now `presentSubAgentToolEvent(_:)`: routing the event to the controller of
  the agent's root session is the host's job, and the controller no longer
  re-checks a session and a history its only caller always passed as its own.
  The sub-agent overview it publishes goes on the same presenter as the event.
- The sub-agent tabs of the macOS app keep a 16 pt margin below their last
  row, as above their first one, so it no longer scrolls up to the window's
  edge.
- The status bar truncates the agent name to 24 columns, so on a narrow
  terminal the model, the context, and the token counters keep their room.
- `TerminalInteractiveLineReader.setPanelModeOverride(_:)` is removed and
  `setPanelOverlay(_:isProcessing:)` is no longer public: the panel mode and
  the routing of the panel keys are set together by
  `setSubAgentDetailMode(_:panelModeOverride:)`.
- `AgentCoreSessionRunner.updateSubAgentToolEventHandler(_:)` documents that
  the handler belongs to the `ChatSessionHost`, which routes the events of the
  delegated sub-agents to every channel; an embedder must not replace it
  (`Docs/embedding.md`).
- Production code no longer carries test hooks: the 33 internal `…ForTesting`
  members (and `TelegramWorkEffectForTesting`) of `ZenCODECore`, `FeatureKit`
  and `FeatureMCPBridgeKit` are removed, with the tests that needed them, and
  the root test suite is roughly halved (about 6,000 to 3,000 tests) by
  dropping duplicate, wording-only and trivial tests.
- Starting ZenCODE without a valid configuration (`settings.json` or
  `agents.json` missing or invalid, or no model configured) no longer opens
  the setup automatically. `zen` (the TUI), `zen --ui`, the headless modes
  (`-p` and `-f`), `--jsonl`, and `--telegram` do not start: they print
  ``ZenCODE is not configured. Run `zen --setup` to configure it, then start
  zen again.`` on standard error (with `--jsonl`, as the framed `error` record
  of category `configuration` on standard output) and exit with status 1. Run
  `zen --setup` first. ACP is the only exception: it still answers
  `initialize` when it is the effective mode (`--acp`). `--telegram`
  requires Telegram set up and paired with `zen --setup`. The hints of
  `zen --doctor`, of the macOS app, and of the Telegram, voice, ZenCRON, and
  provider-key messages that sent you to `/setup` or to run `zen` now name
  `zen --setup`. See [Docs/zen.md](Docs/zen.md#startup-without-a-valid-configuration).
- The ACP terminal authentication method `zencode-setup` (name **Set up
  ZenCODE**, `type: terminal`) now has `args: ["--setup"]` instead of `[]`: the
  client runs `zen --setup` in a terminal, the setup opens (also when ZenCODE is
  already configured), and the process exits when it ends, with no chat and no
  `/exit`; the client then reconnects and initializes the agent again. The
  `auth_required` (-32000) message is now `Authentication required: ZenCODE is
  not configured. Use the "Set up ZenCODE" terminal authentication method, or
  run `zen --setup` in a terminal.` See [Docs/zen.md](Docs/zen.md#acp-mode).
- `TerminalChat.run()` and `AgentRuntimeLauncher.runTerminalChat(...)` now
  return `Void` instead of `TerminalChatRunOutcome` (removed below): a chat
  ends only when the operator leaves it, since it can no longer ask for a
  setup. A caller that matched the outcome no longer compiles; it can drop the
  `switch`.
- In ACP mode a turn no longer ends with the `🪬 Summary: N files +A -D` text
  block listing the changed files: file edits stay visible as the `diff`
  content of their tool calls. The terminal and Telegram still show the
  summary.
- The terminal consent card and the consent sheet of the macOS app emphasize
  every executable the consent covers, each occurrence, instead of only the
  first word of the command: in `cd /x && grep a f | head; grep b f` the two
  `grep` and the `head` are bold, `cd` is not. Other tools keep their first
  word emphasized; the text of the command does not change.

### Removed

- **Breaking:** the TUI command `/setup` is removed and answers as an unknown
  command, and with it the reconfiguration in place that saved the session,
  rebuilt the runtime, and restored the conversation. To reconfigure ZenCODE,
  leave the chat and run `zen --setup`, then start `zen` again. References to
  `/setup` in earlier entries of this file now mean `zen --setup`.
- **Breaking (ZenCODECore API):** the API that carried a setup request or the
  state of the in-process restart is removed with it:
  `ZenCODEInteractiveSetupHandler`; the `setupHandler:` parameter of both
  `ZenCODECommandLineRunner.main` overloads (`main(arguments:backendFactory:)`
  and `main(backendFactory:)` remain); `TerminalChatResumeSnapshot` and
  `TerminalChatRunOutcome`; the `runtimeSetupResumeSnapshot:` parameter of the
  two public `TerminalChat` initializers and of
  `AgentRuntimeLauncher.runTerminalChat(...)`; and
  `ChatToolConsentAuthorizer.reloadPersistedPermissions()`, which only called
  `removeAllCachedDecisions()` (it stays) to reconcile the consent cache after
  a setup run. The internal
  `LocalExecPermissionAuthorizer.reloadPersistedPermissions()` and
  `AgentCoreSessionRunner.resetLocalExecAccessMode()` went with them, since
  no setup runs inside a process that serves a chat any longer.
- **Breaking (ZenCODECore API):** the `keepingExternalTools:` parameter of the
  public `ChatSessionHost.shutdown(keepingExternalTools:)` is removed:
  `shutdown()` now always shuts the whole runner down, including the connected
  external MCP servers. An embedder that needs to keep them can call
  `AgentCoreSessionRunner.shutdownBackendKeepingExternalTools()` on its runner.
- **Breaking:** the `ZENCODE_AGENT_MODE` environment variable is removed. It is
  no longer read, and a leftover value is ignored, without a warning or an
  error (the `Invalid value for --mode` error goes with it): it no longer
  selects a mode, not even ACP. The mode is chosen only with the command-line
  options `--tui` (the default), `--telegram`, `--acp`, `-p`/`--prompt`, `-f`,
  or `--jsonl`, so an ACP client configured with the variable alone must now
  pass `--acp`. The other `ZENCODE_AGENT_*` variables are unchanged.
- **Breaking (ZenCODECore API):** `AgentRunMode.automatic` is removed, with the
  environment variable that could select it. Without a mode option,
  `AgentConfiguration.runMode` is now `.tui`, or `.acp` when the configuration
  is built with `appModeOverride: true`, so `resolvedRunMode(stdinIsTerminal:)`
  resolves as before. A `switch` over `AgentRunMode` that has a case for
  `.automatic` no longer compiles: drop it.
- **Breaking:** `DirectSubAgentRuntime.AgentSnapshot.accumulatedOutput` and
  the `accumulatedOutput:` parameter of its initializer are removed. Nothing
  read it: the runtime joined the output of every turn of an agent into it
  and copied it into every snapshot. `latestOutput` keeps the output of the
  latest turn.
- **Breaking (ToolCore API):** public symbols with no callers are removed:
  `JSONValue.encodedData()` (use `try JSONEncoder().encode(value)`);
  `JSONValue.encoded()`, which returned empty `Data` on failure (the same,
  with `try?` where that fallback is wanted); `ToolDescriptor.fromJSON(_:)`
  (use `JSONDecoder().decode(ToolDescriptor.self, from:)`, but note that the
  decoder is strict: it requires `name`, `description` and `inputSchema` and
  accepts only camelCase keys, while `fromJSON` fell back to the whole string
  as the name and also accepted `input_schema` and `output_schema`); the free
  functions `rebasedWorkspaceRelativePaths(in:workspaceRootPath:)` and
  `rebasedSkillRelativePaths(in:workspaceRootPath:skillRootPaths:)`, and
  `shouldDropLeadingMissingWorkspaceContainer(_:workspaceRootURL:)`, with no
  replacement; and the factory
  `ToolPresentationValueDefinition.toolName(format:)` (use
  `ToolPresentationValueDefinition(source: .toolName, format:)`).
- **Breaking (FeatureMCPBridgeKit API):** public symbols with no callers are
  removed: `RemoteMCPFeatureRunner.emitJSON(_:)` (use
  `FeatureProcessProtocol.emitJSON(_:)`); `ListToolsResponse` (use
  `FeatureListToolsResponse` from FeatureKit, which also carries
  `schemaVersion`); `ParsedFeatureCommand` (use
  `FeatureProcessProtocol.parse(arguments:)`, whose `.invoke` case also
  carries the working directory); `MCPTransportCodec.nextMessageBody(from:)`
  (use `nextMessage(from:)`, which tells incomplete data from malformed
  framing); and the cases `MCPClientError.missingContentLength` and
  `.invalidContentLength`, which were never thrown: framing errors arrive as
  `.malformedTransport`. A client with an exhaustive `switch` over
  `MCPClientError` must drop the two cases.
- **Breaking (ZenCODECore API):**
  `ZenCODEACPBridge.subscriptionUsageData(for:)` is removed (use
  `subscriptionUsageJSONData(for:)`), and so is
  `ZenCODEACPBridge.objectParams(from:)`, with no replacement. These three
  entries change source compatibility only: the output of `zen`, the ACP
  wire, the `--list-tools` and `--invoke` JSON, and the persisted formats are
  unchanged.
- **Breaking (ZenCODECore API):** `TerminalChatActor`, the alias of
  `ChatSessionActor` deprecated since 4.0.0, is removed as announced. Code
  that still writes `@TerminalChatActor` no longer compiles: write
  `@ChatSessionActor`, which is the same isolation. This changes source
  compatibility only.

### Fixed

- Delegated sub-agents answer in the coordinator's locked response language
  (the one of the settings, else the system's) instead of falling back to the
  language of their English brief: `agent.create` reads the root session's
  section once per batch and puts it in their system prompt, nested taskless
  agents included. Without a locked language (before the first prompt,
  headless runs, ACP) they keep the generic rule, as the coordinator does.
- The `/subagent` detail and the macOS sub-agent tab show the reasoning of a
  sub-agent growing, every paragraph of the phase in progress, until the
  transcript has it: they no longer show only the latest paragraph, replaced
  by the next one and by `🤔 thinking…` in between.
- Reading the transcript of a sub-agent (`/subagent`, the macOS sub-agent
  tabs) no longer starts the tool discovery of a feature (`--list-tools`, and
  the consent it can ask for), not even after the feature bundles were
  reloaded: the calls of tools discovered at runtime are shown without their
  title and presentation until the feature is discovered again.
- The `/subagent` detail and the macOS sub-agent tab show the `🤔 thinking…`
  placeholder again while the agent writes the message that follows a
  completed tool call; the snapshot kept the name of the last call and the
  live activity took it for a running one.
- A `q` typed right after `Enter` in the sub-agent list no longer closes the
  detail it just opened; a consent request that arrives while the detail is
  opening cancels the opening instead of drawing the detail over the consent
  card; and a workspace access request for a folder already trusted leaves
  the detail open.
- The ACP `tool_call_update` of a delegated tool call no longer rebuilds its
  title: it prefixes the agent's name to the title the completion payload
  already carries, with the same result on the wire.
- With the ChatGPT and Claude subscription providers, Stop during a batch of
  tool calls no longer starts the remaining tools of the batch. The calls that
  did not run are closed with the result "Tool execution cancelled before
  dispatch.", so the conversation resumes at the next prompt, as it already
  did with the API providers. In the last permitted tool round, Stop ends the
  turn as a cancellation instead of a too-many-rounds error. The tool loop is
  now shared by all the remote clients (`RemoteToolBatchDispatcher`).
- Waiting for the cross-process lock on the memory graph, for example while
  another ZenCODE session is in the middle of a long transaction, no longer
  occupies the threads of Swift's cooperative pool. It could previously block
  all the other work of the process until the lock was released. Persistence
  now runs on a dedicated serial queue per graph
  (`MemoryPersistenceSerialExecutor`).
- `web.fetch` and `web.search` no longer copy the whole body already
  downloaded for every received chunk: large downloads used to have a
  quadratic cost.
- The Browser request guard now blocks the same non-public IPv6 ranges as Web
  Tools: NAT64 `64:ff9b::/96` with an embedded restricted IPv4 address and
  `64:ff9b:1::/48`, 6to4 `2002::/16` with an embedded restricted IPv4
  address, discard `100::/64`, documentation `2001:db8::/32`, benchmarking
  `2001:2::/48`, and ORCHID `2001:10::/28` and `2001:20::/28`. Previously a
  URL or a host resolving to one of these addresses could reach a private
  destination.

## [4.1.0] - 2026-11-07

### Added

- `ChatSessionPresenter.presentSubAgentToolEvent(_:)` (a no-op by default)
  renders a tool call of a delegated sub-agent in a channel, and
  `ChatSessionController.presentSubAgentToolEvent(_:sessionID:history:)`
  presents it with the shared part: the baseline of the files it touches, its
  live artifacts, and the sub-agent overview. `DirectSubAgentToolEvent.rootSessionID`
  names the coordinator session the agent belongs to.
- `ChatSubAgentTranscript.toolDurations` gives the elapsed time of the
  completed tool calls of a sub-agent, by tool call id, as the Core measured
  them, kept in memory for the agent's last 512 calls. Nothing is saved.
- `DirectAgentToolResult.elapsed` carries the elapsed time of a tool call,
  measured once by the Core's tool executor, so every surface shows the same
  time. It lives in memory only: it is never saved nor sent to the model. It
  is `nil` for a result the executor did not produce (a call cancelled before
  its dispatch, a result rebuilt from a transcript or a saved session).

### Changed

- The status bar shows the name of the selected agent right before the model
  (`Agent · model`), in the terminal UI and in the macOS app. In the app's
  toolbar the agent button shows only its icon and joins the group of the
  model, thinking, tools, skills, tasks, and changes buttons.
- The `/subagent` detail of an agent no longer blocks the prompt: as with the
  shared chat reader, it takes only `↑`/`↓`, `PgUp`/`PgDn`, `Home`/`End`, and
  `Esc` (which closes it), and every other key goes to the prompt, so you can
  type, complete (slash commands and `@` mentions), and send prompts and
  mentions while it stays open. `q` now closes only the list of the
  sub-agents in progress, which stays modal. A command that opens a menu or a
  line prompt closes the detail first.
- The tool events of the sub-agents are routed by the shared session host to
  the session their agent belongs to, the same way for every channel (the
  terminal, ACP, headless Telegram, and the macOS app). ACP and headless
  Telegram now capture the baseline of the files a sub-agent changes, as the
  terminal does, so the turn's file changes know their content before the
  edit.
- Tool calls show their elapsed time outside the terminal too, in the
  terminal's format (`1.25s`, `420ms`). On Telegram, the activity rows of the
  root tool calls end with it (`✅ Read file 1.25s`). In ACP clients (Xcode,
  Zed, …), the title of the `tool_call_update` that completes a tool call
  ends with it (`Read file · 1.25s`), for the sub-agents' calls too.
- The elapsed time of a tool call is measured once, by the Core, and every
  surface (the terminal, the `/subagent` detail, the macOS app, Telegram,
  ACP) shows that time instead of timing the call itself.

### Fixed

- The right border of the `/subagent` detail stays straight on terminals that
  draw the tool icon `🛠️` one column wide.
- The tool calls of the `/subagent` detail now show their target (path,
  pattern, command, …), not only the tool name.
- The completed tool calls of the `/subagent` detail show their elapsed time,
  as in the chat.
- The reasoning of Claude sub-agents stays in the `/subagent` detail after the
  live preview: it is read from the Anthropic thinking blocks of the
  agent's history.
- The live end of the `/subagent` detail matches the sub-agent tab of the
  macOS app: while the agent reasons, its paragraph in progress is drawn as a
  thinking block of the transcript, otherwise `🤔 thinking…`, and nothing
  while a tool runs (its row is already in the transcript) instead of a
  duplicate, indented tool line.
- The sub-agent tabs of the macOS app get both: the target of each tool call
  and the reasoning of Claude sub-agents.
- The sub-agent tabs of the macOS app show the elapsed time of the tool calls
  as the Core measured it, also for the calls that ran before the tab opened.
- The conversation of the macOS app no longer loses the elapsed time of fast
  tool calls that completed before the window drew them running.
- With Claude and ChatGPT subscriptions, the sub-agent detail (the macOS
  app's sub-agent tab and `/subagent`) shows a tool call's elapsed time as
  soon as the call completes, instead of a later refresh or never.
- ZenCODE for macOS shows the file artifacts of the sub-agents live, as the
  terminal does, instead of all at once at the end of the turn, and refreshes
  the git summary when a sub-agent changes a file.

## [4.0.2] - 2026-11-07

### Added

- `/setup` › Data management › **Clean support directory** frees disk space
  in the support directory by deleting only regenerable data: the browser's
  on-device AI model and caches, the dependency downloads and intermediate
  build files of the installed features, and the build directories of the
  macOS app and of ZenCRON. Cookies, logins and the other browser profile
  data, the built feature executables, the installed app and `bin/ZenCRON`
  are kept. It lists the exact paths and sizes and deletes nothing until you
  confirm (default No); no copy is kept. The browser groups are skipped while
  Chrome is using the profile, and the app build directory while a
  `zen --ui` is installing the app. Export backup now runs the same cleanup
  first; No, or no group selected, exports without cleaning; Esc cancels the
  export.
- `/subagent [name|id]` opens, in the interactive terminal and even while a
  prompt is running, the detail of a sub-agent in progress: a full-height
  panel above the input panel with the agent's block from `👥 Sub-Agents`,
  then its transcript (prompts, reasoning, responses, tool calls) and its live
  activity. With a name or id it opens that sub-agent; without one it opens
  the only sub-agent in progress, or lists them to choose with `↑`/`↓` and
  `Enter`. `↑`/`↓`, `PgUp`/`PgDn`, and `Home`/`End` scroll it, `Esc` or `q`
  closes it; meanwhile the prompt receives no text, while the generation, the
  shared chat, and the queued prompts go on. The panel updates at most twice
  a second, and at once when the agent's state changes, following the bottom
  until you scroll up (`End` follows again). Once the agent ends, its last
  reading stays visible. Nothing is saved.

### Fixed

- `/setup` › Data management › Export backup no longer fails with "The
  support directory contains a symbolic link, which cannot be archived"
  because of the installed features or of the browser: the build directories
  of the features (`features/<id>/.build`), which hold only regenerable build
  output and the `release` link that SwiftPM creates, and the per-run files
  Chrome keeps at the root of its profile (`browser/RunningChromeVersion`,
  `DevToolsActivePort`, `Singleton*`) are left out of the backup. Any other
  symbolic link no longer stops the export either: it is left out of the
  archive (neither the link nor its target is saved) and listed with its
  target in the export summary. After an import, rebuild the features from
  `/setup` › Features (Update installed), or with `feature.build` for
  Builder-generated features.
- With the local DS4 provider in the terminal UI, the prompts after the first
  one of a session reuse the KV cache again and prefill only the new text.
  Before, each prompt prefilled the whole conversation again (the status bar
  showed `p:0/…`): after every turn the session took the model id the engine
  reports (for example `deepseek-v4.1-flash`) in place of the configured one
  (`ds4:ds41f-q2`), so the next prompt rebuilt the session without the exact
  token ids of the earlier answers.
- Esc behaves the same way in the whole interactive setup (`zen` first setup
  and `/setup`): it goes back one level.
  - Esc on a prompt returns to the menu that opened that step: the step is
    discarded and what other sections staged is kept.
  - Esc on a menu with Done or Back (Agents, Model bindings for an agent,
    Voice mode) discards the changes made in that menu during the visit;
    Done and Back keep them.
  - Only Esc on the first menu leaves setup: the main setup menu, the
    Quick/Custom setup choice, or the question to rewrite an invalid
    `settings.json`. From `/setup` the chat then resumes.
  - Nested menus return to their parent: the provider family submenus to
    Provider family, the OpenRouter embedding model and the endpoint URL to
    Memory embeddings, the Linux voice file confirmations to Voice mode.
  - An error inside a section (a failed `/models` request, a Telegram pairing
    timeout, an instructions editor that fails) prints `<section> failed: …`
    and returns to the main setup menu without applying that section.
    Features and Scheduled prompts, which act at once, say instead that the
    changes already applied are kept.
  - In Quick setup, Esc in Providers and models returns to the Quick/Custom
    choice; Esc in the response language or the agents keeps the steps
    already completed and opens the main setup menu.
  - In Data management, Esc on the menu returns to the main setup menu. Esc
    inside an action returns to Data management with nothing changed, and a
    failed action, such as an archive rejected by Import, prints its error and
    returns there too; in Clean memory, Esc inside an action returns to the
    graph list.
  - Before, Esc inside a `/setup` section left setup with an error that closed
    ZenCODE, and the setup changes not yet saved were lost.
  - Before, Esc on the action menu of a model binding opened Edit binding, and
    Esc on the model prompt of a binding was ignored: setup went on to its
    thinking and capability with the current model.
  - Before, Esc in the agent tools, skills or instructions, in a binding's
    thinking or capability, and in the checkbox menus of Providers and models
    was taken as a confirmation of the current choice or of none.
- The final response of a turn with tool calls now separates the text of
  consecutive rounds with a line break. Before, the last comment sentence of a
  round and the beginning of the next one stayed on the same line (for example
  `…transcript.## Specifiche concordate`), so `/plan` could reject a valid
  Planner plan with "The Planner produced text but did not register a valid
  structured task list", and `agent.get` / `agent.wait` showed sentences glued
  together. The streamed output does not change.

## [4.0.1] - 2026-11-06

### Fixed

- With the local DS4 provider, tool calls now carry the descriptor title and
  presentation like those of the other providers. Tool rows in the terminal
  UI show their target (file path, command, …) instead of the bare tool name,
  ACP clients receive the proper tool kind instead of `other`, and the
  summaries of delegated agents show the tool they are currently running.
- With the local DS4 provider, `/think` now works. Setup assigns each DS4 model
  the thinking levels of its family, without asking anything, with `high` as the
  default: `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, and `max` for
  DeepSeek V4.1, and `off`, `low`, `medium`, `high`, and `max` for the other
  models (DeepSeek V4, GLM, and Qwen). Models configured earlier get the levels
  when the DS4 setup is run again, and levels already saved for a model are
  kept.

## [4.0.0] - 2026-11-06

> **Breaking release:** compared with v3.2.0, v4.0.0 renames the run mode
> `chat` to `tui`: `ZENCODE_AGENT_MODE=chat` is no longer accepted, and in the
> Swift API of `ZenCODECore` the `.chat` case of `AgentRunMode` and
> `AgentResolvedRunMode` becomes `.tui`, next to the new `.telegram` case. For
> code that integrates `ZenCODECore` directly, it also removes the prompt,
> operation, and sleep-assertion members of `ZenCODEACPBridge` and the Telegram
> members of `TerminalChat`, which the session host and the Telegram channel
> replace. `TerminalChatActor` is only deprecated, in favor of
> `ChatSessionActor`, and is removed in the next major release. See the
> **Breaking** entries below.

### Added

- The terminal UI, ACP clients such as Xcode, and headless runs (`zen -p`,
  including `--jsonl`) now share one chat-session controller, as the base for
  further interfaces. It runs the same plan, goal, file-change, and
  tool-consent handling in every channel, the session operations (new, save,
  list, load, delete, compact, and restore from a checkpoint, DS4 engine
  checkpoints included), the selections of model, thinking level, agent and
  project agents, tools, and skills (with install and uninstall), and `/help`,
  `/plan`, `/goal`, `/review`, `/tasks`, `/changes`, `/undo`, `/artifacts`,
  `/open`, and `/attach`. The terminal UI and ACP share one model list, and
  one command registry decides which commands the terminal UI shows, in its
  command menu and in `/help`, and which run while a prompt is running. ACP
  clients run `/plan`, `/goal`, and `/review` on the same operations, and
  their ACP replies and the ACP wire stay the same. Headless runs compose
  their session from the controller instead of the terminal chat, and their
  output and JSONL records are unchanged. Command output stays the same,
  apart from the `/agents`, `/open`, and `/tasks` entries under Changed and
  Fixed.
- Public Chat API for host apps, such as a macOS app that imports
  `ZenCODECore`: `ChatSessionController`, `ChatSessionPresenter`,
  `ChatSessionObserver` (added to a controller with `addObserver(_:)`, it
  sees every event before the channel's presenter), `ChatInteractionHost`,
  `ChatSessionChannelHooks` (the app's own steps between those of an
  operation; the steps of a new, loaded, or compacted session are one
  `incarnationDidChange(reason:)`, whose `ChatIncarnationChange` names the
  step), `ChatSessionEnvironment`, `ChatModelCatalog`, `ChatCommandRegistry`,
  `TelegramChannel`, and the contracts, notices, and outcomes they use. The
  API follows semantic versioning: see [Docs/embedding.md](Docs/embedding.md).
- `ChatSessionRuntimeFactory`, the public construction point of a session
  runner, described in the same guide.
- `TerminalChat.codeLanguageHint(forPath:)` is public: it chooses the
  syntax-highlighting language of a file from its extension, as the terminal
  UI does, so a host app colors a file the same way.
- `TerminalChat.artifactDiffSourceLineNumbers(_:)` is public: it numbers the
  lines of a unified diff as the terminal's file artifacts do (the old line of
  a removed line, the new line of the others, none for the headers and the
  lines outside a hunk), so a host app numbers a patch the same way.
- `ChatSessionController.activeToolsSummary()` and `selectedPromptSkills()`
  are public: they return the tool groups the session exposes and the skills
  it selected, which the terminal's startup summary lists as `Active tools:`
  and `Active skills:`, so a host app lists them the same way.
- `AgentCoreSessionRunner.localExecAccessMode()` and
  `toggleLocalExecAccessMode()` are public, with
  `ChatSessionNoticeText.localExecAccessModeChangeText(_:)`: a host app reads
  and switches the runner-wide access mode of the terminal's Ctrl+G (never
  persisted; in full access `local.exec` and the destructive tools run without
  asking the authorization handler) and shows the terminal's message for it
  (see [Docs/embedding.md](Docs/embedding.md#full-access)).
- `VoiceModeSession` is public, with `VoiceModeSessionHost`: it is the
  terminal's voice mode for a host app, the `/voice` command with the
  terminal's texts, the instruction sent with each prompt, the final answers
  and comments read aloud, and the live shared-chat messages announced and
  answered by voice. The terminal UI now runs on it, and its voice mode
  behaves as before. One session serves the whole app, one microphone, and
  follows the active window (`setHost(_:announcingMessagesSince:)`);
  `VoiceModeSessionState` (on, paused, reading aloud) is published for a
  status bar, and `init(makeController:)` runs a test `VoiceModeController`
  that records nothing and asks for no permission (see
  [Docs/embedding.md](Docs/embedding.md#voice-mode)).
- Observable session state for host apps: `ChatSessionStateReducer` records
  what a session shows in one ordered log, with a sequence number per entry,
  and publishes a `ChatSessionSnapshot` (transcript, tool activity, the turn in
  progress, overviews, file changes, selection, pending requests, and a
  summary) after every change. `ChatPendingRequestHost` publishes tool
  consents, menus, and text requests in it until the app answers them. The
  log and the snapshot are never saved: see
  [Docs/embedding.md](Docs/embedding.md#observing-a-session).
- `ChatSessionHost`, the container of the chat sessions of one process, for
  host apps and the channels alike. A channel opens a slot for each place it
  runs sessions in (`ChatSlotDescriptor`: identity, working directory,
  presenter, interaction, consent authorizer, channel hooks, commands,
  whether a `ChatSessionStateReducer` is attached, the prefix of the ids of
  its new sessions, and whether a new session keeps the selection of the
  session it replaces, `keepsSelectionOnNewSession`), and the slot runs one
  session at a time (`ChatSessionIncarnation`: id, controller, reducer, and
  an epoch that is never reused). `newSession(in:sessionID:)` and
  `loadSavedSession(in:name:checkpointEntryID:)` replace the session with a
  new controller from the launch profile (a new session of a slot that keeps
  the selection starts from the selection it replaces, a load from the saved
  one); `adoptSessionID(_:in:)` changes the id in place before the runtime
  session exists; `reservePrompt(in:)`,
  `releasePrompt(_:)`, `holdsPrompt(_:)`, `cancelPrompt(in:)`,
  `withReservedIncarnation(_:_:)`, and `withLiveIncarnation(_:epoch:_:)` run
  one prompt per session and keep late work from writing into a replaced
  session; `incarnations(in:)` and `reducer(in:)` observe a slot;
  `closeSession(in:)`, `closeSlot(_:)`, and `shutdown(keepingExternalTools:)`
  end them. The host owns the runner, the Telegram router and poller every
  Telegram channel shares, and the sleep assertion. The terminal UI and ACP
  sessions now run in it; see [Docs/embedding.md](Docs/embedding.md#composition).
- `ChatShellSnapshot`, what a host app's sidebar shows about every session of
  a `ChatSessionHost`: the summary of the session each slot runs, the saved
  sessions of the slots' workspaces, and the Telegram state of the process
  (configured, polling, and the slots the linked chat drives).
  `shellSnapshots()` streams it and `shellSnapshot` is the current one. The
  saved sessions are listed without migrating the store, and they and the
  Telegram settings and poller are read only while an app observes the host
  (from the first `shellSnapshots()` or `refreshShellSnapshot()` to the end of
  its last stream): the saved sessions of a workspace again when a slot of it
  starts another session or a session is saved or deleted, the settings and
  the poller together when a slot hands itself to Telegram, takes itself back,
  or closes, and everything on `refreshShellSnapshot()`, never on a timer. See
  [Docs/embedding.md](Docs/embedding.md#observing-the-host).
- Telegram is a channel of the slot (`TelegramChannel`), in the terminal UI,
  in ACP clients such as Xcode, and in host apps: `/telegram on` hands the
  session to the linked chat, which drives it from then on, and `/telegram off`
  takes it back. In the terminal UI, Telegram works as before, apart from the
  changes listed below. Host apps call
  `ChatSessionHost.activateTelegram(in:primaryChannelDescription:)` and
  `deactivateTelegram(in:presentingCatchUp:)`, which returns the catch-up
  (`ChatTelegramCatchUp`: the log entries the app did not see, by sequence, and
  the response still streaming) and, given `presentingCatchUp`, hands it to the
  app right after the switch, before the rest of the turn in progress;
  `activeChannel(in:)` (`ChatSlotChannel`) says which channel drives a slot,
  and `admitLine(_:in:)` (`ChatSlotAdmission`) which lines a dormant channel
  may still run (`/telegram`, `/telegram off`, and `/exit`). The turns of the
  chat take their composition from
  `ChatSessionChannelHooks.turnSessionConfiguration(for:controller:)`, which is
  `async throws` (a hook that throws refuses the turn), and run inside
  `runTurnFromAnotherChannel(controller:_:)`. `TelegramChannel.stoppedNoticeText`
  is the notice that tells the link stopped. A new or loaded session of a slot
  that Telegram drives keeps the link, and
  `TelegramChannel.rebind(sessionID:displayName:)` moves its topic to the new
  session. The consent authorizer resolves the host that asks each session's
  consent (`ChatToolConsentAuthorizer.setConsentHostResolver(_:)`), so an
  *Always* given in the chat covers the session on every channel.
- Telegram topics: when the bot has Threaded mode (enabled in @BotFather, your
  bot › Bot Settings), each session linked with `/telegram on` gets a topic of
  its own in the private chat with the bot, named after the working directory
  and the end of the session ID. A message in the session's topic reaches that
  session only, and a message in General reaches every linked session. A new
  `/telegram on` after `/telegram off`, or a new launch of ZenCODE, opens a new
  topic; the previous one stays in Telegram and receives nothing more. Without
  Threaded mode every session shares the chat, as before.
- ACP: `/telegram on` hands the session to Telegram, `/telegram off` takes it
  back, and `/telegram` shows its status. While Telegram drives the session
  the linked chat runs prompts, voice notes, `/plan`, `/goal`, `/review`, and
  replies to pending questions, with the editor's composition and environment
  (the files the turn writes go to the client's text file system, not past it
  to the disk, and the agent's skills are selected); answers
  `/start`, `/help`, `/status`, `/changes`, `/diff`, and `/chat`; and
  approves or denies tools with `/allow`, `/always`, and `/deny`, which are
  asked in the chat only. `/undo` is refused from Telegram with a message. The
  editor's prompts are refused until `/telegram off`, whose reply carries the
  catch-up; a turn from Telegram still running cannot be taken over from the
  editor: `session/cancel` stops it (the chat sees `Stopped.`) and the next
  `/telegram off` catches up with it, and a prompt sent meanwhile is refused
  with `A turn from Telegram is running for this session. Send session/cancel
  to stop it, or wait for it to end, then send /telegram off.` `session/load`
  replays the turns run from Telegram with the others. The link is not saved:
  after the client loads the session again, send `/telegram on` again.
- Telegram: while the linked chat drives a session, a turn reaches it with more
  than its responses, with no setting to turn on. The tool calls of the main
  agent are the lines of one activity message, edited in place: `⏳ <tool and
  target>`, which becomes `✅`, or `❌` where the terminal shows ⚠️. A line
  carries no arguments or result, and the calls the terminal does not show,
  such as `agent.message`, get no line. The outcome is written in the line
  where the call started. Any new message in the chat closes the activity
  message and the next call opens a new one below it; editing the task-graph
  card or the sub-agent message in place does not. Updates in quick
  succession are merged into fewer edits, and the message stays in the chat.
  Each completed reasoning block arrives as one collapsed quotation that
  starts with `💭` and the reasoning, shows only its first lines and expands
  with a tap, cut at 3,900 characters, after the response written
  before it. While sub-agents work, a `🤖 Sub-agent` message, one per turn and
  edited in place, shows their summary and one line per agent; it is created
  only when the overview changed since Telegram began to drive the session.
- With several sessions linked to the same bot in one process (for example the
  sessions of one ACP client), `/allow`, `/always`, and `/deny` without a
  request ID where those sessions share the chat (General, or the whole chat
  without Threaded mode) are refused with `ZenCODE: several ZenCODE sessions
  are attached to this chat; reply with the request ID: /allow ID, /always ID
  or /deny ID.`
- Telegram: `/sessions`, `/models`, `/think`, and `/agents` open inline-button
  menus in the linked chat, stateless like the `/chat` picker: a tap applies
  the choice at once, and a tap on a menu whose entries changed since it was
  sent asks to run the command again. `/agents` chooses the active agent, like
  `/models` and `/think`; the profiles associated with the project are chosen
  in the terminal. `/sessions` opens a menu of actions: Load, New, Save,
  Compact, Delete (a ticked list), and Restore checkpoint. As in the terminal,
  the commands and their taps are refused while a response is generating.
- The Planner can author several plans to be executed in sequence when the work
  is too large for one coherent plan, which it decides on its own. Its final
  response has one section per plan, each starting with its own line
  `Piano N/M: <title>` and holding its own `Specifiche concordate` and numbered
  `Implementation plan` (numbering restarts at 1, and `Dependencies:` names only
  points of the same plan); the plans run in the order they appear. A single
  plan has no `Piano` heading and is unchanged. The first plan becomes the
  active, unapproved plan and the following ones form a queue of plans saved
  with the session (an optional field: sessions saved earlier still load).
  `/plan approve` approves and implements only the active plan, `/plan status`
  also lists the queued plans, and `/plan clear` discards the active plan and
  the queue, leaving the copies saved in the library untouched. The next plan
  is never promoted in the same session: the sequence continues through the
  library, with `/plan save` and then `/plan load` in a later session.
  `/plan save` saves all the plans of the sequence, the active one and the
  queued ones, in one atomic write and in sequence order, and with no active
  plan it can promote the latest assistant response that contains several
  plans in the strict Planner format and save all of them, each with its own
  tasks and dependencies. Each plan of a sequence is saved with the goal
  `Piano N/M: <title> — <original goal>`.
- `ChatSessionController.subAgentTranscript(agentID:)` returns the live
  conversation of one sub-agent of the session (`ChatSubAgentTranscript`:
  `ChatTurnEntry.Kind` values, oldest first), so a host app can show what a
  sub-agent does. It reads the agent's backend history at the time of the
  call, a turn still running included, and is `nil` once the agent's backend
  is shut down. The Core keeps no state for it: a host that shows the
  conversation after the agent ends keeps its own last read. See
  [Docs/embedding.md](Docs/embedding.md#overviews).
- ZenCODE for macOS, a native SwiftUI app (Liquid Glass, in the colors of the
  terminal UI, with the ZenCODE icon in the Dock) that replicates the terminal
  chat, one window per workspace. It is a host app of the public Chat API and
  a new standalone SwiftPM package, `Sources/ZenApp`, outside the root
  package: root commands do not build it. It needs macOS 26 and the settings
  and sessions that `zen` saves, so run `zen` once to configure ZenCODE, then
  start the app from the workspace folder with `zen --ui` (macOS only: it
  builds the app on first use and after each update, then starts it detached;
  File > Open Folder… opens another workspace in another window). An empty
  session shows, at the top left as the terminal's startup banner, the
  ZenCODE wordmark and the lines of its startup summary, with their labels in
  orange: the version, the agent, the active tools, the active skills, and
  the working directory, then the commands the window runs, as the terminal's
  `Commands:` line. It shows
  the transcript with Markdown (highlighted code, diffs, tables), thinking,
  tool calls with details and durations, file-change summaries (whose patches
  number the lines as the terminal's artifacts do), the task-graph
  card (like the terminal's section, it shows in the conversation: one card
  per turn, where the graph last changed while the turn ran, and one where
  `/tasks` runs), and the card of the sub-agents in progress, whose rows open a
  read-only tab with the sub-agent's details and transcript in a tab bar under
  the toolbar. The selected tab updates live; a hidden one reads the
  transcript when its agent starts or ends a run, and catches up when it is
  selected. A tab keeps what it read for as long as it stays open, so after
  the agent ends it shows the last conversation it read. The commands
  launched from the toolbar, the menus, and the sessions sidebar select the
  Chat tab first, so their result shows. The Chat tab shows a dot while the
  session waits for an answer; the tabs are not saved, and a new or loaded
  session closes them. The file artifacts show in a sidebar on the right,
  grouped by turn, that the toolbar button or `/artifacts` shows and hides;
  their diffs, captured patches included, number the lines in one column and
  color the source by the file's extension, as in the terminal.
  Tool consent (Allow once, Always allow, Deny, with the command in a code
  box that scrolls past eight lines), menus, and text requests are sheets of
  the window, over any tab. The composer completes
  slash commands, recalls the prompt history, attaches files (picker, drop, or
  `/attach`; an attached image shows small in the prompt and a click shows it
  larger in Quick Look, where a video plays, from the attachment's bytes when
  its file is gone), and queues the prompts sent while a turn runs; Esc stops the
  turn in the Chat tab and does nothing in a sub-agent tab, and ⌘. stops it
  from any tab. A status bar like the terminal's, a sidebar of the current
  and saved sessions (while a saved session loads from it, a large spinner
  centered in place of the conversation shows the step the load is at, until
  its restored conversation appears), and a
  toolbar and Session menu for `/models`, `/think`,
  `/agents`, `/tools`, `/skills`, `/tasks`, `/changes`, `/undo`, `/review`,
  and `/help`, with the toggle of the artifacts sidebar, complete it.
  **New Session** keeps the agent, model, thinking level, tools, and skills
  of the session it replaces.
  **Session > Full Access** (⌃G) is the terminal's Ctrl+G for every window at
  once (each shows a red dot first in its status bar and the terminal's
  `Mode: …` message in its conversation), and is never saved.
  Under its field, the composer names the keys that do something now, as the
  terminal's input panel (`Enter send · Ctrl+G access · Ctrl+Y chat`, with
  `Enter queue` and `Esc stop` while a turn runs, and the suggestion keys
  while suggestions show).
  `/setup`, `/feature`, `/cron`, `/ds4`, and `/tools logs` stay in
  the terminal. See [Docs/app.md](Docs/app.md).
- The shared chat in the macOS app. Each window follows the live chat room of
  its session. A `Chat` panel in the Chat tab, above the composer, shows the
  room's messages one at a time: `Chat · i/N · U new`, the
  buttons for the previous and the next message, `Author: Worker [18:05:09] →
  Coordinator` (the terminal reader's label), and the text, plain and
  selectable. It is invisible while it is closed and every message is read, one
  row (`Chat · N messages · U new`) while it is closed and some are unread, and
  `Chat · 0 messages` while it is open on an empty history. ⌃Y and **Session >
  Show Chat Reader** (**Hide Chat Reader**) open and close it, from a sub-agent
  tab too, and while it is open ←, →, Home, and End change message and ↑ and ↓
  scroll the text, also from the composer (keys with Shift, Option, Command, or
  Control keep their editing meaning). A leading `@coordinator`, `@all`, or
  `@agent-name` in the composer is sent to the room at once, also while a turn
  runs and never queued; the composer completes it, and accepting a suggestion
  only completes (Return does not send). A mention without a message answers
  `ZenCODE message: add a message after the live mention.` and keeps the draft.
  The messages for the coordinator run as hidden coordinator turns of the
  window: the prompt is hidden, like the ones a command builds, and the window
  takes the turn only when it is idle and gives it back when the turn does not
  start. The chat is never saved, and a new or loaded session resets it.
  While Telegram drives the window's session, the room is relayed to the chat
  and the coordinator turns run from Telegram. See
  [Docs/app.md](Docs/app.md#shared-chat).
- Telegram in the macOS app: once Telegram is set up and paired, the app
  handles `/telegram`, `/telegram on`, and `/telegram off` as the terminal
  does. `/telegram on` hands the window's session to the linked chat, which
  runs prompts, voice notes, `/plan`, `/goal`, `/review`, and the permission
  replies, while the window shows the conversation live but accepts only
  `/telegram`, `/telegram off`, and `/exit`: any other line, Full Access,
  attaching files, and loading or deleting a saved session answer `ZenCODE:
  this session is driven from Telegram. Use /telegram off to take it back.`
  The channel's notices show as rows of the conversation, and a new or loaded
  session keeps the link. Two differences from the terminal: `/telegram on` is
  refused while the window runs a line (a turn, or a command waiting for an
  answer) with `ZenCODE: command '/telegram' is unavailable while a prompt is
  running.`, and `/telegram off` shows only `Telegram remote control
  stopped.`, with no `Catch-up from Telegram:` block, because the window
  already showed everything live. See [Docs/app.md](Docs/app.md#telegram).
  For apps that embed the host,
  `ChatSessionHost.telegramChannelCreatingIfNeeded(in:primaryChannelDescription:)`
  and `stopTelegramTurnIfReserved(_:in:)` are now public: the first creates
  the slot's `TelegramChannel` without attaching it, so the app installs its
  `noticeSink` before the first `/telegram on`, and the second stops the turn
  from Telegram that the app adopted at `/telegram off`.
- Voice mode in the macOS app: `/voice on`, `off`, `pause`, `resume`, and
  bare `/voice` work as in the terminal, with its texts and the Voice mode
  settings of `/setup`, also while a turn runs. One voice mode serves the
  whole app and follows the active window: only that window gets the
  dictation, shown live at the end of its draft after the typed text (an edit
  turns it into ordinary text), reads its answers and its main agent's
  comments aloud, announces its shared-chat messages for you, and sends voice
  mode's instruction with its prompts. Switching windows keeps the words
  already dictated as text in the previous draft, stops the reading, and drops
  the live-chat question. Voice sends the whole draft as a typed line, and
  text that reads as a command as a plain prompt. Esc in the Chat tab stops
  the reading and never clears the draft, and the composer names `Esc stop
  reading`; **Session > Voice Mode** and **Pause Voice** (**Resume Voice**)
  run the commands, and every window's status bar shows a microphone, a
  crossed-out microphone, or a waveform while voice mode listens, is paused,
  or reads aloud. While Telegram drives a window, it refuses `/voice` and what
  voice sends. macOS usually asks for the Microphone and Speech Recognition
  permissions on behalf of the app that started ZenCODE, such as the terminal
  for `zen --ui`. Voice mode is never saved and stops when the app quits. See
  [Docs/app.md](Docs/app.md#voice).
- `SharedChatMessageLabel`, a public type of `Chat/Contracts` that builds the
  route label of a live shared-chat message: `timestamp(_:timeZone:)` formats
  the send time as `HH:mm:ss`, and `route(for:participantMap:timeZone:)`
  returns `Worker [18:05:09] → Coordinator` (or `All`, `Operator`, the name of
  the agent, or `Agent`). The terminal reader and the macOS app render the
  same label, and the terminal output is unchanged. The embedding guide also
  describes how a host app observes the shared chat: see
  [Docs/embedding.md](Docs/embedding.md#observing-the-shared-chat).
- `zen --telegram` (or `ZENCODE_AGENT_MODE=telegram`), on Linux and macOS and
  with any agent, runs ZenCODE without the TUI, for a machine that stays on,
  such as a Raspberry Pi under systemd or a Mac started over ssh. The session
  opens with no terminal and is handed at once to the linked Telegram chat,
  which drives it as after `/telegram on`: prompts, voice notes, `/plan`,
  `/goal`, `/review`, `/allow`, `/always`, `/deny`, `/status`, `/changes`,
  `/diff`, `/chat`, and `/help`, with the same output (responses, reasoning
  blocks, tool activity, the task-graph card, and the sub-agents). `/undo`
  answers `/undo is not available in a session started with zen --telegram.`
  Telegram must be set up and paired beforehand, from `zen` with `/setup`: the
  mode never starts setup and never reads standard input or the terminal. The
  agent, model, skills, working directory, and limits come from the options
  (and the matching variables) and stay the same until the restart, so the
  chat has no `/models`, `/agents`, or `/sessions`; the conversation is not
  saved, and incomplete task graphs of earlier sessions are offered to the
  linked chat at startup. Any error during the startup ends the process with
  status 1, with no retry, so that a service
  manager such as systemd restarts it; once the link is up, the long polling
  retries by itself with waits of up to 60 seconds, and the persistent
  problems (an invalid token, another process using the same bot) are logged.
  The log goes to standard error, one line per event with an ISO 8601
  timestamp; prompts and responses are never logged and standard output stays
  empty. SIGHUP is ignored, so closing ssh does not stop the process; SIGTERM,
  and SIGINT unless the parent left it ignored, stop it cleanly with status 0,
  and a second signal forces the exit with status 1. See
  [Docs/zen.md](Docs/zen.md#telegram-mode), which also gives an ssh example and
  a systemd user unit.
- `zen --tui` and `ZENCODE_AGENT_MODE=tui` open the terminal chat explicitly.
  It stays the default, so `zen` without mode options is unchanged.
- The `/setup` DS4 section, when DS4 is already configured, now first offers
  **Reconfigure DS4 models** (the usual flow) and **Rebuild the DS4 engine**.
  The rebuild recompiles `libzencode-ds4` for every configured model in place
  (once per DS4 folder, backend, and architecture), without asking and
  without changing any setting. Use it after you update your DS4 checkout:
  setup reports a library as rebuild required only when `ds4.h`, the ZenCODE
  shim, the folder, or the architecture change, so a change to `ds4.c` alone
  was never offered for a rebuild.
  A `zen` already using DS4 keeps the library it loaded until it restarts.
  See [Docs/ds4.md](Docs/ds4.md#setup).

### Changed

- Terminal prompt: Option+Enter (Alt+Enter) no longer inserts a line break
  in terminals that report the modifier with an extended keyboard protocol,
  and sends the prompt like Enter; Shift+Enter is the line-break key. Where
  Option+Enter arrives as Esc followed by Enter (Option used as Meta), it
  still inserts a line break, because Terminal.app sends Shift+Enter the same
  way.
  Option+D and Option+Delete no longer delete the next word (Ctrl+W and
  Ctrl+Delete still delete a word), and Option+B/Option+F are no longer word
  motions in terminals that report them distinctly; Option+←/→ still move by
  word.
- The `ZenCODE` logo in the startup banner now uses a fixed darker orange
  instead of the dimmed one, so it looks the same in every terminal rather
  than depending on how the terminal renders dimmed text; the prompt and menu
  frames keep their dimmed orange.
- `/telegram on` moves the chat to Telegram: the terminal and the editor no
  longer show the turns until `/telegram off` brings them back and catches
  them up; in ACP, prompts from Telegram are now accepted. The terminal shows
  `Session driven from Telegram. Type /telegram off to take it back.` and
  accepts only `/telegram`, `/telegram off`, and `/exit` meanwhile (every
  other line, a dictated prompt, a mention by voice, and the access-mode
  shortcut answer `ZenCODE: this session is driven from Telegram. Use
  /telegram off to take it back.`); the prompts already queued in the terminal
  wait and run after `/telegram off`, which renders what the terminal did not
  see under `Catch-up from Telegram:`, with the response still in progress,
  before anything more of a turn still running from Telegram; that turn goes
  on in the terminal, where Esc stops it. At `/telegram on` the chat receives
  the last 6 prompts and responses of the session as context. A question the
  session asked (a tool consent, a line of text, an attachment) is asked again
  on the channel that takes the slot. `/telegram on` needs the interactive
  input loop of the terminal UI: where the chat falls back to reading lines
  (standard error is not a terminal, or the window is too small when the chat
  starts) it answers `ZenCODE: /telegram requires the interactive TUI.`
- ACP: a turn that changes files now ends with its file-change summary
  (`🪬 Summary: …` and one line per file) as a final message, before the turn
  completes.
- Terminal: "Always" approvals of destructive tools other than `local.exec`
  (`local.delete`, `git.push`, `git.restore`, and the gated `desktop.run`
  actions) now last for the current session instead of the whole process.
  `local.exec` approvals are still saved and valid across sessions.
- Terminal `/review` turns now give the coordinator `tasks.create`,
  `tasks.list`, `tasks.get`, and `tasks.update`, which the review prompt asks
  for, as ACP already did. ACP turns now get the plan task tools whenever an
  approved plan is open and keep its progress in sync, as the terminal does.
- ACP: the model and the thinking level chosen from the client
  (`session/set_model`, `session/set_config_option`) are now saved in
  `settings.json` as the default for every channel, as the terminal does, once
  the change has taken effect, and new ACP sessions start from that default
  instead of the model resolved when `zen --acp` started. A `modelId`
  sent by the client and `--model` still take precedence. A host app that
  supplies its own models never has a choice saved and keeps its model. ACP
  requests, replies, and notifications are unchanged.
- Terminal: when the chat has no interactive terminal (neither stdin nor
  `/dev/tty` is a terminal), `/open <file-or-url>` no longer opens the file or
  URL and answers `ZenCODE: Opening files is not supported by this channel.`
  A missing file is still reported as not found.
- ACP: when Telegram is set up, `available_commands_update` also lists the
  `telegram` command ("Telegram status, or turn it on/off for this session",
  with the hint "on or off"), after the existing commands.
- ACP: `/telegram` in a prompt is now a command, answered at once. Without
  Telegram set up it answers `ZenCODE: unknown command '/telegram'.` instead
  of being sent to the model.
- Telegram topics: when the topic of a session is created, General receives
  once `ZenCODE session “<name>” now has its own topic; messages sent here in
  General reach every attached session.`
- `/setup` > Telegram now says whether the bot has Threaded mode, while pairing
  and when the stored pairing is kept: `Threaded mode: enabled — each ZenCODE
  session gets its own Telegram topic.` or `Threaded mode: disabled — all
  sessions share the chat. To get one topic per session, open @BotFather ›
  your bot › Bot Settings and enable Threaded mode.`
- `/telegram`, in the terminal UI and in ACP, now shows a `Topic: <name>` line
  while the session has its own topic.
- Terminal: the notices that Telegram polling stopped receiving messages and
  that it recovered now also appear when the chat runs without its status bar
  (standard error is not a terminal, or the window is too small when the chat
  starts). There they were visible only through `/telegram`.
- `TerminalChatActor` is deprecated; use `ChatSessionActor`. It is removed in
  the next major release.
- **Breaking:** for code that integrates `ZenCODECore` directly, the ACP bridge
  keeps its sessions in a `ChatSessionHost`, so
  `ZenCODEACPBridge.SessionState.activePromptID` and `operationState`, and
  `ZenCODEACPBridge.holdSessionSleepAssertionIfNeeded()` and
  `updateSessionSleepAssertion()` are removed, and
  `ZenCODEACPBridge.sessionState(configuration:selectedAgent:epoch:activePromptID:activePromptTask:operationState:)`
  is no longer public; the prompt and operation state are those of the
  host's incarnation (`ChatSessionHost.incarnation(in:)`), and the host holds
  the sleep assertion. `TerminalChat.telegramControlService`,
  `telegramControlState`, `telegramLinkedChatID`, `telegramLinkedChatTitle`,
  and `telegramLinkedUserID` are removed: Telegram is the `TelegramChannel` of
  the terminal's slot (`ChatSessionHost.telegramChannel(in:)`, with
  `isActive`, `linkedChatID`, and `linkedChatTitle`). A
  `TerminalTelegramControlService` created with `init()` now has a dispatcher
  of its own, so two of them on the same bot poll it twice and the Bot API
  answers HTTP 409; the channels of one `ChatSessionHost` share its dispatcher.
- Terminal: `/sessions new` starts a new session with the launch profile's
  selection; the model, thinking level, agent, tools, and skills chosen before
  are not kept. `/sessions load` restores the selection saved with the
  session, and `/sessions restore` the active saved session from a checkpoint,
  as before. The output of the commands is unchanged.
- Terminal: the ZenCODE logo shown at startup is now a compact, three-row
  wordmark with a lowercase "en", instead of the six-row block lettering.
- `/plan load` now loads the first saved plan that is not completed, the oldest
  save among the unfinished drafts, instead of the newest, so the plans of a
  sequence saved in order load as plan 1 and then, once plan 1 is completed,
  plan 2, and so on. `/plan list` still shows the newest save first. Saving a
  plan that is already in the library again keeps its original place instead of
  moving it to the end.
- **Breaking:** the run mode `chat` is renamed `tui`. `ZENCODE_AGENT_MODE=chat`
  is no longer accepted and fails with `Invalid value for --mode: chat`: use
  `ZENCODE_AGENT_MODE=tui` (`auto` still resolves to the terminal chat, now
  `tui`). In the Swift API of `ZenCODECore`, `AgentRunMode.chat` and
  `AgentResolvedRunMode.chat` become `.tui`, and `.telegram` is added to both
  and to `ChatSlotIdentity` (the session of `zen --telegram`): update the
  exhaustive `switch` statements over these enums. See
  [Docs/zen.md](Docs/zen.md#command-line-options).
- The mode options now exclude each other: `--tui`, `--telegram`, `--acp`, and
  the headless options (`-p`/`--prompt`, `-f`, and `--jsonl`) cannot be
  combined, and `zen` answers `Options X and Y cannot be combined.` Before,
  only `--acp` and the headless options excluded each other. Repeating the same
  mode option is allowed. `zen --ui` also refuses `--tui` and `--telegram`.
- Incomplete task graphs from earlier sessions are now offered at startup in
  every mode, not only in the terminal UI, as the menu **Open tasks from
  previous sessions** (one entry per graph, then **Delete old tasks…** and
  **Start fresh**). `zen --telegram` sends the linked chat the menu with inline
  buttons once Telegram is linked: a tap on a graph resumes it, **Delete old
  tasks…** lists toggles with **Done**, and any other message is answered
  `Choose an option from the menu above.` while the menu is open. `zen --acp`
  asks after each `session/new` reply, through `session/request_permission`,
  with one option per graph, **Delete all old tasks** (ACP has no multiple
  selection, so it deletes every listed graph), and **Start fresh**; a
  `session/prompt` sent meanwhile waits for the answer. Every new window of the
  macOS app offers the menu, leaving out a graph that another open window
  already resumed. The terminal menu looks and behaves as before, apart from
  the reworded detail of **Delete old tasks…**. Resuming no longer reuses the id
  of the old session: the chosen graph is moved into the current session, which
  keeps its id, and is removed from the old checkpoint only after the current
  session's checkpoint holds it, so it is never lost (at worst it is offered
  again at the next startup); the old session's other graphs stay. A resumed
  `/goal` workflow continues on the same graph with the next message. The
  Telegram channel now implements generic single and multiple choice menus, so
  the menus of shared commands that answered in Telegram with a non-interactive
  notice now show inline menus. For code that integrates `ZenCODECore`, the
  shared flow is `ChatSessionController.offerResumableTaskGraphs(choiceHost:)`.
  See [Docs/zen.md](Docs/zen.md#recovering-incomplete-tasks-at-startup).

### Fixed

- ACP: `session/cancel` sent while a `_zencode/session/set_model` or
  `session/set_config_option` of the same session is still running no longer
  cancels that reconfiguration, which used to end without a reply. The cancel
  still answers at once, the reconfiguration commits and answers as usual, and
  a running prompt is cancelled as before.
- In ACP clients such as Xcode, only `local.exec` is shown as a "Terminal
  Command". Every other tool that used to report the ACP tool kind `execute`
  now reports the generic `other`, because it does not run a shell command:
  the Xcode build, test, snippet, and preview tools (`xcode.BuildProject`,
  `xcode.RunAllTests`, `xcode.RunSomeTests`, `xcode.ExecuteSnippet`,
  `xcode.RenderPreview`), `swift.build`, `swift.test`, `swift.run`,
  `git.commit`, `git.push`, `git.fetch`, `git.pull`, `git.switch`,
  `browser.goto`, `browser.login`, `browser.act`, `tasks.retry`,
  `feature.reload`, `feature.build`, the permission requests of `desktop.run`
  that open documents or launch applications, and the tool of newly
  scaffolded features.
  The terminal UI keeps their actions (`Run`, `Build`, `Commit`, …). Rebuild
  the installed Xcode, Swift, Git, and Browser features to apply the change to
  their tools.
- Selected skills are no longer dropped from the session when a `/tools`
  change rebuilds it.
- `/sessions delete` now also removes the deleted session from the
  saved-sessions index (`sessions.json`), which kept recording it.
- Terminal `/agents` now says `Switched to agent: <name>. Plan and task graph
  reset; conversation kept.` instead of `… Session reset.`: the conversation
  was already kept, and only the plan and the task graph are reset.
- Terminal: `/tasks`, `/tasks status`, `/tasks list`, and `/tasks ls` typed
  with leading spaces while a prompt is running now show the task graph
  instead of answering `ZenCODE: command '/tasks' is unavailable while a
  prompt is running.`: the action was read from the line before its leading
  spaces were removed.
- Telegram: the live draft of a response sent to a topic now appears in that
  topic, as the final message does, instead of in the chat outside it.
- Telegram: `/review` written in another case, such as `/REVIEW focus on
  parsing`, now keeps its argument as the review focus instead of reviewing
  without it.
- Telegram: the notice shown when the Bot API polling stops now points to
  `/telegram`, which shows the latest error, instead of the nonexistent
  `/telegram status`.
- ACP: the reply to `/telegram on` now includes, after the activation text,
  the notices presented while the session was being linked, for example that
  the Bot API did not create the session's topic. They used to be dropped.
- Terminal: a prompt sent while another one was generating was queued and
  then dropped without running. It now runs when the turn in progress ends.
- Telegram: an *Always* approval given in the linked chat now also covers
  later turns of the session after `/telegram off` or a topic change; for
  `local.exec` it is saved like an *Always* given in the terminal.
- Telegram: with the route without a topic (the one every session shares, as in
  a chat without Threaded mode), the messages of the session's live chat for
  the operator never reached Telegram. They are now forwarded as soon as
  Telegram drives the session, without waiting for a message from the chat.
  Only new messages are forwarded: the ones already in the room when the chat
  starts receiving it are skipped, at the first `/telegram on`, at `/telegram
  on` after `/telegram off` (what arrived while it was off does not come),
  after `/sessions new` and after loading a session, and when the chat gets its
  route back, with a topic of its own or without. Renewing the route while the
  room is being forwarded skips nothing, and a reply to a message already
  forwarded still reaches its sender. A route bound to another session's room
  is still refused.
- Telegram: in a turn driven from Telegram the sub-agent overview was never
  published, so the chat received nothing about the sub-agents. It now is, as
  in the terminal: when an `agent.*` call starts and settles, every 2 seconds
  while a blocking one runs, and when the model work ends. The chat gets the
  `🤖 Sub-agent` message, and each partial (💬) and completed (✅) response
  once, as a message of its own, and not again in a later turn that shows it
  still. What the sub-agents already showed when Telegram began to drive the
  session, in the terminal or in the editor, is not sent: the responses of
  that moment stay out of the chat, and an overview unchanged since then
  creates no `🤖 Sub-agent` message. Only the responses and changes that come
  later reach the chat.
- Telegram: when Telegram drives the session of an ACP client such as Xcode,
  the task-graph card now reaches the chat during the turns run from Telegram.
  It used to be missing. As in the terminal, its final state is published in
  the turn that closes, and a later turn receives nothing born in the previous
  one. The editor receives nothing more than before.
- Telegram: a turn that started in the terminal and ended while Telegram drove
  the session could release the session before its outcome reached the chat,
  so a prompt sent from the chat in that moment started a turn whose messages
  were then cut off by the closing of the previous one. The outcome and the
  summary now reach the chat first; a message sent from the chat meanwhile is
  queued and runs right after them, and a turn from the chat waits for the
  previous turn to finish closing.
- Telegram: while a response was being generated, the chat refused every
  message to the shared chat with "ZenCODE is busy generating a response",
  so the operator could not reach the agents or the coordinator while they
  were working: the reply to the `Writing to @…` card of `/chat`, a reply
  to a forwarded live message, and a line starting with a live `@mention`.
  These now reach their recipient while the session generates, as in the
  terminal; a prompt, a voice note, and an attachment are still refused.
- Terminal: resizing the terminal window, even when the terminal answers the
  cursor position query slowly or several resizes follow one another, no longer
  loses the prompt box to the plain-text fallback ("Terminal layout disabled").
- Terminal on macOS: Shift+Enter now inserts a line break in the prompt also
  in terminals that send it as a plain Enter, such as Terminal.app, without
  configuring the terminal. Likewise, Option+Delete now clears the whole
  draft there instead of deleting one character, and Option+< / Option+>
  move to the start or end of the draft instead of typing `¯`/`˘` (U.S.
  layout) or `≤`/`≥` (Italian, German, French). When one of these keys
  arrives, zen reads the Shift and Option state from macOS, so this
  also works inside tmux. Over SSH and on Linux, Enter keeps sending the
  prompt, Backspace keeps deleting one character and those characters are
  typed. Terminals with an extended keyboard protocol (iTerm2, Ghostty,
  kitty) are unchanged.
- Terminal: after a thinking block that ended with a blank line, the live
  Sub-Agents section was printed again below the previous one at each update
  instead of being updated in place, and its first line lost the left margin.
  The section now keeps its margin and is updated in place.

## [3.2.0] - 2026-10-30

### Added

- Binding presets: a hand-edited `binding-presets.json`, shipped with the
  sources in `Sources/ZenPackageMetadata`, keeps model bindings per provider.
  `/setup` reads it from the ZenCODE source checkout: in `/setup` > Agent model
  bindings, **Apply binding presets** first lets you choose, in a menu, which
  configured providers in the file to use (all selected by default), then
  replaces every agent's bindings with theirs; **Reset** removes every
  agent's bindings. Nothing applies on its own. See
  [Docs/bindings.md](Docs/bindings.md#binding-presets).
- Tester agent role: the new `tester` profile role and the recommended
  `Tester` profile run the builds, tests, and checks that validate a change
  and report the results with evidence, without ever editing files or changing
  Git state. It has shell, files, search, text, and git tools, no memory or
  sub-agents, and is not `readOnly` because the shell needs `local.exec`; the
  role has no runtime effect beyond the profile's own configuration. It is not
  added to an existing `agents.json` automatically: create it with `/setup`
  ("Regenerate the recommended agents" replaces every profile). An
  `agents.json` that contains a `tester` profile is rejected as invalid by
  earlier ZenCODE versions, including an older installed `zen` started by
  scheduled prompts. See [Docs/agents.md](Docs/agents.md#profile-roles).

### Changed

- The README and [Why ZenCODE](Docs/why-zen.md) are reorganized around three
  ideas: talking to sub-agents while they work, capability-based routing with
  model bindings and binding presets, and tools built on request with the
  Builder.
- Command menus now draw their orange frame dimmed, like the prompt frame,
  instead of at full intensity; the menu content is unchanged.
- Providers are identified by stable, readable keys instead of
  generated UUIDs: `openrouter`, `openai`, `anthropic`, `zai`,
  `zai-coding-plan`, `google.gemini`, `deepseek`, `moonshot`, `nvidia`,
  `modal`, `custom`, `ds4`, `chatgpt`, and `claude`. Remote API model ids
  become `<provider>:<model>` (for example
  `openrouter:moonshotai/kimi-k3.1-pro`) instead of
  `remoteapi:<uuid>:<model>`; ChatGPT and Claude subscription and DS4 model ids
  are unchanged. Scripts and scheduled prompts that pass an old
  `remoteapi:<uuid>:<model>` id to `--model` or `ZENCODE_AGENT_MODEL` must use
  the new id; `zen --help` documents the new form.
- Existing settings migrate automatically (settings version 15): at the first
  start, `zen` rewrites `settings.json` (providers, models, selected model, API
  keys, and the memory-embedding provider) and the model bindings in
  `agents.json` to the new keys and ids in one transaction, and an imported
  backup is migrated right after the import. When two configured providers map
  to the same key (for example two OpenRouter entries), the first is kept and
  the other is removed with its models and API key, with a warning that names
  it. Saved sessions that reference an old id still restore.
- A provider can be configured only once: `/setup` marks the providers that are
  already configured and, when you pick one, asks you to reconfigure it instead
  of adding a second copy. This also applies to Custom, the subscriptions, and
  DS4.

## [3.1.0] - 2026-10-28

### Added

- `web.fetch` reads long pages in parts and returns only what you ask for. New
  options: `format` (`markdown`, the default, `text`, or `html`), `offset` to
  continue a truncated result from the `<truncated: … offset=N …>` hint,
  `includeLinks` (a `## Links` section with up to 80 unique links on the first
  call, `true` by default), `mainContentOnly` (`true` by default: navigation,
  sidebars, footers, menus, and dialogs are dropped), `selector` (a CSS selector
  subset such as `article .content` or `h1, h2`), and `render` (`auto`, `raw`,
  or `rendered`). See [Docs/web.md](Docs/web.md).
- `web.fetch` now recognizes the content type instead of treating every
  response as a page: JSON is returned as is (single-line JSON under 256 KiB is
  re-indented), text and XML as is, and PDF text is extracted on macOS (the first
  200 pages, with `pages` and `bytes` header lines). Images and other binary
  content return a `bytes` header and a short message instead of garbage text. A
  missing or generic `Content-Type` is detected from the body.
- `web.search` accepts `timeRange` (`day`, `week`, `month`, or `year`) and
  `region` (a DuckDuckGo code such as `it-it`; `wt-wt`, worldwide, by default).
  It loads up to 3 result pages to reach `limit`, within a 45-second budget.
  When DuckDuckGo answers the HTML endpoint with a bot check, the search is
  restarted on DuckDuckGo Lite; if Lite also asks for one, the call fails with
  an error that tells you to wait about a minute and narrow the query. Results
  from earlier pages are still returned, with a `Note:` line.
- New [web tools guide](Docs/web.md): installation, the inputs and output of
  `web.search` and `web.fetch`, content types, macOS and Linux differences,
  limits, the public-network policy and the
  `ZENCODE_WEBTOOLS_ALLOW_PRIVATE_NETWORK` opt-in, and troubleshooting.
- Memory re-embedding. When you save a different memory embedding model in
  `/setup`, setup lists every memory graph with the entries to embed and the
  archived vectors to delete, and offers to embed them again with the new
  model (the content of each entry is sent to the endpoint). Until then recall
  falls back to keywords for those entries. The run shows one progress line per
  graph, saves every 16 entries, retries busy endpoints (HTTP 429) after 1, 2,
  4 and 8 seconds, stops on HTTP 401, 403 or 404, and stops cleanly with Esc,
  keeping what was saved. Re-embedding adds nothing to the memory file format.
  See [Docs/memory.md](Docs/memory.md#memory-re-embedding).
- **Data management › Rebuild memory embeddings** runs the same re-embedding on
  demand with the saved settings, to resume a stopped run or retry failed
  entries.
- ZenCRON, a small program that cron now runs for scheduled prompts instead of
  `zen`, and that starts `zen`. On macOS, the privacy permissions of a cron job go
  to the first program cron starts and stay with it for the programs it starts in
  turn, such as the features that `zen` launches. `zen` is signed only ad hoc, so
  its identity changes with every installation. ZenCRON does not change from one
  ZenCODE update to the next, so macOS asks once, for ZenCRON. It is a standalone
  SwiftPM package without dependencies, `Sources/ZenCRON`. It looks for `zen` on
  the `PATH=` line of the ZenCODE crontab block, with the rule `/cron add` uses
  to check that line, starts it as a child with the same arguments, environment,
  and standard streams, forwards SIGTERM, SIGINT, SIGHUP, and SIGQUIT, and ends
  with the exit status or the signal of `zen`. When it finds no `zen`, it prints
  `ZenCRON: no executable zen in PATH=<value>` and exits with 127.
  `ZenCRON --zencron-version` prints `ZenCRON 1`. See
  [Docs/zen.md](Docs/zen.md#zencron-the-host-that-cron-runs).
- The **Scheduled prompts (ZenCRON)** section of `/setup` builds ZenCRON and
  installs it at `~/.zencode/bin/ZenCRON` (under `ZENCODE_SUPPORT_DIRECTORY`
  when that is set), without sudo. The installers and the release archives do not
  build or contain it. The section uses the ZenCODE source checkout of the
  optional features and a Swift toolchain, builds in a working copy at
  `~/.zencode/zencron/package`, so later builds are incremental, and ends with a
  message such as `Installed ZenCRON 1 at <path>.`. On macOS an installed ZenCRON
  of the same version is kept, so the permissions granted to it stay valid; on
  Linux it is always replaced, and after a change of the Swift toolchain it must
  be built again from `/setup`. The CI job `zencron-package` tests and builds the
  package on macOS and Linux; run its tests with
  `swift test --package-path Sources/ZenCRON`. See
  [Docs/zen.md](Docs/zen.md#build-zencron-from-setup).

### Changed

- On macOS the `jira-tools` optional feature now stores the Jira API token in
  the same `0600` file under `~/.zencode/jira/credentials/` that it already
  used on Linux, instead of the login Keychain. `/cron` jobs run outside the
  login session and cannot see the login Keychain, so `jira.search` and
  `jira.read` from `/cron` opened the Jira setup in the browser and waited up to
  10 minutes per call. A token already in the Keychain is no longer read or
  migrated: the next Jira call reopens the browser setup. You can remove the old
  `ZenCODE.JiraAPIToken` item with
  `security delete-generic-password -s ZenCODE.JiraAPIToken`.
- `search.glob`, `search.grep`, and `search.locate` are now core tools of `zen`
  instead of the optional `search-tools` feature package. Their names and
  arguments are unchanged, but they run inside `zen` like the `files` and
  `text` tools, work on macOS and Linux, and need no installation. `/tools`
  lists them as the new **Search** group, with the key `search`, and the
  recommended Developer, Builder, Reviewer, Reporter, and Planner profiles use
  it. They only read, so profiles with `readOnly` set, such as Reviewer and
  Planner, keep them. Existing setups keep working: `feature:search-tools` and
  `search-tools` are still accepted as aliases of `search` in `agents.json`, in
  tool selections, and in saved sessions. Nothing is rewritten when `zen`
  starts; the key becomes `search` the next time ZenCODE saves your profiles.
  No persisted file format changes.
- `search.` is now a reserved core tool prefix, like `local.` and `text.`: an
  MCP bridge feature can no longer use it as its `toolPrefix`.
- `web.fetch` now converts HTML to Markdown with a converter built into the
  `web-tools` feature, on macOS and Linux alike. Linux used to return the raw
  HTML cut at `maxBytes`, and macOS used a script that ran inside the WebKit
  page. The whole document (up to 8 MiB) is converted before `maxBytes` and
  `offset` apply, and navigation, sidebars, and footers are dropped by default
  (`mainContentOnly`). See [Docs/web.md](Docs/web.md).
- `web.fetch` output header changed. It lists `url`, `status`, `title`,
  `engine`, `content-type`, `scope`, and `length`, plus `range`, `description`,
  `pages`, `bytes`, and leading `note:` lines when they apply; macOS used to show
  only `url`, `title`, and `engine`. A truncated result now ends with
  `<truncated: N bytes omitted; call again with offset=M to continue>` instead
  of `<truncated: N bytes omitted>`. An HTTP 4xx or 5xx now fails on both paths
  (the rendered path used to show the error page) and the error includes the
  start of the response text, not just the status.
- `web.fetch` `maxBytes` (default 120000, clamped to 1024-1000000) now counts
  the returned content only, not the header lines or the `## Links` section. It
  no longer limits the download: the raw path reads up to 8 MiB.
- `web.search` accepts `limit` up to 30 (it was 10; the default stays 5). The
  output has a `Results: N (engine: …, pages: N)` summary line after `Query:`,
  an empty result lists what to try, and `domains` now also adds `site:` terms
  to the query sent to DuckDuckGo (shown on the `Query:` line) besides filtering
  the results.
- `web.search` and the raw path of `web.fetch` send a browser-like `User-Agent`
  and `Accept` headers (the agent used to identify itself as `ZenCODE/1.0`), and
  `web.search` honors a numeric `Retry-After` of up to 10 seconds when it retries
  an HTTP 429 or 503.
- The optional `web-tools` feature is now described as "Search the web and
  fetch pages, PDFs, and JSON as Markdown or text." in the feature picker (it
  was "Search the web and fetch URLs as text.").
- On macOS, voice mode and Telegram voice messages now recognize speech with
  Apple's SpeechAnalyzer: always on the Mac, and more accurately on long
  speech. The first use of a language downloads its speech model (voice mode
  shows `Voice: downloading the speech recognition model for …`). The draft
  preview updates about once a second instead of word by word, and with the
  Send mode "On a word" the word sends once the phrase ending with it is
  finalized. See [Docs/voice.md](Docs/voice.md).
- The Linux release archives and the downloadable Linux CI builds no longer
  link the Swift runtime and Foundation statically: `--static-swift-stdlib`,
  introduced in 3.0.1, has been removed. The prebuilt Linux `zen` again needs
  the Swift 6.4 runtime libraries on the system. To use optional features on
  Linux, install ZenCODE with `Scripts/install-linux.sh` instead of the prebuilt
  archive: features are built from source on demand, which needs a Swift
  toolchain and a ZenCODE source checkout. The installer sets up both: with
  `curl | bash` it keeps the source copy in `~/.zencode/source`.
- Memory recall now links the notes it selects together with at most 12 links
  per note. A pair selected together again and again gets a stronger link
  (0.7 up to 0.9, never lower than before), and when a note is full the weakest,
  oldest link makes room, together with its mirror link. In **Data management ›
  Clean memory**, **Graph hygiene** trims existing graphs to the same 12 links
  per note and reports them as "excess links". The links add nothing to the
  memory file format. See [Docs/memory.md](Docs/memory.md).
- The OpenRouter embedding model proposed by `/setup` › **Memory embeddings**
  is now `qwen/qwen3-embedding-4b` instead of `qwen/qwen3-embedding-8b`. A model
  you already saved, 8B included, keeps working.
- `memory.restore` now gives the restored entry a vector from the configured
  embedding model when it has none. If the endpoint fails, the entry is still
  restored and found by keywords.
- Memory graph version 4 moves the embedding vectors out of
  `memory.graph.json` into a binary file next to it,
  `memory.graph.json.vectors`, with IEEE-754 binary16 components. The vectors
  file is rewritten only when a vector changes, instead of with every save of
  the graph. Each record carries the entry's id and a fingerprint of its
  content and embedding model, and a vector is used only by the entry it was
  written for: a crash between the two writes or a backup copied without its
  vectors file can leave some entries without a vector (found by keywords until
  **Data management › Rebuild memory embeddings** embeds them again), never
  with the vector of another text. A missing or damaged vectors file loads the
  graph without vectors instead of failing. Versions 1 to 3 still load; the
  graph is rewritten in v4 only by the first save. **Earlier versions of zen
  cannot read a graph saved by this version**: they reject it with
  `unsupportedGraphVersion(4)` and leave it untouched, and there is no export
  to v3. Binary16 was measured on the ZenCODE graph with
  `qwen/qwen3-embedding-4b`: no query's top-5 changed. On that graph (289
  entries, 280 vectors of 4096 dimensions) the 8.7 MB v3 file becomes a 2.5 MB
  JSON plus a 2.3 MB vectors file. The **Clean memory** backup is now two
  files, `memory.graph.json.bak` and `memory.graph.json.vectors.bak`, and the
  graph list shows the size of both graph files. See
  [Docs/memory.md](Docs/memory.md).
- Voice: while voice mode listens, the short comments the main agent writes
  before a tool call are now read aloud as they appear, if nothing else is being
  read and voice mode is not asking you about a live-chat message; otherwise
  they are skipped and only shown in the terminal. The final answer interrupts a
  comment still being read. Thinking, the text of delegated agents and `/plan`
  turns are still not read. `Esc` and `/voice pause` stop a comment like any
  other reading. See [Docs/voice.md](Docs/voice.md).
- Mail that `zen` sends through Mail.app for a text-format `/cron` job on macOS
  now has the answer as plain text instead of raw Markdown, plus the original
  Markdown as an attached `<name>-<yyyy-MM-dd>.md` file. If the attachment
  fails, the message is sent again without it. `-json` jobs are unchanged. See
  [Docs/zen.md](Docs/zen.md#delivery-through-mailapp-macos).
- `/cron add` now writes lines that run ZenCRON, by its absolute path in single
  quotes, instead of a bare `zen`; the rest of the line is as before, and ZenCRON
  starts `zen`. The confirmation has a new line, `  ZenCRON: <path> (ZenCRON 1)`,
  before the `  zen: …` line. Lines written earlier keep a bare `zen` and stay
  valid: `/cron list`, `/cron run`, and `/cron remove` handle them. On macOS they
  still ask for the permissions again after every update; to move one to ZenCRON,
  run `/cron remove <n>` and add it again.
- `/cron add` now needs ZenCRON, on macOS and Linux. Build it first
  from `/setup` › **Scheduled prompts (ZenCRON)**. When ZenCRON is missing or does
  not answer `--zencron-version`, `/cron add` refuses without reading or writing
  the crontab, with `ZenCRON is not installed at <path>. Build it from /setup ›
  Scheduled prompts (ZenCRON), then retry.` or `ZenCRON at <path> does not start
  (<reason>). Rebuild it from /setup › Scheduled prompts (ZenCRON), then retry.`
- The error of `/cron add` when no `zen` is on the `PATH=` line of the block now
  starts with ``ZenCRON runs `zen` with PATH=…`` instead of ``cron runs `zen`
  with PATH=…``, because ZenCRON is the program that looks for `zen`. The rest of
  the message is unchanged, and nothing is written.

### Fixed

- On Linux, `web.fetch` and `web.search` never completed: the loader's
  completion callback was declared only on a subclass of the delegate that
  conforms to `URLSessionTaskDelegate`, which swift-corelibs-foundation never
  dispatches to. Every call hung until the feature invocation timeout. The
  callback is now an override of the conforming class, and a test exercises the
  dispatch path corelibs uses.
- The bindings table in the **Agent model bindings** setup menu is no longer
  cut short with `…` when it is taller than the room left by the agent list.
  The table now scrolls: press Tab to move control from the list to the table,
  use ↑/↓ (or j/k) to scroll it one row at a time, and press Tab again to go
  back to the list. While the table is in control the list is dimmed and its
  cursor is hidden, and the help line shows the keys. Menus without a header, or
  whose header fits, look and behave as before.
- On macOS, the permission prompts of scheduled prompts (Desktop, Calendar,
  Reminders, Contacts, and others) came back after every update of `zen` or of
  the features, because macOS gave the permissions to `zen`, whose ad-hoc
  signature changes with each installation. Jobs added with ZenCRON no longer
  ask again after an update. Entries added before ZenCRON keep running `zen`: run
  `/cron remove <n>` and `/cron add` again for each of them.
- The documentation told macOS users to grant Full Disk Access to
  `/usr/sbin/cron` for a working directory or prompt file in Documents, Desktop,
  or Downloads. macOS checks the program that cron starts, not cron itself. The
  permission now goes to ZenCRON, `~/.zencode/bin/ZenCRON`, and macOS asks for the
  protected folders once.

### Removed

- The optional `search-tools` feature package (`search-tools-feature`) is
  removed from the catalog of optional features.
  `zen --install-features search-tools` now fails with
  `Unknown optional Swift feature: search-tools.`, and the package no longer
  appears in the optional-feature picker. A copy already installed in
  `~/.zencode/features/search-tools/` (or under `ZENCODE_SUPPORT_DIRECTORY`) is
  ignored: it is neither loaded nor listed. ZenCODE does not delete the folder,
  so you can remove it yourself once you no longer need it.

## [3.0.1] - 2026-10-27

### Added

- ACP terminal authentication: a client that declares
  `clientCapabilities._meta["terminal-auth"]: true`, as the ACP Registry
  validator does, receives the `zencode-setup` authentication method
  (`type: terminal`, **Set up ZenCODE**, `args: []`). The client runs `zen`
  without arguments in a terminal, which opens the interactive provider and
  sign-in setup when ZenCODE is not configured yet, and then reconnects. The
  **Continue with ZenCODE** acknowledgement offered to clients with an `auth`
  capability is unchanged and comes first when both apply.

### Changed

- The Linux release archives and the downloadable Linux CI builds link the
  Swift runtime and Foundation statically (`--static-swift-stdlib`), so the
  prebuilt `zen` runs on Linux without a Swift toolchain. System libraries such
  as libcurl are still loaded from the system.

### Fixed

- `zen --acp` (or `ZENCODE_AGENT_MODE=acp`) on an installation that is not
  configured no longer starts the interactive setup inside the ACP stream,
  where it consumed the client's input, wrote nothing on stdout, and exited
  with status 1. The agent now answers `initialize` normally, and
  `session/new`, `session/load`, `session/resume`, `session/prompt`, and
  `_zencode/model/preload` return the ACP `auth_required` error (`-32000`)
  until ZenCODE is set up.

## [3.0.0] - 2026-10-26

> **Breaking release:** compared with v2.4.0, v3.0.0 requires a `role` in every
> `agents.json` profile, with no automatic migration (`/setup` offers to rewrite
> the file with the recommended profiles). It removes the `ds4-server`
> integration and the injected `DS4ServerEndpoint` seam: DS4 runs in-process, so
> build the DS4 engine library from `/setup` or with
> `Scripts/build-ds4-engine.sh` before you use a DS4 model again. It also stores
> project data under a name-based project key, so the project memory, saved
> sessions, task graphs, and saved plans written by v2.4.0 are no longer read.
> See the **Breaking** entries below.

### Added

- DS4 runs in-process: a DS4 model is served by the `zen` process itself,
  with no `ds4-server` child and no loopback endpoint. `ZenCODECore` loads
  `libzencode-ds4.{dylib,so}` at runtime with `dlopen`. The library is a ZenCODE
  C shim built on your machine against your DS4 checkout, by
  `Scripts/build-ds4-engine.sh` or from `/setup`, which offers to build it. `zen`
  has no compile-time dependency on DS4. The `metal`, `cpu`, `cuda`, and `rocm`
  backends are supported; `cuda` and `rocm` are not yet verified on a real GPU.
  Closing an agent backend (for example on an agent switch) releases only its DS4
  sessions; the loaded model stays resident. The engine is closed when `zen` exits,
  when a different DS4 model is requested, or when a new agent backend uses a
  non-DS4 model while no DS4 session is live.
  See [Docs/ds4.md](Docs/ds4.md).
- DS4 `/ds4` command, available with a DS4 model: `/ds4 status` shows the model,
  engine, library, context, KV cache, pool sessions, power, steering, and hints
  without opening the model. `/ds4 power <1-100>`, `/ds4 steer <-100..100>`, and
  `/ds4 hints on|off` change the values for the session only; they are never
  saved.
- DS4 KV checkpoints: `/sessions save` and `/sessions <name>` write
  `<name>.ds4kv` beside the session file, and loading that session with a DS4
  model restores it, so the saved KV state is reused instead of evaluating the
  whole prompt again when the checkpoint is compatible. Nothing else writes a
  checkpoint. A checkpoint is skipped for sessions with images or
  without live DS4 state, is deleted with its session, and is not part of
  snapshots or task checkpoints. It can be several GB. See
  [Docs/ds4.md](Docs/ds4.md#kv-checkpoints-ds4kv).
- DS4 vision: with a vision projector (`visionRelativePath`), images in user
  messages and tool results are encoded for the model. Without one, the images
  are ignored and a diagnostic is shown. Images in the history are encoded again
  on every round.
- DS4 native transcript and tools: prompts use the chat template and tool syntax
  of each model family (DSML for DeepSeek V4, DSML41 for DeepSeek V4.1, GLM, and
  Qwen), reuse the KV cache of the common prefix, and map `/think` to the engine
  modes. Session compaction follows the ds4-agent rule at 85% of the context.
  Turns the model generated are replayed with the exact token ids it sampled
  instead of tokenizing their text again, so a model with recurrent state
  (Qwen3.8-Flash-Next) reuses the KV of the previous round instead of rebuilding
  the whole prompt. The engine library ABI is now version 2, so a library built
  before this change must be rebuilt (from `/setup` or with
  `Scripts/build-ds4-engine.sh`).
- DS4 engine options per model: the MTP and DSpark support models, the steering
  file and scales, quality, warm weights, threads, prefill chunk, the CUDA or
  ROCm architecture, the number of engine sessions (`engineSessions`, 1 to 8,
  default 2), and advanced extra arguments for DS4's distributed or multi-GPU
  options, validated by DS4's own parsers.
- DS4 live throughput: while a DS4 model works, the status bar shows one label
  after the token counters. During prefill it reads `p:1.2k/8.0k 512.0 tok/s`:
  the tokens evaluated so far out of those to evaluate (the cached prefix is not
  counted) and the prefill speed, as soon as it can be measured. Then it
  becomes `p:512.0 g:42.1 tok/s`: the prefill speed stays next to the live
  generation speed. Both speeds always show one decimal. At the end of the round
  the label keeps the exact values reported by the engine, until the next
  request replaces them; when the whole prompt was already cached only `g:` is
  shown. Other providers do not show it.
- Voice: while voice mode listens, the speech recognized but not yet sent
  appears live at the end of the prompt draft: word by word on macOS, in both
  Send modes, and one speech segment at a time on Linux with the Send mode
  "On a word". Dictation is appended after typed text; when voice sends, the
  whole draft goes out, typed text included, and typing turns the dictation
  into ordinary text. See [Docs/voice.md](Docs/voice.md#the-prompt-draft).
- Headless prompt file: `zen -f PATH` runs one non-interactive turn whose prompt
  is read from a file. `PATH` must be an absolute path. The file is read as
  UTF-8 text when the run starts; a missing, unreadable, empty, or non-UTF-8 file
  makes the run fail with exit status `1`. With `-p`, the file is added as
  context after the `-p` text, whichever option comes first, and redirected
  stdin is still appended. `--jsonl` works with `-p` or `-f`. See
  [Docs/zen.md](Docs/zen.md#command-line-options).
- Scheduled prompts: `/cron` lists, adds, removes, and runs prompts in the
  crontab of the system user (`/cron list`, `/cron add`, `/cron remove`,
  `/cron run`, and `/cron mailto`). ZenCODE owns one delimited block at the end
  of the crontab and leaves every other line unchanged; there is no daemon and
  no new file under `~/.zencode`. Cron mails each run's answer text, and errors,
  through the system `sendmail`, to the local mailbox of the crontab owner by
  default; `/cron mailto` changes the recipient. `/cron add -json <schedule>
  <prompt>` schedules a `zen --jsonl -p` job instead: cron then mails the JSONL
  records of the run in the mail body (cron attaches no files), and
  `/cron list` shows the output kind of each entry. Cron runs `zen` by name,
  through a `PATH=/usr/local/bin:/usr/bin:/bin` line at the head of the block,
  and `/cron add` refuses to schedule when no `zen` is on that path. `/cron run`
  starts an entry at once with cron's environment, including that `PATH`, and
  reports the result in the terminal. The new `Scheduled prompts` section of
  `zen --doctor` warns about a missing `crontab` or `sendmail` and, on WSL,
  about the cron service. Completion after `/cron` explains each parameter: the
  subcommands, the `-json` option, schedule aliases and examples, the five
  numeric cron fields (no month or day names), `<n>`, and the `mailto` options.
  `/cron add <schedule> -f <path> [<prompt>]` schedules a prompt read from an
  absolute file path: the file is checked before scheduling and read again at
  every run, the path may be quoted, and completion after the schedule offers
  `-f`. `/cron add [-json] -agent <name> <schedule> …` schedules the prompt for
  an agent profile, written as `zen --agent '<name>'`, for example
  `/cron add -agent Organizer 30 7 * * 1-5 Prepare my daily briefing`; the
  name must match an existing profile, as `zen --agent` requires, or nothing is
  scheduled. Without `-agent` the entry runs with the default `Developer`
  profile, whatever agent is selected in the session. Completion offers
  `-agent` before the schedule. A job always runs in the working directory of
  the session where `/cron add` was typed: the `/cron` help says so, and the
  confirmation of `/cron add` shows it on a `dir:` line. See
  [Docs/zen.md](Docs/zen.md#scheduled-prompts-crontab).
- Project agents: `/agents` now opens a single multiple-selection menu. `Space`
  or `X` associates the highlighted profile with the current project, `A`
  selects every profile, `N` none, and `Enter` saves the ticks and makes the
  highlighted profile the active agent (the cursor starts on the active agent,
  so confirming without moving keeps it); `Esc` or `Q` cancels without saving
  anything. The sub-agents tool sees only the profiles visible to the project:
  the "Delegatable agent profiles" roster in the system prompt lists just
  those, and `agent.create` rejects any other profile. The association is
  stored per project in `~/.zencode/projects/<project key>/agents.json`,
  outside the repository, keyed by the project name like the project memory
  (see the project key entry under Changed), and the file is written only when
  the ticks change. A project without that file sees only the system profiles
  (the recommended profiles, whose ID is their role), and the menu shows just
  those ticked; once saved,
  the selection is literal, so an empty one leaves no profile delegatable and
  profiles created later are not added automatically. Choosing the active
  agent still lists every profile, and `/agents list`, `/agents <name>`, and
  `/agents <number>` are unchanged. `/plan`, `/review`, and `/goal` delegate
  only to visible profiles too: `/plan` and `/review` (TUI, ACP, and Telegram)
  use the visible profiles with the `planner` or `reviewer` role and, when
  there is none, always stop with
  `ZenCODE: no agent profile with the reviewer role is available for this project. Tick one with /agents.`
  (or the planner equivalent), with or without a saved selection and without
  falling back to the recommended profiles. See
  [Docs/agents.md](Docs/agents.md#project-agents).
- Agent profile roles. **Breaking change:** every profile in `agents.json`
  must now have a `role`, one of `developer`, `builder`, `minimal`, `planner`,
  `reviewer`, `reporter`, `organizer`, or `promoter`, and the role alone
  determines the kind of agent; the ID and the name carry no meaning and the
  role is never deduced from them. Existing `agents.json` files without `role`
  (or with any other value) are no longer valid: ZenCODE requires setup, names
  the profile with the missing or wrong `role`, and `/setup` offers to rewrite
  the file with the recommended profiles. There is no automatic migration. The
  recommended profiles are now system profiles whose ID is their role
  (`developer`, `planner`, …) instead of the former fixed UUIDs; custom
  profiles keep a different ID. `developer` is the default agent (the system
  Developer when present, otherwise the first developer profile), `/plan`
  delegates to the planner profiles and forces their core tools read-only,
  `/review` delegates to the reviewer profiles, and the builder role enables
  `/feature` and the feature-management tools; the other roles have no
  runtime effect beyond the profile's configuration, except `organizer` (see
  the Organizer entries below). With several profiles in
  the same role, the delegation prompt lists them all and the model may use
  any of them. `/setup` asks for the role with a required **Role** choice among
  the eight roles and adds the system Developer only when no profile has the
  developer role. The delegatable roster shows `role: <role>` for every
  profile, and the `/agents` menu describes every profile by its role.
  Per-project selections and saved sessions that refer to the former UUIDs are
  not migrated and behave like references to a deleted profile. See
  [Docs/agents.md](Docs/agents.md#profile-roles).
- Global Organizer memory: sessions whose profile has the `organizer` role keep
  their memory in one global graph, `<supportDirectory>/memory/global/memory.graph.json`
  (`~/.zencode/memory/global/memory.graph.json` by default), instead of the graph
  of the working directory. Their `memory.*` tools and automatic recall use it
  from any working directory. The graph has the same format and store as the
  workspace graphs; project graphs are not aggregated into it, and automatic
  learning never writes to it. Other roles keep the workspace graph. See
  [Docs/memory.md](Docs/memory.md).
- `agent.create` items accept `profileRole`, one of the eight roles, exclusive
  with `profile` and not combined with `model`. The runtime chooses the profile
  and its model binding together, among the profiles of that role associated
  with the sub-agent's project and all their delegatable bindings: the lowest
  capability that meets `complexity`, or the highest with a capability-gap
  warning. `complexity` (1-10) is required with `profileRole` unless the item has
  a `taskID`, whose complexity takes precedence. Each item also accepts
  `workingDirectory`, an existing directory equal to or inside the coordinator's
  working directory, absolute or relative to it. Omitted, the sub-agent inherits
  the coordinator's directory; files, shell, git, project memory, and
  project-agent association follow the sub-agent's directory. Symlinks are
  resolved to check that directory: the sub-agent works under the
  coordinator's own unresolved path, following any link inside it to its
  target. See
  [Docs/agents.md](Docs/agents.md#sub-agents).
- Organizer delegation roster: the system prompt of an `organizer` session lists
  the roles it can delegate to, with their descriptions and the rules for
  `profileRole`, `complexity`, and `workingDirectory`, instead of the "Delegatable
  agent profiles and model bindings" roster. Only the roles of the profiles
  associated with the folder the Organizer is launched from are listed. Its task
  workflow policy also delegates by role, never naming a profile or model. Other
  coordinators are unchanged.
- Organizer launch-folder projects: when an `organizer` agent is selected
  (`--agent`, `/agents`, or an ACP or app session created with it), its session
  context lists, as `Projects in the launch folder`, the first-level,
  non-hidden folders of its working directory (at most 100, the rest counted;
  symbolic links are not listed). The list is read once, when the agent is
  selected, and does not change during the session; selecting the Organizer
  again reads it anew. The recommended `Organizer` instructions take the
  project folder from that list or from memory. Regenerate the recommended
  profiles in setup to apply them. See
  [Docs/organizer.md](Docs/organizer.md#selecting-organizer).
- Memory cleanup from `/setup` › Data management › Clean memory: pick a memory
  graph (the current project, the global graph, or another project) and remove
  archived entries unchanged for N days (default 30), archive entries that were
  never recalled and have not changed for N days (default 180, scaled per
  category), and tidy the graph (superseded entries, dangling links, unused tags
  and clusters, unusable embedding vectors). A preview with counts and titles
  comes first and nothing changes without a confirmation. The graph is copied to
  `memory.graph.json.bak` in the same transaction, replacing any previous copy;
  `zen` never loads it, and it is restored by hand with `zen` closed. The memory
  folder of another project can be deleted from the same menu, with no copy.
  Nothing is saved in settings or read from the environment, and a cleared
  embedding vector is regenerated only when its entry is next written or updated.
  See [Docs/memory.md](Docs/memory.md#memory-cleanup).

### Changed

- The default agent is now chosen per project. When no agent is given with
  `--agent`, the launch agent is the system Developer if the project associates
  it, otherwise the first associated `developer` profile in `agents.json` order;
  a project with no associated developer keeps the global default. ACP resolves
  it again for the working directory of each `session/new` and `session/load`,
  while an explicit `--agent`, `agentId`, or `agentName` still selects any
  profile. See [Docs/agents.md](Docs/agents.md#profile-roles).
- DS4 setup builds the engine. After you select the GGUF files and the settings
  of each model, setup checks the engine library and, when it is missing or must
  be rebuilt, asks **Build the DS4 engine now?** (default: yes). The library
  state (built, missing, or rebuild required) is shown in the setup detail. A
  failed build prints the error and the manual command, and keeps the staged
  settings. Each model can also take an optional vision projector and an MTP or
  DSpark support GGUF. Setup still does not download a checkout or models, probe
  the hardware, or call `/models`. See [Docs/ds4.md](Docs/ds4.md#setup).
- The DS4 `ds4Runtime` manifest gains optional fields: `visionRelativePath`,
  `mtpRelativePath`, `steeringRelativePath`, `dspark`, `mtpDraftTokens`,
  `mtpMargin`, `quality`, `threads`, `prefillChunk`, `warmWeights`,
  `steeringFFN`, `steeringAttn`, `cudaArch`, `rocmArch`, `engineSessions`, and
  `extraEngineArguments`. Manifests without them remain valid. Auxiliary paths
  are relative to the DS4 checkout and must not be symlinks.
- The DS4 provider base URL `http://127.0.0.1:8000/v1` is now only a
  compatibility placeholder, which the in-process engine does not use.
- **Breaking:** Project data now follows a moved project folder. Project
  memory, the project agents chosen with `/agents`, saved sessions, task
  graphs, and saved plans are stored under a project key derived from the
  project name (the name of the working directory folder, compared
  case-sensitively) instead of the SHA-256 digest of the full path:
  `~/.zencode/{memory,projects,sessions,task-graphs}/<name>-<24 hex of SHA-256(name)>/`.
  Two folders with the same name are now the same project and share all of
  this data, and `sessions.json` keeps one entry per project name. The macOS
  workspace tool consent ("Trust this folder?") stays tied to the folder path
  and is asked again after a move. There is no automatic migration: the
  project memory, saved sessions, task graphs, and saved plans written by
  v2.4.0 under `~/.zencode/{memory,sessions,task-graphs}/<64 hex of SHA-256(full path)>/`
  are no longer read. They stay on disk unchanged. See
  [Docs/zen.md](Docs/zen.md#project-key).
- The recommended `Organizer` agent profile has rewritten instructions. On
  request it gives a daily briefing (today's events, overdue reminders and
  reminders due today, a one-line triage of unread mail, and open project
  items) and plans the day or the week. It writes mail and messages in the
  user's voice and sends a draft only after an explicit yes for that draft:
  one approval covers exactly one operation. It asks for a preference only
  once and records it in memory, points out what it notices without acting on
  it, and reports the result of delegated work as unvalidated. The new
  [Docs/organizer.md](Docs/organizer.md) guide describes the profile. Existing
  `agents.json` manifests are not changed; regenerate the recommended profiles
  in setup to apply the new instructions.
- The recommended `Organizer` instructions keep project state in the global
  memory graph, with one `entity` entry per project (name, absolute folder path,
  purpose) and its state in `fact` entries. Project work is delegated by
  `profileRole`, `complexity`, and `workingDirectory`, never by profile name or
  model, and only when the user asks for it; to read a project's state, the
  `Organizer` delegates to the `reporter` or `reviewer` role. Regenerate the
  recommended profiles in setup to apply them; existing `agents.json` manifests
  are not changed.
- The `agent.create` item schema no longer marks `profile` as required: each
  item must name exactly one of `profile` or `profileRole`, which the runtime
  enforces.
- The recommended `Reporter` agent profile is now `readOnly`, like `Reviewer`:
  its core `files` and `text` tools are limited to read-only descriptors, while
  its search and Git feature tools are unchanged. Existing `agents.json`
  manifests are not changed; regenerate the recommended profiles in setup to
  apply it.
- Voice: voice mode now reads every final answer aloud in full, however long it
  is. The answer length limit in `/setup` > Voice mode is removed, and so is the
  `voice.maximumSpokenCharacters` setting that 2.4.0 saved: a saved value is
  ignored and disappears from `settings.json` on the next save. While voice
  mode listens, each prompt also asks the model for short sentences and brief
  comments on what it does as it works. The comments appear in the terminal,
  and only the final answer is read aloud. The instruction is sent with the
  request and is not saved in the session history.
- The border of the Authorization card now uses a dimmed light blue, the color
  of the `[R]`, `[A]`, and `[C]` keys, instead of full orange, so the card looks
  lighter, like the prompt frame. The "Authorization" title in the top border
  and the `❯` marker before the command stay full orange, without dimming.
- File artifacts larger than the 64 KiB evidence limit now show the start of
  their diff instead of only "Diff unavailable: file or operation evidence
  exceeds the byte limit." This covers files added, deleted, or modified during
  a turn and detected by the workspace checkpoint, including files created by
  `local.exec` or a script. The artifact keeps the whole hunks and lines that
  fit in 64 KiB, or in what is left of the 256 KiB per-turn limit. It also
  shows the full `+N -M` counts and a note such as "Diff truncated: showing the
  first 1200 of 3142 diff lines". Only the printed diff is shortened: `/undo`
  still uses the complete patch. ACP tool updates are unchanged.
- `/review` no longer puts the diffs of the changed files in its request to
  the Reviewers. It lists each file with its status and `+N -M` counts, or
  `(binary)`, and the Reviewers read the current files. Before, every diff was
  sent in full, so a large or generated file made the request very large.

### Removed

- **Breaking:** Removed the `ds4-server` integration. ZenCODE no longer starts,
  adopts, probes, or stops a `ds4-server` on loopback, and it no longer waits
  for `/v1/models`. The `DS4ServerSupervisor` actor and its port reservation are
  gone. Before you use DS4 again, build the engine library: run `/setup` for the
  DS4 provider, or `Scripts/build-ds4-engine.sh`.
- **Breaking:** Removed the injected `DS4ServerEndpoint` seam (`ds4Endpoint` in
  composition roots and tests). A DS4 model always runs as the in-process engine,
  and no ready loopback endpoint is injected.
- **Breaking:** Removed `batchedSessions` from the DS4 `ds4Runtime`. It is
  ignored when a manifest is read and is never written again; the number of
  sessions the engine keeps is `engineSessions`.

### Fixed

- `/plan` no longer fails with "The Planner agent did not produce fresh
  output" when the Planner writes progress comments before its questions or
  its plan. Only the block from its `Planner questions`, `Specifiche
  concordate`, or `Implementation plan` heading onward is kept, and the
  coordinator now keeps waiting for a Planner that takes longer than 90
  seconds.
- `/plan` no longer rejects a valid final plan with "did not register a valid
  structured task list" after the operator answers the Planner's questions. The
  continuation turn now tells the coordinator how to register that plan: one
  `todo.write` with `mode` "upsert", IDs `plan-<token>-N`, the complete text of
  each point, and dependencies translated to those IDs. It also asks the
  Planner to write each `Dependencies:` line on its own line, never at the end
  of a bullet or a paragraph.
- `/plan save` without an active plan now keeps the whole task list of a plan
  written in the Planner format. When the promoted answer has `Specifiche
  concordate`, a numbered `Implementation plan`, and a `Dependencies:` line on
  its own line for every point, the saved plan has one task per point with its
  dependencies, and `/plan load` and `/plan approve` use those tasks. Before,
  the saved plan had no tasks and approval replaced it with a single generic
  task. Any other answer is still saved as text only and still receives one
  task at approval.
- Voice: on macOS, a short pause while dictating no longer replaces the words
  said before it with the next ones; after a pause the dictation continues on a
  new line and the whole text is sent.
- Telegram voice messages on Linux: when `opusdec` fails on an audio file, for
  example an `.ogg` file that holds Vorbis rather than Opus, `ffmpeg` now
  decodes the same file if it is installed. The error is reported only when
  both decoders fail, and then it names the reason of each one. Without
  `ffmpeg` the `opusdec` error is reported as before.
- File artifacts: a file created during a turn by a tool other than a direct
  file edit (for example a script run with `local.exec`) now shows its content
  as an added-file diff instead of "Diff unavailable: text evidence is binary,
  uncertain, or outside the evidence byte limit." The workspace checkpoint
  computed no diff for added and deleted files. Undo of a turn that adds or
  deletes files now reverses the same patch as other changes and still falls
  back to the saved file content if the patch cannot be applied.
- File artifacts and undo: a change that removes a line starting with `-- `
  (for example an SQL or Lua comment) or adds a line starting with `++ ` no
  longer shows that line replaced by the file name in the diff. The workspace
  checkpoint rewrote such lines as if they were the `---`/`+++` file headers,
  so the diff was wrong and undo of that turn could not reverse the patch and
  had to restore the saved file content instead.
- `local.applyPatch`: a patch that removes a line starting with `-- ` or adds a
  line starting with `++ ` no longer lists that line as an extra file. The
  terminal tool call line showed, for example, `schema.sql (+2 more)` instead
  of `schema.sql`, and ACP tool calls listed those lines as file `locations`.
  Lines inside a hunk or inside a `*** Update File:` section are no longer read
  as `---`/`+++` file headers.
- `local.applyPatch` now applies a unified diff that removes a line starting
  with `-- `, for example an SQL or Lua comment. The removed line was read as
  the header of another file: the tool failed with "Malformed patch: missing
  +++ header", or, when the next line started with `+++ `, it reported success
  without changing the file and created an empty file named after that line.
  The tool now recognizes file headers with the same rule as the tool call
  line, so both list the same files.
- `local.applyPatch` now reads CRLF payloads the same way on every platform. On
  Linux, a CRLF patch and a CRLF file were not split into lines, so the patch
  failed. On every platform, a `*** Begin Patch` payload with CRLF was rejected,
  and the `---`/`+++` headers of a CRLF unified diff kept the `\r` in the file
  name. Line content is compared byte for byte: a CRLF patch matches a CRLF file
  and keeps its line endings, while an LF patch does not match a CRLF file. A
  CRLF unified diff still cannot end with a context or removed line, because the
  last line of the payload has no `\r`; end it with a `\ No newline at end of
  file` line.
- Headless runs (`zen -p`, `zen -f`, `--jsonl`, and `/cron` jobs) now apply the
  prompt skills of the selected agent profile. Before, a headless turn had no
  skill selected. `--skills` and `ZENCODE_AGENT_SKILLS` still apply only to the
  chat startup and are ignored by headless runs.

## [2.4.0] - 2026-10-24

### Added

- Voice: the interactive terminal has a voice mode that works with any agent
  on macOS and Linux. `/voice on` starts it, `/voice off` stops it,
  `/voice pause` stops listening and reading answers aloud, `/voice resume`
  restarts both, and `/voice` alone toggles pause and resume. Voice mode lasts
  only for the current TUI session and survives agent and session switches.
  Each utterance becomes an ordinary prompt after a pause, and every final
  answer, including results of delegated agents, is read aloud without
  Markdown and with code blocks replaced by a short notice; an answer longer
  than about 600 characters is read from its final sentences after a short
  notice, since the end usually holds the questions on how to continue; Esc
  stops the reading. The language follows the response language, then the
  system language. Dictated prompts are saved with the session like typed
  ones; audio is never written to disk.
  - macOS uses Apple speech recognition (on-device when the language supports
    it) and the best installed system voice, after the system permission
    prompts. Capture and playback share one audio engine with system echo
    cancellation, so the microphone stays open and speaking while the
    assistant talks interrupts it. When the current audio output cannot run
    echo cancellation, voice mode starts without it and names the output,
    suggesting a local output or headphones. The `/setup` > Voice mode
    section, which downloads nothing on macOS, chooses the voice that reads
    answers among the system voices installed for the voice mode language
    (name and quality shown; Siri voices are not available to other apps), or
    keeps "Automatic". Choosing a voice, or "Automatic" while an installed
    voice reads the language, opens a submenu: "▶ Listen" reads a short
    sample that says the voice's name (Italian or English) through the system
    output while the menu stays usable, a new sample or leaving the submenu
    stops the one playing, "Use this voice" applies the choice and "Back"
    returns to the list unchanged; the sample uses no microphone and is never
    saved. The choice is saved as `voice.macOSVoiceIdentifier` in
    `settings.json` and survives re-running Telegram setup; a voice that is no
    longer installed, or that reads another language, falls back to the
    automatic voice.
  - Linux runs the sherpa-onnx programs: Parakeet TDT 0.6B v3 speech
    recognition (25 European languages, recognized automatically) and a Piper
    voice, which reads answers in its own language. The microphone is
    off while an answer is read and turns back on when the reading ends or
    Esc stops it. The files (about 580 MB) are downloaded from the new
    `/setup` > Voice mode section, where you choose the voice from those
    available for your language; every file is checked against a pinned
    SHA-256 checksum and stored in `~/.zencode/voice`. Unpacking needs `tar`
    and `bzip2`; playback and capture use ALSA (`libasound.so.2`). The section
    also removes the files. Data management backups skip this directory.
  - Live chat by voice: while voice mode listens, a new live-chat message
    from the coordinator or an agent addressed to you (`→ Operator` or
    `→ All`) is announced aloud, one at a time ("New message from Reviewer,
    2 more waiting. Do you want me to read it?"). Yes reads the whole message
    as plain text, however long, then asks "Do you want to reply?"; a second
    yes is followed by "Tell me your reply." and the next utterance goes to
    the sender with a spoken "Sent.". No moves on to the next message, any
    other utterance closes the question and is handled as usual, and an
    unanswered question lapses after 60 seconds. One phrase sends a live
    message at any time: "message to the coordinator: stop", "message to
    all, take a break", "message to Reviewer: check the diff"; without a text
    voice mode asks "Tell me the message.". The yes/no words and the
    "message to …" phrases are recognised in English, Italian, Spanish,
    French, German and Portuguese whatever the voice language; announcements
    and questions follow the voice language. Announcements wait for an answer
    being read, while an answer that completes during the dialogue is read
    first: a "Do you want me to read it?" question is then asked again, a
    reading or an unanswered "Do you want to reply?" is dropped, and a reply
    or message already asked for is still awaited. Messages replayed after
    `/resume` or a reconnection are never announced. Reading a message aloud
    marks it as read in the dock; a declined or lapsed question leaves it
    unread. Typed input is never intercepted. `Esc`, `/voice pause`,
    `/voice off`, `/new` and `/resume` drop the pending question and the
    queue.
  - Voice mode options: the first items of `/setup` > Voice mode, on
    macOS and Linux alike, choose the send mode and the spoken answer limit.
    The send mode is "After a pause" (default), which goes on to the pause
    that ends an utterance and sends it (2, 3, 5, 8 or 10 seconds; default 5,
    raised from 2.5), or "On a word": you type one word of your own (no
    default, e.g. "vai" or "done"), and an utterance is then sent only when it
    ends with that word, which is removed from the prompt; silence never
    sends, so no pause is asked, a long pause mid-sentence no longer sends
    half a prompt, and everything said before the word is sent together. The
    word alone sends what was dictated so far, the same word mid-sentence is
    ordinary text, a spoken yes/no word is refused as the keyword, and a bare
    yes or no still answers a live-chat question at once without the word.
    The pause and the spoken answer limit (the length past which an answer is
    read from its final sentences only: 300, 600, 1000 or 2000 characters, or
    the whole answer; default 600) are preset lists with the current value
    preselected and the default marked; Back keeps the current value and the
    Voice mode menu comes back. The
    choices are saved with the other settings as `voice.sendMode`,
    `voice.sendKeyword`, `voice.utteranceSilenceSeconds` and
    `voice.maximumSpokenCharacters` (`0` for the whole answer) in
    `settings.json`, survive re-running Telegram setup and apply the next
    time `/voice on` starts; a value that differs from the default is shown
    next to the Voice mode status in the setup menu.
- Telegram: voice notes are transcribed on Linux as well. Telegram setup now
  turns voice-message transcription on with Telegram on every platform, and the
  setup summary shows it. Linux transcribes on the machine with the files of
  `/setup` > Voice mode (any voice) and Parakeet, which recognizes the spoken
  language by itself; the note is first decoded with `opusdec` (package
  `opus-tools`) or, when it is missing, `ffmpeg` into a private temporary WAV
  file that is deleted afterwards. A missing decoder or missing Voice mode
  files are reported in the terminal and in the chat. On Linux settings saved
  before this version, open the Telegram section of `/setup` again (the
  pairing can be kept) to turn transcription on.
- Docs: the new [voice guide](Docs/voice.md) covers voice mode and Telegram
  voice messages on macOS and Linux; the README, the ZenCODE guide, Why
  ZenCODE and the docs index link to it.

### Changed

- Voice: Telegram voice-message transcription and voice mode use the response
  language, else the system language. Telegram setup no longer saves a fixed
  Italian `voice.language`, which overrode the response language; an existing
  value is ignored and removed from `settings.json` on the next save.

### Fixed

- Jira: `jira.search` now finds issues. Free-text queries went to Jira's
  issue-picker suggestions, which only cover issues in the account's own
  history, so searches almost always came back empty and JQL was never
  understood. Free text now runs a full-text JQL search (`text ~ "…"`, most
  recently updated first) through `/rest/api/3/search/jql`, and the new `jql`
  argument sends a JQL expression as is; pass either `query` or `jql`, not
  both. Issue keys and URLs still open the issue directly, and `jira.read` with
  free text uses the same search.
- Xcode: file-change evidence for `XcodeUpdate`, `XcodeWrite`, `XcodeRM` and
  `XcodeMV` now finds files whose project-navigator path does not map directly
  onto the disk, such as local packages nested under `Modules/`. The project
  folder is searched once, with a bounded walk that skips hidden directories,
  packages, `DerivedData` and `node_modules`, and the discovered location is
  reused for later edits. The terminal no longer prints a spurious "Diff
  unavailable: … no on-disk change was found" entry next to the real diff.

## [2.3.6] - 2026-10-22

### Changed

- Git: for the tools that take no file pathspec (`git.status`, `git.log`,
  `git.branch`, `git.remote`, `git.lsFiles`, `git.commit`, `git.push`,
  `git.fetch`, `git.pull`, `git.stash`, `git.switch`) the `path` argument now
  selects the repository directory, as the schema documents, instead of being
  ignored; `workingDirectory` wins when both are given. A missing or
  non-directory `workingDirectory`/`path` fails with a clear error naming the
  argument instead of an opaque process error.
- Git: `git.grep` `maxResults` is now a total cap on matching lines enforced by
  the tool (it was git's per-file `-m`, which also requires git ≥ 2.38, so the
  tool failed on older Linux distributions); context lines and group
  separators do not consume the budget (`git grep -z --column`, git ≥ 2.19).
  `git.lsFiles` `maxResults` counts only file lines and keeps the exit code and
  stderr. Truncated output carries an explicit note. Git never prompts for
  credentials on the terminal (`GIT_TERMINAL_PROMPT=0` unless already set).
- Desktop: `read_clipboard` truncates `clipboard_text` to 100 000 characters
  on a character boundary and reports the omitted count in `note`; `count`
  still reports the full length.
- Jira: the local browser setup page requires a one-time form token and a
  loopback `Origin`/`Host`, binds explicitly to `127.0.0.1`, caps request size,
  and sends `no-store`/`no-referrer` headers, so another website open in the
  browser cannot plant foreign Jira credentials. REST calls have 30 s/120 s
  timeouts and clearer errors for 403, 404 (issue not found), 429 (with
  `Retry-After`) and refused redirects.
- Web: `web.fetch` WebKit rendering now validates subframe navigations too and
  installs a content blocker that refuses every resource load to loopback,
  private, link-local and `.local` destinations; it fails closed, falling back
  to the raw fetch of the main document when the blocker cannot be compiled. It
  uses a non-persistent data store and an overall render deadline. Response
  bodies of `web.fetch`/`web.search` are streamed and cut at the byte limit
  instead of fully downloaded, redirect chains are capped at 10 hops, and a
  blocked redirect reports the policy reason instead of a bare 3xx status.
- Xcode: `XcodeUpdate` snippet normalization no longer inserts a leading `.`
  after ordinary closures (`Task { }`, `withAnimation { }`,
  `DispatchQueue.main.async { }`, `lock.withLock { }`), which could write a
  compile error into the file; only SwiftUI container and modifier chains
  (`VStack { }`, `Button(...) { }`, `.onAppear { }`) are still repaired. A
  listed Xcode tool the compatibility table does not know is forwarded to Xcode
  instead of failing with "Xcode MCP is not available"; unknown names report
  "Unknown Xcode tool".

### Fixed

- Browser: a request the policy had allowed but Chrome refused to continue is
  no longer reported as "Browser blocked a network request". The URL policy
  fails closed on zone-scoped or unparseable IPv6 literals (such as
  `[fe80::1%25en0]`) and on every numeric IPv4 spelling (`0x7f.1`,
  `2130706433`, `127.1`), while hostnames made only of hexadecimal letters
  (`adac.de`) are no longer rejected before DNS. Browser tools fail fast when
  the CDP connection drops instead of waiting the full command timeout per
  command; hostile numeric values in CDP payloads can no longer crash the
  feature process; `browser.pages` returns titles with HTML entities decoded;
  `browser.open` closes its half-initialised page when cancelled during setup.
- Web: hosts whose last label is all-hex but not numeric (`abc.de`) are no
  longer rejected as IPv4 literals, while octal/hex/short/decimal IPv4 forms,
  IPv6 zone IDs, 6to4/NAT64 embedded IPv4 and reserved IPv6 ranges are. Body
  text decoding honours the response or `<meta>` charset and no longer fails on
  truncated UTF-8; `maxBytes` truncation is byte-accurate and never splits a
  character. `web.search` no longer double-decodes result URLs, decodes HTML
  entities deterministically, and no longer leaks a URLSession per call.
- Jira: search queries containing `+` and other reserved characters are sent
  correctly; `jira.read` with a text query that matches nothing says so instead
  of asking to run `jira.search` first; `jira.signOut` no longer fails when
  Jira was never configured; issue "Additional fields" render in a stable order
  and integral numbers are no longer shown in exponent notation; the setup
  server start is bounded (5 s) instead of hanging when the listener never
  becomes ready.
- Git: `git.blame` honours `startLine` or `endLine` given alone and rejects
  non-positive line numbers.
- Swift: option-like values for `configuration`, `target`, `product`, `filter`
  and `executable` are rejected with a clear error instead of reaching
  SwiftPM as options; `swift.run` forwards program arguments verbatim; a missing
  or non-directory package directory fails with a clear error; `swift.test` no
  longer counts XCTest assertion failures as build errors, and diagnostics whose
  path contains "error" or "warning" are parsed correctly; `swift.outline`
  reports correct line numbers for CRLF files.
- Xcode: the `XcodeUpdate` indentation retry also works for standard MCP error
  results, keeps closest matches whose code starts with a digit intact, and
  never re-sends an identical edit; the `XcodeUpdate` diff panel shows the
  `oldString`/`newString` change (it was empty); file-change evidence follows
  symlinked source files and is suppressed for failed edits reported through
  `structuredContent.success`; cancelled or rejected operations are no longer
  misreported as "consent denied"; `tab_id`/`tab_identifier` aliases are
  honoured for `BuildProject`, `GetTestList`, `RunAllTests` and the other
  pass-through tools.
- Figma: the Figma Desktop reachability probe closes its connection on every
  outcome and answers "not running" immediately when the port refuses
  connections.
- Desktop: `open` with a relative `file:` URL resolves against the session
  working directory (like plain relative paths) and rejects authority-only file
  URLs; `type_text` no longer silently truncates grapheme clusters longer than
  20 UTF-16 units (complex emoji sequences); fixed a possible crash in window
  listing when two running-application records share a pid and a non-strict
  display sort in `system_info`.
- macOS: `macos.messages` no longer crashes the feature process on a damaged
  or truncated `attributedBody` row, and a Full Disk Access denial is reported
  as such (with the fix hint) instead of "history not found"; its `read`
  description now states the chronological order of the results. The JXA tools
  pass caller data to `osascript` on stdin instead of a command-line argument
  (no longer visible to other local users via `ps`, no `ARG_MAX` failure on
  long bodies). Dates accept ISO 8601 with an offset and no seconds
  (`2026-10-21T15:00+02:00`) and wall-clock times inside a DST gap.
  `macos.calendar` `update_event` applies `all_day` before `end` (a plain end
  date is inclusive, as in `create_event`), `recurrence_end` as a plain date
  includes that day, and recurrence arguments without `recurrence` are rejected
  on update too; `macos.reminders` validates `alarm_minutes` before modifying
  alarms and reports an alert request on a reminder without a due time;
  `macos.mail` `list` and `macos.photos` `list` treat a plain-date `until` as
  inclusive and reject `until <= since`.
- Installing or updating the optional `macOS` feature (setup → Features →
  "Update installed", or `zen --install-features macOS`) no longer fails
  validation with "Feature must declare at least one tool". The feature now
  discovers its tools from the executable at runtime, so the update completes
  and stops being offered again.
- The `macOS` feature's Mail reply no longer goes out with an empty body: the
  reply content is assigned without being read first, the send is refused if
  Mail did not accept the body, and an unsent reply is closed without saving.

## [2.3.5] - 2026-10-21

### Added

- A new recommended `Organizer` agent profile acts as a personal assistant: it
  uses the `macOS` feature tools (calendar, reminders, contacts, mail, messages,
  notes, photos, permissions), tracks project state with `memory`, and
  delegates project work to other profiles through `sub-agents`. It has no
  direct file or shell access and carries no model binding. It is recommended
  only on macOS and is not included in the default profiles on Linux. Existing
  `agents.json` manifests are not changed; regenerate the recommended profiles
  in setup to add it.
- A new recommended `Promoter` agent profile runs one daily step of a
  long-running promotion strategy for the user's project: it researches with
  the `browser-tools` feature, prepares drafts in the Browser without ever
  publishing them, and keeps the project, channels, strategy, and lessons in
  `memory`, asking the user when any of them is missing. It carries no model
  binding.
- Delegated sub-agents can ask the coordinator a question and wait for the
  answer: `agent.message` accepts `awaitReply` (sub-agents only, also in a
  standby turn) and `replyTimeoutSeconds` (default 600, range 1-900), keeping
  the call and the task attempt open until a live reply arrives. `agent.wait`
  now returns early when chat messages are waiting for the caller.
- Browser: new `browser.login` tool opens the Browser profile in a normal,
  visible Chrome window with no remote debugging and no injected scripts, so
  the user can sign in manually to sites that block automated browsers
  (Google, X, ...). A running automated instance is closed first; once the
  user quits the login window, the next Browser tool reuses the saved session.
  While the login window is open, Browser tools report that the profile is
  busy instead of timing out. `browser.login` is refused when
  `ZENCODE_BROWSER_HEADLESS` is set.

### Changed

- The "Use OpenRouter embeddings" choice in the "Memory embeddings" setup
  section now opens a model submenu instead of always configuring
  `qwen/qwen3-embedding-8b`. It lists every embedding model in OpenRouter's
  public catalog (including OpenAI `text-embedding-3-small`,
  `text-embedding-3-large`, and `text-embedding-ada-002`), each with its price
  per million input tokens and input limit, and preselects the current model.
  The catalog is loaded without an API key; when it is unreachable, setup
  shows a built-in list instead. Entries embedded with a different model fall
  back to lexical retrieval after a model change.
- The shared chat is now the standard coordination channel between the
  coordinator and delegated agents. A new Collaboration policy in the
  coordinator prompt asks it to answer sub-agent questions immediately, steer
  work in progress, forward relevant information between parallel agents, and
  query standby agents; sub-agents stop and ask instead of proceeding on
  assumptions, without sending progress reports. `/goal`, `/plan`, and
  `/review` follow the same policy, and prompts no longer discourage
  `agent.message`: only new implementation work after a closed attempt still
  requires `tasks.retry` and a new `agent.create` item with `taskID`.
- Memory retrieval with an embedding endpoint: semantic hits are now gated per
  prompt (a hit must exceed the median cosine of the prompt's similarity
  distribution by 2.5 robust standard deviations, on top of the 0.4 floor, with
  at least 8 vectors), and the lexical and semantic rankings are merged by
  max-normalised score fusion instead of reciprocal-rank fusion. Measured on a
  real 197-entry graph with 14 Italian/English queries: MRR 0.86 → 1.00,
  recall@5 0.65 → 0.74, no query left without a relevant entry in the top-5,
  and an exact keyword hit is no longer displaced by a noisy semantic list.
  Without an endpoint nothing changes.
- The default semantic recall bound (`ZENCODE_MEMORY_RECALL_SEMANTIC_TIMEOUT_MS`)
  is now 6000 ms instead of 1500 ms: measured against OpenRouter, the embedding
  request takes 0.5–2 s at the median with multi-second tails, so the shorter
  bound still dropped a third to a half of the recalls onto the lexical
  fallback. An explicit value keeps overriding it.
- The "Memory embeddings" setup now discloses that, with an embedding endpoint
  configured, the full text of every prompt and of every memory entry written
  or updated is sent to that endpoint.
- Browser: the automated Chrome instance looks more like an ordinary browser.
  Sync is no longer disabled and, on macOS, Chrome uses the real Keychain
  instead of a mock keychain and a basic password store (Linux keeps
  `--password-store=basic`). Cookies saved in the Browser profile with the old
  mock keychain can no longer be decrypted, so existing logins in that profile
  must be done once more.
- Browser: `browser.open` and `browser.goto` no longer inject the console
  capture script into every page. `browser.console` installs it on its first
  call for the current document, so messages logged before that call are not
  recorded.

- DS4 setup now selects one or more GGUF files from the DS4 folder (all regular
  `.gguf` files, with the already configured ones preselected), each becoming a
  model of the DS4 provider with its own launch parameters: backend (chosen with
  a menu), context window, SSD streaming, MTP and power are asked for each
  selected model, defaulting to that model's saved values, and the API model
  id of a GGUF outside the catalog is inferred from its file name. The hardware
  probe, the compatibility advisor and the confirmation prompt were removed, and
  the DS4 model catalog was reduced to what setup still uses. A model's own DS4
  runtime now takes precedence over the provider's, so each DS4 model keeps its
  own GGUF and launch parameters after settings are saved.

### Fixed

- DS4 setup now recognizes the GGUF that `download_model.sh ds41f-q2`
  currently downloads (`DeepSeek-V4.1-Flash-1017-IQ2_XXS-Q2_K-imatrix.gguf`)
  and lists it as `DeepSeek V4.1 Flash Q2` instead of the raw file name. The
  earlier `DeepSeek-V4.1-Flash-Q2.gguf` name is still recognized, and models
  already configured keep their id and title.
- Xcode tools that change files (`XcodeUpdate`, `XcodeWrite`, `XcodeRM`,
  `XcodeMV`) now report their edits. The changes appear as diffs in ACP clients
  and in the terminal, as local file tools already did. Before this fix the
  edit happened but no diff was recorded.
  The `xcode-tools` feature reads the affected files from the local disk before
  and after each call, with no extra Xcode tool calls. It finds them through the
  session's working directory and the Xcode window's project folder. When no
  change is found on disk, the path is still shown, but without a diff.
  Reinstall the `xcode-tools` feature to get the fix.
- Optional feature packages now declare their ZenCODE dependency as
  `.package(name: "ZenCODE", path: …)` after the `// zencode:package-path`
  marker, the form `feature.promote` already wrote. Installing an optional
  feature previously rejected that form, so the bundled `macOS` feature failed
  the catalog parity check and could not be installed; packages scaffolded by
  Builder or installed from a checkout whose directory is not named `ZenCODE`
  also failed to resolve their `ZenCODE` products. Installation still accepts
  the legacy unnamed form and normalizes it.

- Adding or reconfiguring a model of the DS4 provider from "Providers & models"
  no longer crashes setup with `Unable to load /models`: DS4 is not running
  during setup, so `/models` is never requested for it.

## [2.3.4] - 2026-10-20

### Added

- Memory tools: `memory.get` (read-only) returns one journal entry by id,
  archived or not; `memory.restore` (mutating) reactivates an archived entry.
  `memory.read` pages the journal with `offset` and reports `hasMore`; both
  `memory.read` and `memory.search` accept `tags` (all required) and
  `category` filters (`MemoryEntryFilter` on `MemoryService`). `memory.write`
  reports up to three active entries that lexically overlap the new one
  (`similar`, BM25 relative to the entry itself, at 0.5 or above) so the
  model can consolidate with `memory.update` instead of keeping two notes on
  one fact; the write itself is never blocked. Read-only profiles gain
  `memory.get` and never `memory.restore`.
- `memory.write` also reports existing tags related to any tag the new entry
  introduced (`tagHints`, e.g. `linux-validation` → `linux`, `validation`),
  so the tag vocabulary converges instead of growing single-use tags.
- Browser: `browser.act` gains a `scroll` action that moves the page, or the
  scroll container of `ref`, by `direction` (`up`/`down`/`left`/`right`) and
  `amount` (CSS pixels, about one viewport by default). It uses a real
  mouse-wheel event, falls back to a programmatic scroll when the wheel had no
  effect, and reports the new position, `moved`, and `reachedEnd`.
- Browser: `press` accepts modifier combinations such as `Control+A`,
  `Meta+Enter`, `Shift+Tab`, or `Control+Shift+ArrowLeft`; letters and digits
  are accepted only with a Control, Meta, or Alt modifier. macOS editing
  shortcuts (Cmd+A/C/X/V/Z, Cmd+Shift+Z) carry their editor command so they
  take effect.
- Desktop: new `zoom` action for `desktop.run` captures a region (`x`, `y`,
  `width`, `height` in desktop points) at the display's native resolution,
  downscaled only when its long edge exceeds 2000 px, and reports the same
  coordinate mapping as screenshots (for example 0.5 points per pixel on a
  Retina display).

### Changed

- Lexical memory retrieval tokenizes with `MemoryTokenizer`: camel-case
  identifiers yield the whole token and their segments
  (`AgentCoreSessionRunner` → `agent core session runner`), and a light
  English/Italian suffix stemmer unifies inflections (`tests`/`testing`,
  `validated`/`validation`/`validazione`/`validata`, `memory`/`memoria`,
  `stabilize`/`stabilizzati`). Applied at retrieval time to stored text and
  queries alike; nothing is persisted. On the reference journal an inflected
  query such as "flaky test stabilize diagnostics" now ranks the matching
  Italian entry first instead of outside the top five, and the top score
  separates more clearly from the runner-up on most queries.
- `memory.update` always stamps `Updated` with the time of the update, also
  replacing a stale `Updated` line copied over from the previous content; an
  entry's title now skips `Timestamp`/`Updated` lines when there is no
  `Summary`.
- ACP: the thinking-level config option now uses the standard
  `thought_level` category instead of `model`, so clients can tell it apart
  from the model selector. After a model change through
  `_zencode/session/set_model` the agent sends a `config_option_update` with
  the refreshed options, including the thinking levels of the new model.
- Internal source tree of `ZenCODECore` reorganized: the redundant `ZenCODE/`
  level was removed, `ZenCODETUI` became `TUI`, `Shared/` and `Clients/` were
  absorbed into `Models/` and `Support/`, and large flat folders were split
  into subfolders. No public API, module, wire, or persistence change.
- Every `ZenCODECore` source file over 900 lines was deduplicated and split
  into cohesive `Type+Topic.swift` extensions; no source file in the target
  now exceeds 900 lines. Behavior, wire formats, and persisted formats are
  unchanged.
- The same cleanup was applied to `ToolCore`, `FeatureKit`,
  `LocalToolsSupport`, `FeatureMCPBridgeKit`, and the optional feature
  packages under `Sources/Features`: their sources are grouped into
  responsibility-based subfolders, the large files are deduplicated and split,
  and no source file exceeds 800 lines. Public APIs, tool names, schemas,
  `--list-tools` output, and manifests are unchanged.
- Memory graph version 3 stores each entry's `embedding` as a base64 string of
  little-endian IEEE-754 binary32 components instead of a JSON number array.
  The encoding is lossless. Versions 1 and 2 still load unchanged; the file is
  rewritten in v3 only by the first mutation. Earlier builds reject a v3 graph
  with `unsupportedGraphVersion(3)` and leave it byte-identical. On the
  reference graph (239 entries, 4096 dimensions) the file shrinks from about
  21 MB to about 6 MB, and encoding drops from about 280 ms to about 11 ms per
  save.
- Automatic memory recall has a separate semantic bound,
  `ZENCODE_MEMORY_RECALL_SEMANTIC_TIMEOUT_MS` (default 1500 ms, clamped to
  [10, 10000]), used when an embedding endpoint is configured.
  `ZENCODE_MEMORY_RECALL_TIMEOUT_MS` (default 150 ms) remains the local bound;
  if it is set explicitly and the semantic variable is not, it governs both
  paths. Effect: the semantic request is no longer cancelled systematically at
  150 ms, while the BM25 fallback remains the upper limit of the wait.
- `memory.search` honours its `limit` (1–50, default 8): every retrieval stage
  is widened to the requested size and the ranked candidates — direct hits plus
  graph neighbours — are returned up to that limit, instead of the recall
  selector's thresholded subset, which capped results at 8 and dropped matches
  scoring below half of the top hit. Archived entries requested with
  `includeArchived` are ranked with the same BM25 scoring as active ones rather
  than by substring coverage; half of the limit stays reserved for them.
- Memory retrieval scores use a new age policy (`MemoryAgePolicy`): age is
  measured from the last content change (`max(createdAt, updatedAt)`) instead
  of creation, the half-life of facts rises from 30 to 120 days (entities 60 →
  120, custom 45 → 120; preferences 90 and corrections 365 unchanged), and the
  discount never falls below 0.2. The discount is applied to each ranking
  before reciprocal-rank fusion and to graph neighbours after the cascade,
  instead of to the fused scores, which are near-flat and were effectively
  sorted by age. Recall maintenance no longer touches `updatedAt` when it boosts
  a selected entry and no longer decays rejected candidates
  (`decayRejectedBy` defaults to 0). On the reference journal the median age of
  recalled entries moves from 5 to about 26 days and relevant entries older
  than 60 days become retrievable again.
- Automatic memory recall now reports its degradations: pausing a session
  after three consecutive unusable attempts emits one visible warning line,
  and a lexical fallback injected because the semantic request missed its
  bound emits one visible warning per session (every occurrence is logged at
  debug level), on the same channels as the embedding-failure diagnostics.
  The memory-tool prompt explains that a missing `<project-memory>` block
  means either nothing relevant or recall unavailable, and asks the model to
  call `memory.search` before concluding that no prior context exists.
- The recalled `<project-memory>` block now carries each entry's id on its
  first line (`- [id: <UUID>] …`, with the remaining lines indented), so the
  model can update or archive what it was shown without a lookup first, and
  the per-turn budget truncates on entry boundaries instead of line
  boundaries: a multi-line journal entry is never cut between its `Summary`,
  `State` and `Next`, and the notice reports how many entries were omitted.
  Visible memory diagnostics are no longer written to the raw stderr under
  the test harness when nothing captures them.
- Desktop: screenshots are delivered at point scale, so one image pixel is one
  desktop point, and the artifact reports `desktop_bounds` and
  `points_per_pixel` to turn image pixels into click coordinates; a 5K display
  is now captured at 2560x1440 px instead of 5120x2880. Window screenshots
  leave out the shadow by default (`include_shadow: true` keeps it, without an
  exact mapping), and display screenshots capture the bounds of the
  `system_info` display with the same `display_index`. A region or zoom that
  extends beyond the displays is captured as its visible part, which
  `desktop_bounds` reports.
- Desktop: `desktop.run` actions that can run code or end processes now ask
  for operator approval through the same flow as `local.exec` and the
  destructive tools (terminal Run once / Always for this session / Cancel,
  ACP, Telegram, delegated sub-agents, fail-closed when headless, skipped in
  full access): `open` of anything but a plain http/https URL (files, `file:`
  URLs, other schemes, or an app given by path), `launch_app` and
  `activate_app` from an app path, and every `terminate_app`. The prompt shows
  the equivalent command, such as `open /path/run.command` or
  `terminate_app --force --pid 4242 # loginwindow`.
- Desktop: `terminate_app` accepts only an exact, case-insensitive app name or
  bundle id, waits for the app to quit (`timeout`, default 5 s; 0 checks
  once), and reports an error when it is still running, for example while it
  asks to save changes.
- Desktop: `press_key` resolves a single character on the current keyboard
  layout, adding Shift or Option when the layout needs them, instead of the US
  key position; named keys are unchanged.

### Fixed

- Desktop: `type_text` now reaches the Terminal and other apps that read key
  codes. It presses the real keys of the current keyboard layout (with Shift
  or Option when needed, skipping dead keys), turns line breaks into Return
  and tabs into Tab, and falls back to a Unicode event only for characters the
  layout cannot type. Text containing a line break submits the line, so it
  now goes through the same consent gate as `local.exec`: the same command
  analysis, safe-command exemptions, and shared "Always" approvals.
- Browser: `browser.act` fill now works in rich-text editors such as
  social-media composers (Draft.js, Lexical, ProseMirror, Quill). It resolves
  the editable host from a descendant or wrapper node, replaces the existing
  text with trusted typed input (`Input.insertText`, line breaks as
  Shift+Enter) instead of assigning `textContent`, reads the text back, and
  falls back to the editor's `insertText` command. When the editor still does
  not keep the text, the action fails explicitly instead of reporting success.
  Text inputs and textareas are typed as well, with the native value setter
  as fallback; the result reports `fill.method` and `fill.verified`.
- Browser: refs from an `interactiveOnly` snapshot of a large page (for
  example a long feed) no longer fail with "no longer available". Ref
  resolution used a full snapshot truncated to the output budget; it now
  searches the complete accessibility tree.
- Browser: `click` and `double_click` check what receives input at the click
  point. A target covered by an overlay, cookie banner, or modal is centered
  and checked again, then fails with an error naming the covering element
  instead of silently clicking it. `press Enter` and `press Space` now carry
  their text, so Enter submits a form and Space toggles a control.
- `JSONMemoryPersistence` caches the last decoded graph keyed by the file
  identity (device, inode, size, mtime in nanoseconds). `memory.read`,
  `memory.search`, automatic recall, and the lexical fallback no longer decode
  an unchanged graph file again. Automatic recall on workspaces with large
  graphs never completed within its 150 ms deadline, because the JSON decode
  alone took about 175 ms, and the session was auto-suspended; it now completes.
- Desktop: `system_info` reports the physical pixel size of Retina displays
  (4096x2304 instead of 2048x1152 for a 2048x1152-point display).
- Desktop: `scroll` scrolls at `x`/`y` when they are given instead of at the
  current pointer position.
- Desktop: `close_window`, `minimize_window`, and `set_fullscreen` wait for the
  resulting window state and fail when it is not reached; `close_window`
  reports a sheet that asks to save changes.
- Desktop: `activate_app` and `focus_window` fall back to the Accessibility
  frontmost attribute when macOS ignores cooperative activation from a
  background process.
- Desktop: permission errors name the app that launched zen (for example
  Terminal), which is the app macOS asks to authorize, instead of ZenCODE.
- Desktop: `open` treats `file:` URLs as file paths with the same existence
  check, and runs `/usr/bin/open` from `/` so that a URL-looking target can
  never resolve to a file in the workspace.

## [2.3.3] - 2026-10-18

### Changed

- The coordinator now treats configured model bindings as a cost ladder when
  choosing between direct work and delegation: when a compatible profile offers
  a binding cheaper than the main session model that still meets a task's
  complexity, the task is delegated to the cheapest sufficient binding even if
  direct execution would be faster; only complexity-1 work with its context
  already in hand stays direct. Without bindings the previous
  direct-unless-parallelism logic is unchanged. Applies to the task workflow
  policy, the delegation roster, and the `/goal` prompt. See
  `Docs/bindings.md`.
- Live file artifacts in the terminal chat now show only the changed lines
  with three lines of surrounding context, as unified-diff hunks, instead of
  one hunk covering the whole file. `/artifacts` still shows the whole file
  when complete before/after snapshots are available.
- Telegram polling now backs off exponentially with jitter (3 s to 60 s) on
  transient `getUpdates` failures, honours `retry_after` on HTTP 429, and
  retries every 60 s on HTTP 401/403 (invalid token) and 409 (another poller)
  instead of retrying every 3 s forever. The last polling failure is shown in
  the Telegram control state's `lastError` (without the bot token) and cleared
  by the next successful poll.
- The `jira-tools` optional feature now works on Linux. Without a Keychain,
  the API token is stored in a `0600` file under
  `~/.zencode/jira/credentials/`, and the initial configuration is taken from
  `ZENCODE_JIRA_SITE_URL`, `ZENCODE_JIRA_EMAIL` and `ZENCODE_JIRA_API_TOKEN`
  in the environment of `zen` (validated against Jira before being saved;
  a clear error lists any missing variable). macOS keeps the Keychain store
  and the browser setup form. Previously every Jira call failed on Linux
  with "credential storage is only available on macOS".
- The CI and release whitespace gate now runs `git diff --check` against the
  empty tree, so it covers every tracked file instead of the always-clean
  checkout worktree; the pre-existing trailing-whitespace and
  blank-line-at-EOF violations were cleaned up.
- Removed the orphaned `Docs/zenvoice-bridge.md`, left behind by the ZenVOICE
  removal.

### Removed

- The Telegram `/report` command (and its `report`, `log`, `report file`
  aliases) has been removed from the bot menu, `/help` and the command parser.
  It looked up the newest `.log`/`.txt`/`.md`/`.json` file under the support
  and temporary directories, but the outbound artifact policy only accepts
  files in the private staging directory, so it effectively always answered
  "no exportable report or log file was found". `/diff` is unchanged.

### Security

- Every Telegram diagnostic (start-up, command menu, sends, attachments,
  voice downloads, shared-chat relay) now removes the bot token
  (`bot<id>:<secret>`) from error text and bounds it to 512 characters before
  it reaches `lastError`, the terminal or the linked chat. Previously only the
  long-poll error was redacted, and an HTTP error body (for example a proxy
  HTML page echoing the request URL) was shown in full.
- GitTools now validates every model-provided positional argument (remotes,
  branches, refspecs, revisions, stash references, grep patterns): values
  starting with `-` are rejected so they cannot be parsed as git options (for
  example `--force` as a push remote, `--upload-pack=<cmd>` as a fetch remote,
  or `--open-files-in-pager=<cmd>` as a grep pattern), forced `+refspec`
  pushes are refused, `ext::`/`fd::` remote helpers are refused, and `git grep`
  passes the pattern with `-e`. The package is split into the `GitToolsFeature`
  library, the thin `git-tools-feature` executable and a new test target; the
  executable name and `--list-tools` output are unchanged.
- The ChatGPT Subscription OAuth callback server now listens only on loopback
  (`127.0.0.1` and `::1`, port 1455) instead of every interface, and answers
  malformed or mismatched-`state` requests with HTTP 400 while continuing to
  wait for the real callback instead of aborting the sign-in.

### Fixed

- On Linux, leaving raw mode no longer risks keeping SIGINT, SIGTERM and SIGHUP
  swallowed after the TUI exits. libdispatch installs its own handler for a
  signal source asynchronously and never removes it, so restoring the previous
  disposition before cancelling the source could be overwritten by a late
  registration. The sources are now cancelled first and the previous
  dispositions restored once libdispatch has finished with them; this also
  fixes the intermittent `TerminalSignalRestoration` CI failure on Linux.
- On Telegram, plain-word command aliases (`status`, `diff`, `help`,
  `changes`, `undo`, `annulla`, `modifiche`, `stato`) no longer swallow an
  answer the session is explicitly waiting for: while `/plan approve` waits for
  its Goal, a Planner question is open or a `/goal` workflow waits for the
  user, the word is delivered as the answer, and quoting a live-message card
  and replying `diff` answers its sender. Slash forms (`/diff`, `/status`, ...)
  keep their command meaning, matching the TUI where these words are never
  commands.
- Messages produced while handling a Telegram `/plan approve` Goal reply, a
  Planner answer or a `/goal` continuation (for example "no completed plan is
  available to approve" or a task-graph error) are now sent to the Telegram
  chat too, instead of appearing only in the TUI.
- The TUI now reports, once, when Telegram polling hits a persistent failure
  (HTTP 401/403 invalid token or 409 another poller/webhook) and stops
  receiving messages, and reports again when polling recovers. Previously the
  error was visible only through `/telegram status`.
- The Telegram `/help` text no longer mentions the TUI-only `/telegram`
  command.
- Telegram `/help` now lists `/chat` and `/undo` too. The command list is
  derived from the same registry used for the published Telegram command menu,
  so help and menu can no longer drift apart.
- Telegram slash commands that do not exist on Telegram (for example `/tasks`,
  `/models` or a typo) are answered with "unknown command" and the list of
  available commands instead of being sent to the model as a prompt, matching
  the TUI. Remote commands are recognised by their first word, so
  `/status foo` or `/changes diff` answer that the command does not accept
  arguments instead of becoming a prompt.
- While a response is being generated, Telegram now also answers `/help` and
  `/changes` immediately (previously only `/status`, `/chat` and permission
  replies), instead of the busy message.
- Telegram `/help` and the argument request for a bare `/plan` list the `/plan`
  subcommands (`save`, `load`, `list`, `delete`, `status`, `approve`, `clear`).
- `/plan` and `/review` messages that reach Telegram now say the sub-agents
  tool group is enabled "from the ZenCODE TUI with /tools".
- `@botname` suffixes are stripped by one shared normalizer before every
  Telegram command check, so `/plan@` behaves like `/plan` everywhere.
- `/diff` on Telegram no longer fails with "outside the allowed directories"
  when the temporary directory is reached through a symlink (for example a
  `/private/var` `TMPDIR` on macOS or a symlinked home): the staging-directory
  check compares resolved real paths and rejects only symlinks inside the
  staging directory. Exportable files are now restricted to `.diff`, the only
  file Telegram can send, and the staged excerpt is removed by a single owner.
- `/telegram status` reports polling, command-menu and last send errors on
  separate lines, a successful send no longer replaces or clears the other two,
  and `/telegram off` clears them. A rapid `/telegram off` then `/telegram on`
  now waits for the previous long poll to end, so the new poller cannot hit
  HTTP 409 and wait a minute. Poll-status notifications no longer block the
  poll loop.
- The `tasks.update` tool schema no longer declares a root-level `anyOf`, which
  Anthropic-compatible providers reject with HTTP 400 `invalid_request_error`.
  Root-task and `/goal` workflow modes remain validated at execution time.
- Anthropic Subscription requests now announce Claude Code `2.1.302` instead of
  `2.1.201`, so current models such as `claude-opus-5-5` no longer fail with
  HTTP 400 requiring Claude Code `2.1.280` or newer.
- Anthropic Subscription adaptive-thinking requests now send
  `thinking.display: "summarized"`. Current Claude models default to
  `"omitted"`, so the selected thinking level ran but its text arrived empty
  and thinking looked disabled.
- Anthropic Subscription setup offers the `off` thinking level only for models
  whose catalog declares `thinking.types.disabled` support. Models such as
  Claude Opus 5.5 reject `thinking: {type: "disabled"}` with HTTP 400. Re-run the
  model setup to refresh already configured models.
- Setup's agent model bindings table is now drawn inside the "Agent model
  bindings" menu frame instead of being printed before it, so it stays visible
  without scrolling back past the menu's blank screen.
- Live file artifacts no longer show the same file twice after one tool
  completes, as happened for edits to files above 64 KiB. When the workspace
  checkpoint reports a file also covered by the tool's own evidence, only the
  checkpoint is shown, even if their diffs differ; artifact history and undo
  baselines are unchanged.
- Live file artifacts are separated from the completed tool line above them by
  a single blank line instead of two.
- Backup export/import (`SupportDirectoryArchive`) no longer deadlocks on
  archive members larger than the pipe buffer (about 64 KiB) or on long
  listings: tar's stderr is drained independently of stdout, and members are
  streamed straight to disk with an incremental SHA-256 and per-chunk size
  limits instead of being buffered in memory.
- When the terminal chat is killed by SIGINT (Ctrl-C), SIGTERM or SIGHUP while
  raw mode is active, ZenCODE now restores the terminal first (kitty keyboard
  protocol, bracketed paste, scroll region, autowrap, SGR, cursor visibility
  and the original termios) and then terminates with the original signal, so
  the shell no longer inherits a broken terminal. Ctrl-C keeps closing `zen`.
- Anthropic Subscription reloads its credentials at every tool round and, on
  HTTP 401/403, refreshes the access token and retries that round once, so
  agentic turns longer than the token's remaining lifetime no longer fail
  unrecoverably. A second rejection after the refresh is surfaced with a
  sign-in hint.
- `AgentCoreBackend.closeSession` now also drops the session's tool providers,
  as `clearSession` already did, so providers of closed sessions are no longer
  kept in memory and re-applied to rebuilt backends.

## [2.3.2] - 2026-10-16

### Changed

- Prompt/status and docked Chat frames now reach the final terminal column while
  preserving their left and internal padding. Authorization cards retain the same
  aligned edge; panel redraws keep autowrap disabled without widening transcript
  or artifact output.
- Dimmed the startup logo with ANSI SGR 2, preserving its orange color and leaving
  the startup summary text unchanged.
- Dimmed the prompt/status bar frame and their divider with ANSI SGR 2, preserving
  the orange color and leaving text, menus, and Summary headings unchanged.

### Fixed

- Live file artifacts now omit an unavailable-diff fallback when the same tool
  completion recovers a valid textual diff for that file, without hiding genuine
  fallbacks or changing final artifact history and undo baselines.
- Small local edits to large UTF-8 files now retain compact, operation-captured
  diffs with context instead of discarding all evidence above 64 KiB. Retained
  output stays byte-bounded, with explicit fallback for oversized or costly
  diffs and no misleading zero counts when evidence is unavailable. Compact
  patches remain transient; ACP presents them using existing text content.
- File artifacts from shell, Git, and external tools are now reconciled after
  each tool completes, including delegated calls, instead of accumulating at
  turn end. Already displayed file states are not repeated during final
  reconciliation. Assistant messages are held until their next tool boundary
  or turn completion so the final answer follows all artifacts and precedes Summary.
- Prompt turn separators still reserve the terminal's rightmost column, avoiding
  right-edge autowrap in transcript output, including after terminal resizes.

## [2.3.1] - 2026-10-16

### Changed

- Organised command coordination, setup, and Telegram into responsibility-based
  subtrees. Split the largest sub-agent and render-coordinator test suites into
  focused files and shared fixtures, removing repeated setup and projections
  without dropping test cases. Command handling now shares plan preparation and
  status selection; public symbols, prompt text, wire and persisted formats,
  and existing test names remain unchanged.

### Fixed

- Prompt borders now explicitly disable inherited bold, matching the shared-chat
  border weight while preserving their orange color.
- Restored ZenVoice's missing audio and Realtime sources, shared Xcode scheme,
  and entitlements, including the source references required to build the app
  and its offline tests.
- Managed feature processes no longer lose stdout or stderr when a short-lived
  child writes and exits between an empty pipe read and the exit-state check.
- Fixed the voice bridge's two stale authentication-service references that
  prevented the root package from compiling.
- MCP connections now identify the client as `ZenCODE` instead of
  `Feature MCP client`, including Xcode's Agent Activity panel.
- Shared-chat timestamp rendering tests now isolate terminal output, preventing
  test panels containing `draft` and `historical message` from appearing in the
  active terminal while tests run.
- Stabilised cursor-report diagnostics and ChatGPT HTTP fallback tests by
  allowing the asynchronous key handoff and waiting for complete HTTP requests
  and response flushes before the test server closes connections.

## [2.3.0] - 2026-10-14

### Added

- Terminal shared-chat messages now show their local send time as `HH:mm:ss`
  beside the sender in the `Chat` reader, preserving the original timestamp
  across reader refreshes.
- File artifacts now appear automatically in chat when root or delegated tools
  complete, using the same Markdown layout and source formatting as `/artifacts`.
  Turn numbers are reserved at the first live or final artifact and remain stable;
  reverted turns leave gaps in the net-final `/artifacts` history. Final worktree
  reconciliation adds only evidence not already shown in its final state,
  including later shell/Git/MCP edits to a path previously shown live.
- `/artifacts` now shows the complete in-memory file-artifact history for the
  active session, grouped by turn, with shared text/patch evidence and explicit
  binary or uncertain-evidence fallbacks. The history is presentation-only and
  is cleared when a session is created, loaded/restored, or rebuilt by setup.

### Changed

- `/goal` now works until completion or a genuine blocker, using direct execution
  or delegation when useful. Its persistent task DAG, original objective,
  structured pause/resume, and automatic continuation remain intact. Sub-agent
  tools are no longer required to start, resume, or discover `/goal`; delegated
  attempts still require independent validation and retry through a new attempt.
  Tool grants, schema-1 task checkpoints, and v4 saved sessions are unchanged.
- macOS CI, release gates, and standalone feature jobs now use the explicitly
  accepted arm64 `xcode-27` preview runner with Xcode 27 and Swift 6.4. The macOS
  SwiftPM cache is isolated from the previous image; Linux jobs are unchanged.
  Hosted gate success remains required before treating macOS builds as validated.
- Sub-agent thinking now uses the main thinking Markdown formatting, including
  muted accents and structured blocks. Both thinking views omit bold styling;
  normal responses, the stable thinking title, and in-place layout limits remain
  unchanged.
- Raised the Swift tools and installer minimum to 6.4, aligning standalone
  feature packages, generated feature scaffolds, and contributor documentation.
  Linux CI and release jobs now target the published `swift:6.4-noble` image on
  both supported architectures. The Raspberry Pi container recipe explicitly
  installs the 6.4 toolchain series without upgrading existing machines.
  The macOS runner migration remained pending in this release;
  see `Docs/release.md` for the current runner selection and validation limits.
- `/changes diff` and `/changes --diff` now keep the existing `Summary` above
  the same file metadata and numbered, syntax-highlighted diff renderer used by
  `/artifacts`, replacing the legacy patch renderer. `/changes` still selects
  only the latest change set without mutating or renumbering artifact history.
- Removed confirmed unused internal helpers, orphaned test fixtures, redundant
  imports and no-op MCP logging work across the runtime, TUI and optional features,
  preserving public APIs, wire and persisted formats, and transport lifecycle behavior.
- Automatic file artifacts in chat now start with the file metadata, without the
  `Artifacts` banner or `Turn N — M file(s)` heading, including final reconciliation.
  `/artifacts` keeps its banner and turn grouping; diff evidence, source line
  numbers, syntax highlighting and backgrounds remain unchanged.
- Dark-theme diff backgrounds now use muted forest green (`#1E3024`) and
  burgundy (`#372023`); light-theme backgrounds remain unchanged.
- Live file artifacts and `/artifacts` now show one unified `+`/`-` diff instead
  of separate Before/After files. Added and removed rows use full-width green
  and red backgrounds while retaining source-language syntax highlighting;
  wrapped rows, padding and syntax resets preserve the background without
  leaking into following output. Non-color output keeps readable diff markers.
- Terminal prompt history now retains every non-empty submission, including slash
  commands and consecutive repeats, for the entire `zen` process without the
  previous 200-entry limit. It survives `/new`, conversation loading and `/setup`
  in memory only, and starts empty on the next launch.
- Removed unused internal terminal rendering and input helpers left behind by
  the compositor integration, without changing public APIs or terminal behavior.
- `/plan approve` now asks for a descriptive Goal before activating implementation. The reply is consumed as transient control input, propagated to the active and saved plan, and shown by `/plan list` across TUI, Telegram, and ACP flows.
- TUI and ACP clear pending plan-approval state at session restore boundaries and roll back graph changes when approval persistence fails.
- TUI and ACP now share file-change normalization, deduplication, ordering,
  evidence limits, and fallback semantics through a backend-neutral mapper.
  Normal tool blocks remain compact; detailed source evidence is published live
  and remains available on demand through `/artifacts`.
- `/artifacts` now renders file names prominently and formats source evidence in fenced code blocks with syntax highlighting selected from each file extension; unknown extensions remain neutral.
- Existing `Summary`, `/changes` selection semantics, `/undo`, saved snapshots,
  checkpoints, transcripts, and ACP wire formats remain unchanged.

### Fixed

- Feature catalog generation now preserves the committed Swift catalog's author
  header, preventing CI `--check` failures caused by the header mismatch.
- `/goal` no longer closes its graph when the last currently defined task finishes.
  Open workflows remain extensible, pausable, and recoverable from checkpoints,
  including after analysis-only work. After verifying the whole objective, the
  root coordinator explicitly finalizes through `tasks.update` with workflow
  state `completed`, the graph ID, and its current revision; unfinished or
  unvalidated tasks prevent closure. Manual/plan auto-completion and previously
  terminal graphs are unchanged. Schema-1 and v4 readers retain legacy support;
  older binaries cannot read the new workflow state in finalized saved snapshots.
- The bundled Xcode feature adoption/build test is now compiled only on macOS,
  avoiding an unsupported `xcode-tools-feature` build during Linux test runs.
- Feature process pipe draining no longer drops final stdout/stderr bytes when
  a child writes and exits just after an empty non-blocking read.
- Swift Testing runners that explicitly select `--testing-library swift-testing`
  now use the test support-directory sandbox even without an `.xctest` path.
  Existing harness signals, explicit override precedence, and the production
  default `~/.zencode` remain unchanged.

- The `Authorization` card now fills the same safe width as the prompt box below,
  aligning their right borders even for short commands. Both leave the final
  terminal column unused, while long commands and narrow-terminal content keep
  their existing width-aware wrapping.
- Parallel test runs now isolate ACP checkpoint storage and plan-language settings,
  prepare the memory fallback before measuring its deadline, and keep blocking
  terminal fixtures off the cooperative executor. CPR fixtures count delivered
  bytes and await input release; legacy-memory compatibility tests no longer
  starve unrelated callbacks. Runtime behavior and production timeouts are unchanged.
- Newly recorded delegated file artifacts now clear a still-owned live Sub-Agents
  overview before inserting permanent output, so the completed tool row replaces
  its pending presentation. Root artifacts and history rendering are unchanged;
  lost ownership or unsafe geometry retains the append-only fallback.
- File-artifact metadata now colors `+n` counts green and `-n` counts red in both
  complete and streamed terminal rendering, without recoloring ordinary prose
  or changing plain Markdown and wire formats.
- Artifact diff source-line numbers and wrapped continuation gutters now use
  neutral gray, preserving source syntax colors, diff backgrounds and numbering.
- Terminal authorization now uses a dedicated single-key dialog presentation
  instead of the menu renderer, preserving the original Authorization card
  without a second border. Dialogs share the primary-screen stack and lifecycle,
  use the full available width, and retain trailing consent actions on short
  terminals without covering prompt/status; menu and text-input framing and
  run-once/always/cancel behavior are unchanged.
- Live file artifacts and `/artifacts` again show a single source-line-number
  column: removals use the old position, additions and context use the new one.
  Hunk offsets are preserved, metadata and wrapped continuations stay unnumbered,
  and plain output retains the same numbers and `+`/`-` markers.
- Recalling prompt history keeps completion menus from intercepting ↑/↓ or Enter:
  arrows traverse prior inputs and return to the empty draft, and Enter submits
  the recalled line unchanged. Editing the recalled text restores normal
  completion and multiline editing behavior.
- Active terminal chat reserves a dedicated menu area above prompt/status;
  normal output continues through native terminal scrolling instead of painting
  over hidden transcript rows. The inactive prompt retains its editor draft.
- Resize now requests a cursor-position report before moving the parked chrome
  cursor. `TerminalRawInput` demultiplexes fragmented CPR replies and preserves
  ordinary keys and bracketed paste; output and presentation snapshots wait for
  the report. Transcript/history are never reconstructed with ED2 or replay.
- Failed, cancelled, stale or timed-out cursor reports cancel open menus and
  prompts without applying selections or accepting defaults. The session stays
  append-only, with no fixed footer and a visible editable draft projection;
  anonymous CPR retries are fenced. Standalone menus retain their existing
  alternate-screen presentation outside an active chat.
- Live tool/overview ownership receipts are captured inside their output
  transaction, so an intervening diagnostic cannot be erased as an owned tail.
  Streaming tracks unfinished text, split graphemes and escape sequences without
  waiting for a complete line.
- CPR queries no longer split a buffered paste delimiter; timeout grace applies
  only to an already-started report prefix, not newly pressed Escape keys.
  Append-only fallback uses the current clamped terminal bottom rather than stale
  geometry, and stop/restart drains resize-queued output once even before query
  debounce completes. Focused regressions cover all four cases; the raw-VT dock
  fixture now expects CRLF row allocation rather than normalized LF text.
- The opt-in CPR harness opens and verifies its foreground controlling tty via
  `/dev/tty`, without relying on SwiftPM stdin forwarding. It requires a unique
  claimed UUID temporary root and isolated support directory; repaired behavior
  still awaits independent automated and real-terminal validation.
- Added isolated CPR/input/ownership regressions and an opt-in Swift harness for
  a fresh real Terminal window (`Docs/terminal-cpr-validation.md`). Its terminal
  reflow, short-window and Unicode behavior still requires independent build,
  test and real-terminal validation; these entries do not claim that validation
  has passed or that existing native scrollback chrome copies are removed.


## [2.2.0] - 2026-10-11

### Added

- Optional folder-only DS4 setup now discovers existing local GGUF artifacts,
  reports evidence-backed hardware/model compatibility, and stages a loopback
  OpenAI-compatible provider without downloading, building, starting DS4, or
  persisting process state. The new [DS4 setup guide](Docs/ds4.md) documents
  supported discovery, staged setup, managed-runtime, and internal endpoint
  integration levels.

### Changed

- DS4 setup now exposes and persists the managed `--ctx`, `--ssd-streaming`,
  `--mtp`, and `--power` runtime options, reusing existing values on
  reconfiguration and applying them to the supervised server argv.

- DS4 startup now probes the explicit loopback convention `127.0.0.1:8000`
  (or the configured provider port) and adopts a ready `/v1/models` endpoint
  only when the requested model alias is advertised. Adopted endpoints are
  explicitly external and are never terminated by ZenCODE; when no compatible
  listener exists, the supervisor launches its managed child with the existing
  dynamic-port fallback. Backend reset and full shutdown continue to stop only
  managed children, while logical session close leaves the runtime alive.

- ACP tool-completion updates now publish every recorded changed file in standard
  `locations`, alongside the complete per-file diff content, so clients can render
  multi-file operations as separate artifacts instead of retaining only the
  command or workspace target.

- Delegated agents created with the coordinator's same resolved profile now inherit
  the coordinator session's effective tool allowlist, preserving session-local tool
  additions and removals. Reviewer, Planner, Minimal, and other different-profile
  boundaries remain profile-scoped; only child-intrinsic skills, collaboration,
  and applicable task-reporting tools are added, and `agent.create` payloads cannot
  override the grant.

- Terminal chat no longer renders `agent.message` executions as tool blocks or
  sub-agent activity rows; the tool still executes normally and its shared-chat
  message remains visible.

### Fixed

- ACP delegated task presentations now persist across prompt lifecycles, delivering
  terminal updates after teardown without replaying already presented attempts on
  later text-only prompts.

- Linux builds now normalize POSIX `SOCK_STREAM` values for DS4 loopback
  reservations and test fixtures.

- macOS DS4 hardware probing now treats `system_profiler` as the primary GPU
  source and uses Metal enumeration only as a fallback, avoiding duplicate GPU
  entries when both sources report the same device.

## [2.1.8] - 2026-09-21

### Added

- `/attach` without arguments now opens a terminal-native picker at the user's home directory for navigating
  directories and selecting a supported image or video. Esc/Q cancellation leaves
  pending attachments unchanged; path-based `/attach`, list, and delete forms are
  unchanged, and non-interactive input still receives usage without blocking. Inaccessible
  protected directories are reported as such instead of being shown as empty, and
  symlinked directories remain navigable.

- The live terminal prompt now recognizes conservative press-and-hold
  key-repeat patterns for supported Latin letters and offers an inline numbered,
  arrow-navigable accent picker across terminal applications. The deterministic
  fallback preserves ordinary editing/paste semantics and does not modify
  operating-system keyboard preferences.

### Changed

- Prompt-skill guidance now conditionally permits documented script execution
  through `local.exec` only when that tool is available and the command is
  authorized by the local-execution permission policy. If unavailable or
  unauthorized, guidance requires reporting a blocker instead of inspecting a
  script or inventing a path. `skills.read` is explicitly a non-executor with
  no arbitrary filesystem access; it exposes a normalized absolute installed
  skill directory when available, marks it authoritative over stale example
  paths, and preserves relative-resource sandboxing, metadata-only
  `skills.list`, and pagination.

### Fixed

- Automatic terminal task-graph and sub-agent overview refreshes no longer append
  after a completed streamed model response or clarification question. Runtime
  state, linked Telegram mirroring, late delegated-agent completions, and
  operator-requested task/sub-agent inspection remain current; the next submitted
  turn re-enables live terminal overview updates.

- Live terminal prompt repainting now runs asynchronously with one serialized,
  coalesced pending snapshot. Slow transcript/status-bar output no longer delays
  key acquisition or distorts the conservative press-and-hold repeat timing;
  explicit refresh, submit/dismiss ordering, and stop revision fences remain
  intact.
- File-change previews now align with their tool headings without extra left
  padding, including multi-edit diffs and new-file writes in coordinator and
  sub-agent output. Their code background stops at the content boundary instead
  of spilling into the right terminal padding. Source indentation, line-number
  gutters, syntax highlighting and safe terminal wrapping are preserved.

## [2.1.7] - 2026-09-17

### Added

- Standard ACP task-plan snapshots, separate delegated execution rows, taskless
  runtime snapshot observation, and a capability-gated goal/review/plan catalog.
- Per-operation local text diff evidence for write, edit, replace, multi-edit,
  append, patch, delete and move, propagated without changing provider or persisted
  DTOs. Binary/opaque/uncertain changes keep explicit text fallback; background
  exec conservatively disables reliable-diff presentation for the process lifetime.
- Focused ACP projection/permission and operation-file-evidence test cases.
  Wire conformity does not establish Xcode rendering compatibility.
- Offline ACP bridge/pipeline coverage for delegated DAG invalidations, validation
  and retry, two taskless prompt cycles, close/cancel delivery fences and late consent.

### Fixed

- Submitted-prompt turn separators now span the full available terminal width.
- ACP clients advertising filesystem capabilities now service the existing text
  read/write/edit tools through standard `fs/read_text_file` and
  `fs/write_text_file` requests, preserving editor buffers and avoiding silent
  disk fallback on client errors. Verified client text comparisons use standard
  ACP diff content; missing preimages or uncertain results keep text fallback.
- ACP delegated permission routing uses the root session while consent keys remain
  isolated; unoffered allow options and cancelled/teardown-racing decisions fail
  closed. Ordinary tool completions retain their previous output-only content;
  summaries and diff/fallback blocks are added only with operation evidence.
- Accepted buffered ACP updates drain before close replies, while replacement
  session/prompt fences reject stale delivery. Persistent taskless agents are
  observed again on text-only follow-up prompts with distinct runtime-turn IDs.
- Diff capture accepts regular files only, bounds each text to 64 KiB and each
  operation to 256 KiB (separate snapshot-read and emitted old/new budgets), and
  falls back to explanatory text rather than truncating or reading special files.

### Changed

- Simplified ACP MCP string-map parsing and tool-completion content assembly without
  changing accepted input forms, emitted payloads, ordering, or metadata.
- Subscription setup and reconfiguration discover models through authenticated
  ChatGPT Codex and Anthropic Models endpoints, retaining the last successful
  account/login-scoped catalog on transient failures. Saved model IDs, metadata,
  and default selections are preserved; discovery never switches runtime models
  or falls back to a public/static catalog.
- Discovered context/output limits and explicit Anthropic thinking modes reach
  generation without requiring new model IDs in bundled lists. Unknown or absent
  capabilities remain disabled. Static subscription catalogs and all model-ID-based
  model defaults, limits and capability fallbacks are removed; older manifests use
  configured metadata and generic fallbacks rather than their previous bundled-model
  behavior. A missing configured model is an explicit configuration error. Auth and
  the persisted Codex credentials contract remain unchanged, now owned by Auth.
  The linked Anthropic API-key path uses configured thinking authorization and a
  generic manual fallback rather than ID heuristics, retaining its 64000-token
  generic output default.
  ChatGPT reasoning preserves `none`/`off` and `minimal` through persisted manifests
  and wire payloads. Malformed Anthropic pagination never replaces the last complete
  cached catalog.
- Catalog cache files use private permissions and contain no tokens or token hashes.
  Anthropic OAuth credentials gain an optional opaque catalog login identifier;
  existing credentials remain compatible but require a future new sign-in before
  persistent Anthropic catalog caching is available (refresh alone does not migrate
  the identifier). No sign-in or live Anthropic validation was performed for this
  change: OAuth acceptance by its Models endpoint remains unverified. See
  [subscription catalogs](Docs/subscription-catalogs.md).

## [2.1.6] - 2026-09-14

### Changed

- Setup no longer offers global model or thinking selection, including quick setup
  and its summary. Use `/models` and `/think` to update those persisted selections;
  per-model configuration and agent profile model bindings remain available in setup.
- Consolidate common ACP tool-update fields, inline shared-chat result delivery,
  and existing feature JSON and subscription numeric parsing helpers. Model-name
  formatting shared by setup and the terminal UI now lives in a neutral presentation
  helper; public APIs, ACP payloads, displayed text, and persisted formats are unchanged.
- Documentation reorganized: memory ownership and persistence rules moved from
  `Docs/architecture.md` to the new `Docs/memory.md`, referenced from the contract;
  `Docs/README.md` is now the single documentation index and the project README links
  to it; the validation gate is defined once in `CONTRIBUTING.md` and referenced from
  the README and `Docs/release.md`; `/think` and `/attach` are documented in the
  command references; the unimplemented Core AI backend evaluation document was removed.

### Fixed

- Direct DeepSeek setup keeps dynamic `/models` discovery while assigning documented
  `off/low/high/max` thinking options and the `high` default to Flash, V4 Pro, and
  accepted legacy Flash IDs, without renaming saved models. When editing existing
  metadata, the support confirmation keeps its saved default (No without metadata);
  only an explicit Yes proposes these levels and `high` when saved options are absent.
  Existing explicit options and defaults remain authoritative. OpenRouter enrichment
  no longer replaces direct DeepSeek thinking capabilities. Chat Completions now
  sends distinct DeepSeek `reasoning_effort` levels alongside `thinking.type`,
  retains manifest authorization, and preserves legacy toggle-only selections
  without interpreting `xhigh` as `max` or migrating settings and agent profiles.

- `/goal` now persists its original objective and structured workflow control
  (`running`, `awaiting_user`, `blocked`) separately from tasks in optional schema-1
  checkpoint metadata. Clarification no longer requires a particular heading on
  new workflows, and genuine blockers stop automatic continuation instead of
  repeating retries. TUI, Telegram, and ACP user replies resume the same graph
  with its original goal; checkpoints retain workflows paused before task creation.
  Legacy checkpoints remain readable with an explicit unavailable-goal fallback.
  Root-only workflow updates and revision-fenced resume/rollback preserve task
  progress, required sub-agent delegation, and coordinator validation.
- Workflow recovery now preserves persisted objectives and structured pauses even
  when generation fails before the first task. ACP `session/cancel` keeps the next
  reply on the same workflow without accepting stale prompt completions; loading
  a saved TUI session reconstructs (or clears) its workflow continuation from the
  adopted graph. `/tasks clear` remains the explicit cancellation path.

- Remote generation retries a malformed tool-argument batch once per turn before
  committing history or executing any tool, including Anthropic Messages and ChatGPT
  Subscription. Earlier tool rounds are not replayed. Content and thinking retain
  their existing streaming behavior; matching retry prefixes are suppressed
  independently across chunk boundaries, while divergent text already displayed
  remains visible. ChatGPT Subscription discards the malformed response's transport
  and continuation before rebuilding from validated history, including when the
  retry budget is exhausted. Cancellation and session replacement prevent stale
  retries and history commits.

## [2.1.5] - 2026-09-10

### Added

- ACP chat now shows the current agent, model and thinking selection once before
  the first model-generating prompt, using `agent_message_chunk` in standard and
  app mode. Immediate local commands do not consume this summary; configuration
  changes preserve it and restored session incarnations show it again. The summary
  is presentation-only, never model input, reasoning or persisted history. Missing
  thinking selections are reported as default/unsupported rather than disabled.

### Fixed

- Live ChatGPT Subscription thinking sent through ACP now removes asterisks and
  separates bold summary titles with one internal newline, including split streaming
  delimiters. Only whitespace separators are deferred until actual following content;
  title text still streams immediately. Existing CR/LF, repeated whitespace and empty
  or incomplete markers cannot leave a trailing blank line. Tool, answer and turn-exit
  boundaries finish without output and reset separators, so the next thinking card
  starts without leading whitespace, including after repeated flushes. Ambiguous bold
  text followed by prose on the same line stays inline.
  Other providers, final answers and internal/persisted text are unchanged.
  History replay stays verbatim because snapshots lack per-message provider provenance.
  The user confirmed correctly separated thinking lines in Xcode with the previous
  presentation patch but reported a terminal blank line; this deferred-separator
  refinement has not yet been tested in the host.

- Claude Subscription setup now offers a new login when token refresh explicitly
  fails with OAuth `invalid_grant`. Network, server, malformed token responses,
  authorization-code exchange failures and cancellation remain visible instead
  of being treated as disconnected credentials.

- ChatGPT subscription requests now explicitly request detailed public reasoning
  summaries for ACP thinking streams: `auto` can produce reasoning without a public
  summary. This requests provider-supplied summaries, not raw chain-of-thought.

- ACP thinking streams now contain only model reasoning: model-loaded notices,
  runtime status and diagnostics (including retries) are no longer emitted as
  `agent_thought_chunk` in either standard or app mode. Genuine thought deltas
  and model-generated assistant responses remain unchanged; model metadata is
  also available through ACP configuration.

## [2.1.4] - 2026-09-07

### Added
- ZenVoice provider selection adds ChatGPT Subscription alongside the existing API
  mode, with separate cloud consent and backward-compatible settings. A dedicated
  `zen --voice-bridge` owns subscription authentication and SwiftNIO control while
  the independent macOS app owns WebKit/WebRTC media. The bridge never starts tasks,
  refreshes shared tokens or falls back to API keys; delegation reaches only the
  app's allowlisted ACP clients. Subscription permissions require an explicit,
  scrollable menu/modal confirmation bound to the ACP client/request/activation,
  not inferred vocal playback receipts. Offline protocol, migration, lifecycle,
  privacy and failure regressions accompany the integration; interactive audio
  validation remains user-controlled and distinct from successful handshakes.
- Regression coverage for a WebSocket frame coalesced with HTTP 101; the shared
  SwiftNIO upgrader now forwards leftover bytes instead of silently dropping the
  first event. No dependency versions or pins changed.

- Standalone personal macOS status-bar voice assistant in `Apps/ZenVoice`, with
  its own Swift 6 Xcode project, OpenAI Realtime speech-to-speech, Keychain setup,
  explicitly allowed projects and independent local ACP processes. Voice-only
  one-shot permission challenges fail closed; disabling voice preserves running
  tasks and pipes, while quitting closes children. Includes bounded incremental
  ACP transport, playback-correlated permission checks and interruption-safe
  audio scheduling. Unsigned Release build and 16 offline Swift Testing tests
  verified on Xcode 27 / Swift 6.4 / SDK 27; setup/privacy/lifecycle documented.
  Live API/audio, signing and notarization remain untested; no root product changes.

- Conservative automatic project-memory consolidation after eligible root turns:
  one isolated, tool-less request to the current model/backend may propose a
  verified error/correction lesson, explicit project decision, or durable fact.
  Runtime citation/order/privacy/grant checks, atomic current-state deduplication,
  and limits of one mutation per event / three per root session also cover updates
  and manual-write races. Empty output is normal; failed/cancelled turns and task
  completion alone are not evidence. Initial adapters support bounded project-file
  evidence and Swift build/test invocation outcomes; causal relevance and semantic
  deduplication remain model judgments with documented limits. Temporary requests
  do not inherit recall, history, tools, user cache keys, or persisted session state.
  Existing memory tools and JSON formats are unchanged; no `MEMORY.md` is restored.

### Removed

- Removed all legacy `MEMORY.md` handling, including parsing, import, migration,
  templates and file-specific API constants/errors. Memory opens only the JSON
  graph, or an empty graph when absent; existing Markdown files are ignored and
  left untouched, including malformed files. Already persisted JSON entries,
  JSON version compatibility and graph-backed synchronous APIs are preserved.
  Installation no longer treats `MEMORY.md` as a configuration artifact.

### Fixed

- Renamed the DesktopTools executable entry-point file from `main.swift` to
  `DesktopToolsFeatureMain.swift` to avoid Swift's conflict with `@main`, preserving
  the existing `private enum DesktopFeatureMain` and executable behavior.

- Terminal Chat reader updates no longer reset the transcript cursor to the status
  bar, leaving empty space above republished tool and Sub-Agents blocks. Same-height
  unread/selection repaints preserve the cursor; opening, closing and unread-row
  transitions compensate only actual transcript scrolling. Navigation uses the
  same render barrier, retaining resize/capacity checks and append-safe fallback.

- Conversation compaction now aims for at most 50% of the available prompt budget
  (after output, overhead and wire-inflation reservations), with the 95% trigger
  unchanged. This is a target, not a guarantee: indivisible system context and
  tool-safe recent turns retain the existing material-progress fallback.
- Compaction deduplicates safe suffixes and prunes impossible fits using the exact
  additive no-summary lower bound. Impossible targets stop after the preferred
  summary-budget pass instead of scanning up to 24,001 budgets. Feasible suffixes
  still use exhaustive per-character search because rendering is non-monotonic;
  its residual worst-case cost is intentionally retained rather than skipping fits.
- Compacted user/tool history is explicitly marked as untrusted historical data,
  quoted with provenance and escaped against structural marker/markup collisions.
  Tiny summaries omit facts when their trust envelope cannot fit. Legacy summaries
  remain readable and repeated compaction does not nest quote wrappers. Stable
  summary headers, system role, snapshot/cache formats and memory storage are unchanged.

- Desktop window actions now reject conflicting selectors and absent or ambiguous
  public AX/Quartz associations instead of choosing a relative best match or
  reporting an unverified requested window ID. Screenshot regions validate safe
  rounded integer dimensions before capture side effects, and pointer/region
  validation uses actual monitor bounds rather than a desktop bounding box.
- Desktop text input rejects requests exceeding a conservative execution budget
  before posting events, without shortening text, changing intervals, or using the
  clipboard. Application-state probes remain fresh one-shot AppKit snapshots but
  use bounded retry backoff; desktop child processes now share FeatureKit's
  cancellable, deadline-bound runner with concurrently drained, bounded pipes.

- Anthropic Subscription streaming now requires `message_stop` before finalizing
  responses or tool calls. Incomplete streams fail clearly without replaying the
  request or committing an incomplete assistant response.

- Setup yes/no prompts now display their help before selection. The remote reset
  warning accurately distinguishes the saved-session index from per-project
  session files and still defaults to No. Cancelling a multiple-selection setup
  menu now cancels setup instead of silently accepting the preselected defaults.
- Agent model bindings are now optional for delegation as well as direct use.
  Profiles without bindings inherit the main session's selected model and provider;
  the delegation roster, `agent.create` schema, and workflow guidance no longer
  require a dedicated binding. Explicit bindings and profile tool grants remain
  unchanged.

### Changed

- Consolidated remote runtime forwarding, terminal tool/skill selection helpers,
  and feature projections without changing public APIs, selection behavior,
  permissions, persistence, or runtime ownership.
- Telegram internals were conservatively reorganized without changing user
  experience, persistence, Bot API wire contracts, authorization policy, or
  routing/lifecycle ownership. `TerminalTelegramControlService` now retains
  lifecycle and ingress coordination while pairing, wire effects, attachments,
  and the command registry live in dedicated files; the terminal adapter is
  split into eight responsibility-focused extensions alongside its existing
  Overviews companion. Two Markdown fallback tests characterize the existing
  Markdown-to-plain-text retry behavior; they are not a functional bug fix.

### Removed

- Provider-reported and locally estimated prefill/generation token-throughput
  metrics are no longer decoded, propagated, or rendered. Token usage counts,
  cache/context data, response durations, and streaming usage requests remain
  available.

## [2.1.3] - 2026-09-04

### Changed

- `/goal` now derives a concrete objective and testable acceptance criteria from
  the request, workspace, context, and project conventions without requiring a
  routine confirmation step. If a coordinator generation ends while its workflow
  graph is still open, ZenCODE automatically continues on the same graph instead
  of behaving like an ordinary one-turn prompt; it returns control only for
  graph-backed completion, explicit cancellation, failure, or a focused workflow
  clarification.
- The setup menu now groups "Default model & thinking" and "Agents" under
  Required, directly after providers and models. `zen --doctor` now always
  reports a dedicated check for each required setup item, including the
  effective default thinking level.
- Voice transcription is now configured automatically with Telegram: it is
  enabled on macOS using the default Italian language and is unavailable on
  other platforms. The separate "Voice tools" setup section has been removed;
  disabling Telegram also removes its voice configuration.

### Fixed

- Automatic memory recall no longer drops already-available lexical matches when
  the fixed embedding endpoint exceeds the turn deadline. Operator and delegated
  sub-agent turns prepare a maintenance-free BM25 fallback alongside semantic
  retrieval; a fast semantic result still wins, while a timeout injects the
  prepared text into the currently selected chat model/provider without waiting
  for or coupling memory vectors to that model.
- Automatic-recall's timeout fallback now reloads the durable graph before
  ranking, so it cannot inject a memory another ZenCODE process has archived or
  deleted after the local reader opened.
- Memory reads stay fresh across processes: `memory.read` and `memory.search`
  now resolve one coherent snapshot of the durable graph per request (reloading
  what another `zen` process may have committed and overlaying this process's
  pending recall maintenance on the copy only) while remaining pure — the graph
  file, live metadata, lazy migrations and pending maintenance are untouched.
  Session close and backend shutdown now flush every open memory store's
  pending recall maintenance after prompts have quiesced, attempting all stores;
  a memory persistence failure is surfaced only after the existing teardown
  completes, so in-memory maintenance is no longer lost below its checkpoint
  threshold.
- Semantic embedding fallback diagnostics from `memory.search` and memory
  mutations now pass through the TUI render coordinator instead of writing to
  raw `stderr` beside a pending tool. They remain visible after the completion,
  while headless and ACP paths keep the preserved-`stderr` fallback; tool headers
  are no longer duplicated when semantic retrieval degrades to BM25.
- Interactive authorization cards now exclusively own the shared terminal cursor.
  Existing live tool and Sub-Agent rows are retired before the card is drawn;
  concurrent coordinator output is held until the operator answers, then replayed
  in order with the latest Sub-Agents overview reanchored below the intact card.
  Delayed consent no longer leaves duplicate Sub-Agent headers or erases the card
  footer.
- Xcode tool discovery and agent invocations now share the same persistent
  feature runtime in Chat, preventing a second Xcode authorization request
  after tools have already been activated.

## [2.1.2] - 2026-08-31

### Added

- `zen --jsonl -p PROMPT` runs the headless turn with a machine-readable
  newline-delimited JSON stream. Runtime events, the final result, and failures
  are emitted as one JSON object per line on stdout; stderr remains empty in
  JSONL mode. Records carry schema version 1 and a run identifier for clients
  that need to correlate the stream. Textual meta-commands (`--help`,
  `--version`, `--doctor`, and `--install-features`) ignore `--jsonl` and keep
  their existing output and exit behavior.

### Fixed

- Sub-Agent overviews are now retired before ordinary tool output and its Chat
  repaint replay, preventing stale or duplicate overview sections.
- Active tool blocks now preserve their terminal anchor when Chat opens, closes,
  or first appears: the verified old rows are removed before the status-bar
  repaint and the pending tool is republished against the resulting layout.
- Tool argument handling now treats `skills.read`'s optional `resource` argument as absent when empty, and no longer lets empty string/array aliases hide later non-empty aliases in `tasks.get` and `local.readFiles`.
- `/plan save` now preserves the original planning request as the saved Goal
  when a Planner clarification reply (such as an approval to prepare the plan)
  immediately precedes the final plan response.

## [2.1.1] - 2026-08-31

### Changed

- The recommended Developer profile now avoids unsolicited initiative and asks
  the user to choose whenever multiple reasonable implementation options exist.
  The recommended Reviewer profile now explicitly checks for simplification,
  fewer lines of code, and duplicated code.

- The Planner's mandatory brainstorming is now explicitly a multi-turn phase
  that continues until every material implementation decision is clear; the
  Planner must not produce the final plan while unresolved decisions remain.

- The Builder and Planner workflow policies now live in the recommended agents'
  `instructions` persisted by setup in `agents.json`, rather than being appended
  implicitly at runtime. Regenerating the recommended agents installs the full
  policies, while existing custom profile instructions remain authoritative and
  unchanged. The `/plan` coordinator prompt remains smaller but retains
  single-author delegation, same-agent correction, output freshness,
  question/final-plan validation, and structured task bootstrap guarantees.
  Planner identity continues to enforce read-only core grants independently of
  its editable instructions.

- Removed the manual `/sessions checkpoint [label]`, `/sessions tree`, and
  `/sessions branches` commands, plus restore-by-branch-index. Session
  checkpoint trees continue to record ordinary messages automatically; restore
  remains available through its interactive picker and entry IDs.

- `swift.test` now accepts additional SwiftPM argv such as `--no-parallel`,
  passes them directly without shell interpretation, and always reports the
  process exit code plus timeout/truncation state in its bounded summary.

- Telegram routing now uses schema 2 with one global owner in one private chat.
  Personal routes retain private topics, multi-session rooms, lifecycle,
  generation, leases and wire fences, while group/supergroup routing, member
  lists and per-route ACL APIs are removed. Voice notes, attachments, permission
  replies and artifact consent continue through the same fenced owner route.
  Schema-1, ownerless and incoherent configurations are no longer migrated or
  claimed at runtime: they stay inactive until Telegram is paired again.

### Added

- Telegram now exposes `/chat` in its command menu to choose a live-chat
  recipient. It replaces the standalone `@` picker trigger and remains
  available while ZenCODE is generating a response.

- `zen -p PROMPT` (also `--prompt`) runs one headless text-only turn. It accepts
  an inline prompt with optional piped stdin context, prints only the final
  assistant text to stdout, and fails without
  launching interactive setup when configuration, input, or generation is unavailable.

### Fixed

- Selecting Telegram menu commands that require an argument (`/plan` or
  `/goal`) now asks for it with Telegram's reply flow instead of executing an
  incomplete request. Commands without required arguments keep their immediate
  behavior.

- Telegram ingress now rejects new prompts, commands, live-chat mentions,
  attachments and voice notes while that TUI session is generating, instead of
  queueing or starting work in the background. The authorized route receives a
  generation-fenced busy notice; stop-generation, pending authorization replies
  and consent callbacks remain operational, and the gate runs in the serialized
  runtime loop before downloads or transcription.

- Telegram `@coordinator` shared-chat mentions now retain their authorized,
  generation-fenced route through the synthetic coordinator turn, so a response
  shown in the TUI is also delivered back to the originating Telegram chat. The
  surface correlation is registered before publishing wakes the shared-chat
  coordinator, closing an actor-reentrancy race without adding transport data to
  the shared bus or weakening route ACL validation.

- `/telegram on` now restores the persisted, generation-fenced route lease and
  uses it for terminal-originated turns, including a turn already running when
  Telegram is enabled. The multi-session routing migration had left real local
  prompts as `.local`, while every outbound path required `origin.telegramLease`;
  the command therefore reported an active link but silently created no Telegram
  reporter until a fresh authorized Telegram message happened to arrive.

- Telegram ingress no longer dies silently after the first consumer teardown.
  `TerminalTelegramControlService.incomingMessages` stored a single
  `AsyncStream(unfolding:)`, which is one-shot: the first `nil` — a cancelled
  forwarding task, a consumer handoff, or a restarted interactive panel loop —
  terminated that shared stream permanently, so every later consumer completed
  immediately. `/telegram on` still reported success and the bounded mailbox kept
  buffering updates, but no Telegram message was ever delivered again. The façade
  is now vended per access over the same shared, bounded, backpressured mailbox,
  so a new forwarding task always gets a live stream without extra buffering or
  duplicated elements.

## [2.1.0] - 2026-08-29

### Added

- Telegram remote control now has persistent multi-session routing keyed by
  `(chat_id, user_id, topic_id?, room_id)`. Each route carries an owner ACL,
  explicit members, lifecycle and monotonic generation; revocation, close,
  delete, rebind and teardown fence stale queue, delivery-ledger, draft and reply
  operations. Forum topics resolve exactly before an explicit chat fallback,
  persistent replies retain `message_thread_id`, and groups/supergroups remain
  disabled unless both global opt-in and an active ACL route exist. Legacy
  private-chat single-link settings migrate on first authorized use without
  enabling groups. Native ephemeral drafts remain private-chat UX only and are
  never treated as proof of authorization.
- Telegram polling is process-wide per bot: one dispatcher owns `getUpdates`
  and the durable offset, then broadcasts each update to every active session
  before route-local filtering. Runtime prompts carry a generation-fenced route
  lease through queue admission, generation, permission dialogue and egress;
  fallback ACL topics retain the concrete `message_thread_id`, and revocation
  cancels the correlated generation instead of merely suppressing its reply.

- Telegram assistant output now uses Bot API 10.3 Rich Messages through a
  backend-neutral presentation AST. Paragraphs, headings, inline/preformatted
  code, ordered and unordered lists, expandable details, in-message buttons and
  already-uploaded documents have dedicated wire serialization without leaking
  Telegram types into the domain. Rich drafts retain the existing throttling,
  coalescing, cancellation fencing and outbound governor; clients or API servers
  that explicitly reject Rich Messages fall back to a deterministic plain-text
  draft/final response, while ambiguous failures never risk a duplicate final
  send. Invisible control/bidi characters and unsafe button/document references
  are rejected or sanitized before serialization.
- Telegram can send documents as `multipart/form-data` uploads. The encoder
  is bounded: per-file and whole-form byte budgets are enforced before any
  byte reaches the wire, the corpus is streamed from disk in chunks, and a
  file that grows between the size check and the read aborts instead of
  inflating the upload. Uploads share the outbound rate governor and retry
  only on an explicit 429.
- Outbound files are gated by an anti-exfiltration policy and explicit
  consent. `/diff` materializes a bounded diff excerpt (or `/report` the
  latest report/log) into a private staging area; the operator then confirms
  with a Send/Cancel keyboard. The consent grant is single-use, chat- and
  user-scoped, bound to the SHA-256 of the bytes captured when offered, and
  expires, so a stale or replayed confirmation can never upload. Repository
  working directories,
  `.git`, secret files (`.env`, keys, tokens) and unapproved extensions are
  rejected fail-closed wherever they live; nothing is ever uploaded
  automatically.
- Telegram ingress now accepts documents and photos selectively: only
  allowlisted MIME types (text, markdown, csv, json, yaml, pdf, rtf, word,
  odt; jpeg/png/webp/gif images) within the 20 MB download budget are
  admitted, identifiers are bounded and filenames sanitized before any
  network request. Received files land in a `0600` temporary under a `0700`
  directory, are capped per chat and per concurrent download, and are removed
  deterministically on discard, `/telegram off`, and teardown.
- Pressing ESC to stop a running turn now also terminates every active
  `local.exec` background job the turn started, using the same
  process-group TERM-then-KILL escalation as `exec.job` kill and session
  shutdown. Final output of each stopped job remains readable through
  `exec.job` poll, and jobs that already finished are left untouched.
- Telegram now streams visible plain-text assistant output through native
  `sendMessageDraft` previews. Updates are throttled and coalesced behind the
  outbound governor, while the completed answer is persisted exactly once with
  `sendMessage`; unsupported or failed draft calls therefore degrade safely
  without retrying ambiguous outcomes. Internal reasoning, tool names,
  arguments, results, and secrets never enter the draft API.
- Telegram's `stopped_message_generation` update now cancels the actual
  in-flight ZenCODE generation only when its linked chat and non-zero `draft_id`
  still belong to that turn. Late updates from finished or rebound turns are
  fenced out.
- Live task progress uses an owned editable card via `editMessageText`,
  `editMessageReplyMarkup`, and `deleteMessage`. Its receipt ledger is separate
  from shared-chat/reply routing, and finish, failure, cancellation, rebind,
  disable, and teardown retire the card and all pending draft work.
- Telegram remote control now shows a typing presence while a mirrored turn or
  a voice-note transcription is running. The indicator is held by a
  lifecycle-safe lease: renewals are fenced by a generation token, so a
  renewal that wakes after the turn ends, after a replacement, or after
  `/telegram off` exits without touching the wire, and a stopped session never
  keeps "typing".
- Telegram outbound sends are governed against the Bot API rate limits: one
  send per second per chat and a global spacing budget, with cancellable waits
  and an automatic retry only when Telegram answers with an explicit 429
  envelope carrying `retry_after`. Any other failure — including ambiguous
  outcomes such as transport errors — is surfaced to the operator instead of
  being retried into a possible duplicate.
  Reservations are actor-atomic and one logical send performs at most two
  retries; a 429 without a valid `retry_after` is never retried.
- Bot API errors are now decoded into a typed envelope (status, `error_code`,
  `description`, `retry_after`) so callers no longer re-parse response bodies.
- ZenCODE registers its Telegram command menu with `setMyCommands` when the
  link becomes active. The menu is driven by a single command registry that
  also feeds the ingress parser, so a command can never be parseable but
  missing from the menu.
- Telegram pairing now stops polling when its advertised 10-minute grant
  expires and asks the operator to rerun `/setup`. Enabling Telegram also
  rolls the service back unless the paired session has a valid egress route.
- The Telegram menu now discovers `/plan`, `/goal`, and `/review` from the
  coordinator command parser. While a response is running, `/status` remains
  available alongside pending permission replies; all work stays rejected.
- Telegram pairing now issues a single-use, 128-bit deep-link grant: the
  terminal shows a `t.me/<bot>?start=<payload>` link plus a manual fallback
  code. The grant expires in 10 minutes, is stored only as a SHA-256 digest,
  and is consumed atomically, so a replayed or leaked code cannot link a chat.
  A non-private chat is rejected before consumption, so it cannot burn a valid
  grant intended for the private pairing flow.
- Telegram operators can send a standalone `@` to open an inline keyboard of
  active agents. Selecting one opens a forced-reply composition card; its reply
  is delivered only to that selected live agent, rather than being queued as an
  ambiguous ordinary prompt.

### Changed

- The terminal task-graph overview (`/tasks`, live graph updates) now renders
  each task vertically: one header row with the status marker, task ID and
  title, and the complexity/agent/waits metadata on an indented detail row
  directly below it. Long descriptive content such as blocked reasons wraps
  onto hanging-indent continuation lines so multi-line metadata stays
  readable; status symbols, graph identity and summary counts are unchanged.
- The terminal status bar now renders its previously white neutral metadata in
  a readable light gray, while preserving the white input row and semantic
  accent colors.
- The terminal Chat reader notification is now quieter and fully transient:
  the compact header appears only while unread messages remain and disappears
  completely once every message has been read, releasing its reserved row back
  to the transcript until the next unread arrival makes it reappear. Its box
  and header also switched from light blue to a desaturated slate blue so
  transient agent-to-agent traffic stays distinguishable from the orange
  application chrome without competing for attention.

### Fixed

- Ordinary task-graph recovery checkpoints now retain only resumable work and
  are removed once all graphs are terminal or archived, preventing completed
  graph history from accumulating. Explicit `/plan save` library entries remain
  durable, including completed saved plans.
- Foreground tool and feature processes now retain at most 16 MiB from each of
  `stdout` and `stderr`; exceeding either bound terminates and reaps the producer
  instead of allowing an unbroken line or runaway diagnostics to exhaust system
  memory. Remote SSE responses now also have a 64 MiB whole-stream ceiling in
  addition to their existing per-line and per-event limits.
- The detailed TUI/session-save transcript is now limited to 128 MiB, retaining a
  contiguous recent suffix and a truncation marker while leaving the separately
  compacted runtime conversation untouched.
- Terminal task-bound sub-agent failures now release their backend, shared-chat
  registration, recall state, and task execution scope immediately (taskless
  conversational failures remain retryable). Closed/terminal inspection history
  retains only the 32 newest records, with at most 256 KiB of report text each,
  instead of keeping every backend and accumulated report for the entire session.
- OpenAI-compatible reasoning streams no longer rescan and copy the complete
  accumulated reasoning output for every token. Cross-delta closing-marker
  detection now retains only a bounded marker prefix, preventing quadratic work
  during long thinking responses.
- Telegram live mentions such as `@coordinator` now retain their Telegram
  response destination when shared-chat coordination starts its synthetic
  coordinator turn, so the coordinator reply is delivered back to Telegram
  instead of appearing only in the terminal.
- Receiving a Telegram prompt in the interactive TUI no longer aborts with a
  Swift exclusivity violation while updating and scheduling the prompt queue.
- The Telegram inbound mailbox now identifies the receiver it parks, like a
  pending producer. A new receive resolves a suspended one with `nil` — no
  element consumed, no silent continuation overwrite — task cancellation
  removes only the receiver that task parked, and `finish()` resolves the
  receiver currently suspended. Concurrent iterators or a close consumer
  handoff can no longer strand one continuation while terminating another.
  The bounded, FIFO, lossless backpressure and the source-compatible
  `AsyncStream` ingress surface are unchanged.

## [2.0.1] - 2026-08-28

### Added

- `/goal` workflows can now be continued in conversation across the TUI,
  Telegram and ACP. When a coordinator turn ends with the explicit
  `Workflow question` block mandated by the `/goal` contract, ZenCODE says so
  and the next plain message resumes the *same* graph, re-injecting the graph
  ID, the completion contract and the delegation rules instead of starting an
  unrelated chat turn. Any other coordinator output (progress reports, final
  summaries) leaves the round-trip disarmed, so ordinary messages are never
  captured. Slash commands and live `@mentions` keep their precedence, and the
  round-trip stops as soon as the graph is completed or cleared.
- A workflow task graph resumed from a previous session (startup "Open tasks
  from previous sessions" menu) is re-armed the same way: the notice now
  explains that the next message continues the workflow on that graph.
- A `/goal` turn that fails or is cancelled while its graph already holds
  delegated tasks keeps that graph and arms the same round-trip for recovery,
  so the announced retry path really exists: the next message resumes the graph
  and the continuation prompt asks the coordinator to re-delegate or
  `tasks.retry` the interrupted work.

### Fixed

- Starting a second `/goal` while a workflow is still open now fails with an
  actionable message naming the open graph, the number of open tasks, and how
  to proceed (reply in chat, `/tasks`, or `/tasks clear`) instead of surfacing
  the internal `graphNotMutable` runtime error. The same guard was added to the
  ACP `/goal` route.
- A `/goal` whose very first coordinator turn fails or is cancelled no longer
  leaves an empty workflow graph behind, so the startup resume menu stops
  offering "0 of 0 tasks pending" graphs. Conversely, neither the TUI nor ACP
  deletes a workflow graph that already contains delegated tasks when a later
  turn fails or is cancelled.
- Expanded file-change diffs now render Markdown, plain-text, documentation and
  unknown file types entirely in white, including wrapped continuations, instead
  of letting the first fragment inherit the muted line-number gutter color.
- Opening, closing, or first showing the terminal Chat reader now preserves the
  live Sub-Agents section across ordinary dock transitions by safely removing
  its verified old region before the status bar moves the terminal cursor and
  republishing it against the resulting layout. This also covers incoming Chat
  messages whose dock cannot be displayed; unsafe old regions are abandoned
  append-only rather than being erased from an inferred cursor position. Real
  terminal resizes still invalidate unsafe geometry.
- Pressing `Esc` during a terminal turn now interrupts delegated sub-agents for
  that session as well as stopping the main agent.
- Telegram now mirrors every visible intermediate and final response from both
  the main agent and sub-agents, including sub-agent `💬` blocks emitted before
  tool calls.
### Removed

- **Breaking:** Removed the projection of the live shared chat onto ACP. The
  ACP bridge no longer attaches a shared-chat observer on `session/new`,
  `session/load` or `session/resume`, no longer tears one down on
  `session/close`/`shutdown`, and no longer renders `agent.message` traffic as
  `session/update` notifications. ACP stays an ordinary prompt/response
  channel: it keeps streaming the selected profile's own reply as standard
  `agent_message_chunk` updates, and ACP profile selection is unchanged. The
  live shared chat remains a terminal and Telegram surface only; its core
  infrastructure (rooms, mentions, delivery, observers) is untouched.
- `/plan <goal>` now always starts with a mandatory Planner brainstorming turn,
  including for simple or apparently complete requests, so the user can confirm
  or refine scope, assumptions, behavior, or acceptance criteria before the
  final plan is produced. The initial turn now rejects an immediate final plan
  unless it comes after the Planner's question block, while preserving the
  existing chat-routed Planner delegation and follow-up flow.
- The Git summary in the terminal statusbar now refreshes as soon as a delegated
  sub-agent completes a file-mutation tool, instead of waiting for the whole
  sub-agent run to finish.
- `/plan` no longer fails with a missing structured task list when the Planner
  produced a valid final plan but the coordinator skipped the expected task
  registration. The ordered points are now derived from the final message
  itself, in the terminal TUI and over ACP alike, and only when that message is
  rigorously valid (agreed specifications, numbered implementation plan and
  explicit dependencies for every point). Malformed plans, incoherent task
  registrations and the mandatory initial Planner question turn keep being
  rejected exactly as before.

### Changed

- The sub-agent overview separates the model from its token counters with the
  same `·` divider already used between `task:` and `attempt:`, and renders the
  counters with muted `c:` / `p:` / `g:` labels and highlighted values matching
  the other metadata values.
- The statusbar mutes the `c:` / `p:` / `g:` token-counter and `d:` / `w:`
  subscription-usage labels while keeping their values in the default foreground.

### Added

- The sub-agent overview now shows each delegated agent's token counters
  (`c:` cached, `p:` prefill, `g:` generated) inline on the model row — and on
  the `agent: · model:` row in the compact presentation — so the section keeps
  the same number of rows as before. The counters use the same formatting and
  abbreviations as the statusbar; counters wait until a model row is available
  rather than adding one, and the dense and inline presentations remain one
  row per agent. Per-agent
  metrics are merged in `DirectSubAgentRuntime` with the semantics already used
  by the statusbar (partial provider updates accumulate within a turn, prompt
  counters can be retracted, a snapshot event replaces everything) through a
  single shared `DirectAgentGenerationMetrics.merging(current:update:)` helper,
  and each new turn starts a fresh accumulation instead of carrying the
  previous turn's totals forward.
- All live shared-chat messages (`agent.message`) from the active room are now
  forwarded to the linked Telegram chat, including operator-originated,
  coordinator↔agent, agent↔agent, direct multi-recipient and broadcast traffic.
  Each card shows a readable sender → recipient route; replying to a forwarded
  non-operator card with **text** answers its sender directly. A relay actor reuses the terminal's single
  shared-chat observation (no second observer) and owns its own delivery ledger,
  so a forced reattach or `/telegram off` → `/telegram on` on the same room and
  chat cannot resend a card that was already delivered. Delivery is at-most-once
  per room, chat, and message identity for as long as that binding's ledger
  lives: the ledger survives `/telegram off` → `/telegram on` and a forced
  reattach of the same pair, and is cleared when the binding changes room or
  chat, at teardown, or when its bounded history evicts the oldest entries. A
  receipt that arrives while the relay is unbound (a send started before
  `/telegram off` that answers during it) is parked in a bounded list and becomes
  routable only if the very same room and chat are re-activated; any real binding
  change or teardown discards it, so an `A → B → A` round trip cannot reopen a
  retired context. The
  Telegram Bot API offers no idempotency key for `sendMessage`, so an identity is
  marked before the HTTP call and never retried automatically. Rebinding to
  another room fences the previous binding: the outbound queue is retired and the
  rebind only returns once no card of the retired room can still be in flight,
  while re-activating the same room and chat is idempotent and keeps queued cards
  and in-flight receipts. Cards are sent as plain text without a Markdown parse
  mode and with control/bidi scalars removed, because sender names and message
  bodies are agent-authored content, and the outbound wire bound is measured in
  UTF-16 code units so hostile Unicode cannot exceed the Telegram limit or be cut
  mid grapheme cluster. Incoming updates now decode `reply_to_message`
  non-recursively, and the Telegram receipt of each card is kept in a bounded map
  that routes an agent sender to its stable participant id and the coordinator to
  its reserved destination. Routing never uses the quoted text Telegram echoes
  back; remote commands, slash commands and a resolving `@mention` keep
  precedence as decided by their own parsers, an unknown or retired card falls
  back to the ordinary prompt path, and a reply to an agent that is no longer
  active fails loudly instead of silently becoming a root prompt. Direct replies
  are text-only: a voice note that quotes a card is refused with an explicit
  message instead of being turned into a root prompt, because the reply target
  cannot be revalidated across transcription. The terminal's blocking input
  fallback forwards cards too, but it has no Telegram ingress consumer, so its
  cards and its `/telegram on` notice state that answers must be typed in the
  terminal; that fallback binds the relay when the loop starts and again at every
  `/new` or `/resume` boundary, so a room that never emits shared-chat traffic
  cannot leave the retired room bound. Forwarding is lossless: the outbound queue
  stays bounded, but a full queue suspends the producer (bounded backpressure)
  instead of discarding cards, capacity is granted in strict arrival order so
  FIFO survives the wait, and a batch or replay far larger than the queue is
  delivered completely and in order. Admission and deduplication commit in the
  same actor step, so a producer whose wait is cancelled or whose binding is
  retired marks nothing and the message stays replayable; a rebind, `/telegram
  off` or teardown wakes every parked producer with a refusal, so backpressure
  cannot deadlock the fence or deliver a stale card. A room swap (`/new`,
  `/resume`) or teardown retires the ledger, the
  receipt map and the bounded outbound worker.

### Changed

- `/plan`, `/goal`, and `/review` are now routed consistently in the terminal TUI,
  Telegram, and ACP. `/plan` and `/goal` use one Agent Core command kernel, while
  `/review` delegates read-only inspection through the configured `Reviewer`
  profile on every frontend. `/plan` supports an ephemeral multi-turn Planner
  clarification loop: question blocks do not create tasks or replace the active
  plan, normal replies return to the same Planner with output-revision fencing,
  and a new `/plan <goal>` or `/plan clear` closes and abandons the prior
  collection. Its control state is never persisted or reconstructed after a
  session restore; visible question/reply messages may remain in normal history,
  but question blocks cannot be saved as plans. ACP keeps the original command
  visible while sending only the hidden operational prompt to the model, fences
  late results by session, epoch, prompt, collection, and runner-generation
  identity, and rolls back stale history/task-graph commits. Final plans now
  require one pending, ordinal `plan-<token>-N` task per numbered point with exact
  text and dependency agreement before they can replace or approve a plan.

- Telegram now mirrors every response a turn produces — each intermediate root
  response that precedes a tool call, each completed sub-agent response, Task
  updates, authorization requests, the final response, and the file-change
  Summary — while still excluding reasoning and tool-call names, arguments, and
  results. The final response is never duplicated, and the outcome and Summary
  are delivered directly to the linked chat when progress reporting is
  unavailable.
- Long source lines in tool-rendered file changes now wrap within their existing
  single or side-by-side columns instead of being truncated, preserving line
  gutters, alignment, and colors, including when writing a new file.
- Wrapped side-by-side diff continuations now retain their code-area background
  through the added-cell padding and to the physical row edge.
- Telegram now exposes only root and delegated responses, Task updates, authorization
  requests, and the final Summary; it no longer mirrors tool-call activity.
- Sub-agent overviews now keep using the configured model binding's readable title
  after a provider reports a less-specific runtime model identifier.
- `skills.read` now accepts an optional relative `resource` within the selected
  prompt skill, resolving it without exposing absolute paths or requiring a
  filesystem tool.

### Fixed

- In app mode, the custom `_zencode/usage/subscription` notification of a
  turn can no longer overtake content the same turn had already produced and
  was still buffered: the buffer is drained first, and a buffered
  `usage_update` is emitted only after any text produced before it, so the wire
  order keeps matching the production order. This is an ordering guarantee for
  already-produced content, not a promise that the reply always precedes every
  notification. The wire format and API are unchanged.
- `agent.wait` now redraws and continuously refreshes the live Sub-Agents section
  even when the agent snapshot is unchanged when the wait begins, instead of
  showing only the blocking tool row until completion.
- Wrapped source lines in file-change tool output now preserve the syntax color
  active at each line break instead of rendering continuation fragments in the
  default foreground color.
- File mutation tool completions now show every changed source line without
  snippet limits; recognized code extensions use their matching syntax colors,
  while text, documentation, and unknown file types remain unhighlighted.
- Coordinator `agent.*` tool calls and the live Sub-Agents overview now transfer
  their shared terminal rewrite anchor in both directions across repeated calls.
  Starts, progress refreshes, and completions erase only their still-owned rows
  instead of accumulating duplicate tool and Sub-Agents sections.

- The hidden operational prompt of a Planner delegation turn is no longer
  persisted into session history, snapshots, or resumed conversations; the
  replay-required tool envelope of that turn is preserved while the visible
  Planner output replaces the coordinator prose.
- Telegram remote slash commands now accept the `@botname` suffix Telegram
  adds in group chats, and a coordinator command that completes synchronously
  (for example `/review` with nothing to review) now has its terminal output
  delivered to the linked chat instead of being dropped.
- The Telegram pairing offset can no longer regress when a long-poll batch
  returns updates out of order, which would reprocess already-seen updates;
  failures while sending advisory messages for rejected attempts also no longer
  abort the active pairing wait.
- A single grapheme cluster wider than the outbound UTF-16 budget is replaced
  by a visible ellipsis instead of an empty message Telegram would reject.

## [2.0.0] - 2026-08-26

> **Breaking release:** compared with v1.3.0, v2.0.0 removes public
> `ToolOutputDetailLevel` and the TUI output-detail toggle (`Ctrl+T`), the
> `--verbose`/`verboseLogging` and legacy logging interfaces, and the former
> contextual result payloads of `local.editFile` and `local.multiEdit`. Update
> integrations to use `ZENCODE_LOG` and the platform system log.

### Added

- Tool executions now emit secret-redacted structured records through Swift's
  system `Logger` instead of application-owned files. Records include tool and
  session data, agent identity, model, status, optional duration, and detailed
  typed error causes; delegated-agent executions carry the child's identity.
  `/tools logs` opens the platform system log viewer (Console.app on macOS).
- `/skills uninstall` now opens an interactive multi-selection menu for removing
  app-installed prompt skills. Uninstall destinations are validated against the
  app catalog roots, including symlink and containment checks, before deletion.

### Changed

- Completed sub-agent responses now render directly beneath their agent metadata,
  with every Markdown output line indented as nested agent content instead of
  resembling a coordinator response.
- `/plan` now requires the read-only Planner to produce a concise, self-contained
  functional analysis. Every numbered implementation point is a complete
  specification implementable from the plan and workspace after declared
  prerequisites, with observable behavior/flow, verified files or symbols,
  applicable constraints and edge cases, and concrete validation. It omits context
  summaries, generic background, non-pertinent sections, and detail that does not
  change implementation, using the fewest points and words that preserve
  implementation certainty. The Planner resolves necessary choices from evidence
  or asks a focused blocking question.
- Delegated sub-agent tool calls now reuse the coordinator's canonical terminal
  rows—including lifecycle status, duration, failures, and source-change diffs—
  while remaining indented inside the live Sub-Agents section. Each agent keeps
  one current tool area, replaced in place with the rest of the overview.
- Sub-agent thinking now keeps a stable `🤔 thinking…` header in the terminal
  overview and renders the currently streamed paragraph beneath it, replacing
  only that value in place when the next paragraph begins. Paragraph detection is
  independent of stream chunk boundaries (including CRLF split across deltas),
  the phase is tracked as typed state instead of a marker prefix, and the reasoning
  text is neutralized against terminal control sequences before it is rendered.
- **Breaking:** `local.editFile` and `local.multiEdit` now return fixed compact
  confirmations with only the path and replacement/edit count, not post-edit
  context or diff-like output.
- Project-memory guidance and descriptors now treat memory as a concise,
  evidence-backed journal: verified handoffs, durable decisions, blockers, and
  releases/publications are retained while transient activity, speculation, and
  raw output are excluded. Read-only memory tool surfaces now receive guidance
  that does not suggest unavailable mutations.
- **Breaking:** Removed public `ToolOutputDetailLevel` and the terminal
  output-detail toggle, including its `Ctrl+T` shortcut. Tool output now has one
  standard compact presentation.
- Terminal command completion now recognizes parser aliases and static arguments
  for `/tasks`, `/agents`, `/tools`, `/feature`, `/changes`, and `/skills`,
  including `/skills add`, `/skills uninstall`, `/tasks ls`, and `/tasks get`.
- Removed redundant compatibility and helper code across the MCP bridge, bundled
  features, Xcode tools, and shared tool models without changing public behavior.
- Decomposed the session runner, terminal render coordinator, feature process
  lifecycle, and local MCP transport into focused domain units — shared
  lifecycle/teardown primitives, typed stream-pump handlers, and per-domain
  companion files. No existing public API, wire, or persistence behavior
  changed; one new public helper, `FeatureProcessTreeSupervisor.terminateImmediately`,
  was lifted out of a private teardown path.

### Removed

- **Breaking:** Removed `--verbose`, `ZENCODE_AGENT_VERBOSE`, and the
  `verboseLogging` runtime setting, along with verbose stderr/progress, ACP
  file-log, and provider-diagnostic output. The flag is rejected.
- **Breaking:** Removed `ZENCODE_LOG_LEVEL`, `ZENCODE_LOG_FILE`, and legacy
  `ZenLoggerConfiguration.Destination.file`/`.standardError`; logging uses
  `ZENCODE_LOG` and the platform system log.

### Fixed

- Nested Sub-Agent Markdown code blocks no longer add a spurious blank row, and
  nested tables and code blocks now reserve their indentation when fitting to
  the terminal width.
- Fixed live Sub-Agents rendering losing its terminal anchor when the first
  shared-chat message makes the compact Chat header appear.
- `/tools logs` is now available while a prompt is running; other `/tools`
  invocations remain unavailable.
- Standard terminal tool output preserves its ANSI colors, compact status
  layout, source changes, and redraw lifecycle without alternate detail modes.
- The ChatGPT subscription WebSocket test server now closes its channel only
  after its response has flushed, eliminating a response-delivery race.
- End-of-turn terminal file-change summaries now remain the final section after
  pending task-graph and plan output on both successful and failed prompts.

## [1.3.0] - 2026-08-23

### Added

- Builder now exposes `feature.promote`: generated non-adopted Swift features can be
  copied transactionally into a branch of a ZenCODE Git checkout. Promotion
  performs validate/build/`--list-tools` preflight, excludes Builder manifests,
  build state, Git metadata, and symlinks, writes `feature-distribution.json`,
  updates declarative/Swift catalogs, and never commits or pushes.
- Setup gained a **Data management** subsection grouping backup export,
  backup import, and the existing remote-configuration reset (removed from
  the main menu). Export writes the whole support directory — hidden files
  and nested directories included — to a single compressed tar.gz archive;
  Import validates it completely (per-file SHA-256, traversal and symlink
  rejection, entry limits) before atomically replacing the support
  directory, with automatic rollback on failure. Backups are unencrypted
  and contain provider credentials.
  Export fails explicitly when the support directory contains a symbolic
  link, runs under the shared coordination lock for a coherent snapshot,
  and replaces an existing archive rollbackably. The import swap preserves
  the coordination lock's inode so cross-process exclusion survives the
  rename, and manifest totals use overflow-checked arithmetic.

### Changed

- Renamed the delegated task-graph command from `/workflow` to `/goal`; the old
  command is no longer accepted.
- Project `AGENTS.md` guidance is now fully manual and read-only from ZenCODE's
  perspective. When the file exists in the working directory, ZenCODE reads it
  and inserts it into the agent context, but it no longer creates, regenerates,
  materializes, or rewrites the file. `AGENTS.md` is no longer ignored by the
  repository so projects may version it intentionally.
- The setup menu moved **Features** and **Memory embeddings** from the Optional
  group to the Recommended group, so the recommended configuration steps are
  shown together before the optional integration toggles.
- File editing tools now use compact canonical `old`/`new` arguments, preserve
  consistent line endings, reject ambiguous or empty matches, and return
  bounded post-edit context with affected line ranges. Their schemas and output
  payloads are substantially smaller while retaining atomic multi-edit
  semantics.

### Fixed

- The terminal’s live **Sub-Agents** overview now replaces its existing owned
  rows when a new delegation wave arrives, avoiding duplicated stale sections.
- Messages written by the terminal operator remain visible in the shared-chat
  reader but no longer increment, shift, or consume the unread-message marker.

### Removed

- Removed the `/agents-md` command and its legacy `/make-agents` alias, including
  the dedicated model turn, restricted tool allowlist, and write
  post-condition tracking. **Migration:** create or edit the project
  `AGENTS.md` manually; ZenCODE will apply it automatically when it is present
  in the working directory. The separate global `~/.zencode/AGENTS.md` behavior
  is unchanged.
- Removed the public `ProjectContextFileService` APIs that created, regenerated,
  or materialized context files; the service now exposes read-only project
  context loading.

## [1.2.6] - 2026-08-20

### Changed

- ACP and agent session lifecycle state is now isolated by session and backend
  generation: stale work is fenced during rebuild, close, reset, and shutdown,
  while authorization handlers, prompt-skill providers, snapshots, and
  task-graph observers are cleaned up with their owning session. Prompt
  reservations remain held until the final ACP result is sent.
- ACP session refresh preserves session revisions, context-window limits, and
  generation-parameter overrides; task-bound sub-agents receive a restricted
  `tasks.update` schema, and OpenAI tool payload generation requires an explicit
  session scope.
- Terminal overview rendering now keeps actor-confined state in dedicated value
  types, clears stale delegated rows, respects display width and CommonMark
  ordered-list limits, and mirrors only task-graph overviews to Telegram;
  high-frequency sub-agent snapshots remain terminal-only.
- Direct Anthropic requests now share subscription thinking capability and
  payload rules, while model catalog URLs preserve configured base paths and
  query items.
- MCP local transports share bounded stream-pump and process-tree lifecycle
  handling, drain buffered output before teardown, and keep Figma endpoint
  ownership in its standalone feature.
- Session prompt composition now centralizes shared workflow, memory, agent, and
  project-context guidance, avoiding duplicate legacy Developer instructions and
  redundant active-plan policy. The generated global `AGENTS.md` template keeps
  only the additional Xcode-specific guidance.

### Fixed

- Provider thinking authorization again honors known manifest options while
  preserving `.enabled` for effort-level dialects and unknown capabilities.
- Task-graph checkpoint state is reset when sessions are discarded or recreated,
  so saving after deleting all plans no longer fails with a stale checkpoint.
- ChatGPT browser sign-in no longer hangs when the local callback port is
  unavailable: it falls back to manual authorization-code input.
- SSE streams now enforce post-head idle timeouts, bound line and event
  accumulation, handle bare CR delimiters across chunks, and report typed
  parsing failures instead of stalling or growing without limit.
- ACP diagnostics are filtered consistently and empty tool results omit empty
  content blocks; terminal thought and Markdown rendering handles structured
  content without hard wrapping.
- The shared-chat reader overlay no longer paints over the live Sub-Agents
  section: expanding the Chat box now relinquishes the section's owned
  terminal rows before the status bar redraws, and ACP lifecycle checks no
  longer await synchronous state.
- Application-provided system prompts now receive the same dynamic `AGENTS.md`,
  delegatable-agent roster, memory-tool policy, and task-workflow context as
  standard sessions, so exposed delegation and memory tools always have the
  profile bindings and usage rules they require.

### Security

- Destructive tool authorization now applies before feature-owned alias dispatch,
  renders consent arguments with lossless shell quoting, and keeps per-session
  permission decisions isolated and evicted on close and shutdown. Task
  cancellation without an explicit session is rejected, and ambiguous
  tool-selection prefixes no longer resolve silently.
- WebTools now rejects loopback, private, link-local, metadata, multicast,
  reserved, local, and ambiguous numeric destinations on requests, redirects,
  and main-frame navigation. Jira credential-bearing requests require HTTPS and
  exact same-origin redirects.
- Saved-session indexes are created and read with private file and directory
  permissions, harden legacy modes, and reject destination symlinks; MCP logs
  redact sensitive environment values and invalid OAuth metadata URLs fail
  closed.

## [1.2.5] - 2026-08-17

### Added

- Telegram sessions can now manage tasks and sub-agents, mirroring task-graph
  activity as overviews while keeping high-frequency sub-agent snapshots in the
  terminal only.
- Saved plans gained a full lifecycle: completed live plans are mirrored into
  the library, `/plan list` reviews them with short ids, and `/plan delete`
  removes exact or unique-prefix targets.
- Optional features are validated in CI through a generated per-feature
  matrix, and the installers share hardened support helpers with an explicit
  Swift 6.3+ toolchain check and pinned per-feature lockfiles.

### Changed

- Provider thinking configuration is resolved from explicit settings and
  model metadata instead of streaming heuristics, and `/setup` only offers
  thinking for models that support it.
- Anthropic message encoding, stream accumulation, and thinking-block handling
  moved into dedicated transport components as part of the provider rework.
- Memory engine persistence was reworked with graph versioning, transactional
  saves, entry deduplication, and read-only search, with project-context write
  contracts covered by dedicated tests.
- Behavior-preserving refactoring removed dead code and deduplicated helpers
  across Remote, Telegram, TUI, and the session orchestrator.

### Fixed

- Feature processes are signalled across their whole process tree, so
  terminating a feature job no longer leaves orphaned children.
- Sub-agent tool calls render correctly in compact terminal output.

## [1.2.4] - 2026-08-13

### Changed

- Remote model discovery now queries each configured OpenAI-compatible provider
  directly, while OpenRouter metadata is merged separately when available to
  preserve context-length and thinking-capability details.
- Shared JSON, hashing, direct-tool argument parsing, and network-error helpers
  replace duplicated compatibility layers, removing obsolete runtime code while
  preserving existing public behavior.

### Fixed

- Task-bound sub-agents now receive accurate `tasks.update` guidance and can
  report progress without attempting lifecycle mutations owned by the runtime.
- Non-streaming HTTP requests now retain their timeout through complete body
  consumption, follow bounded redirects safely, and strip sensitive headers on
  cross-origin redirects.
- Remote model selection keeps provider results authoritative while enriching
  matching entries with OpenRouter metadata without exposing provider API keys.

## [1.2.3] - 2026-08-11

### Changed

- `tasks.create` and `agent.create` system-prompt guidance and tool descriptors
  now use a single canonical payload shape, producing more consistent task-graph
  and delegation instructions across `/plan`, `/workflow`, and `/review`.
- Compact tool rendering in the terminal handles sub-agent tool calls more
  cleanly, with improved rendering for delegated agent activity.
- The shared-chat reader (`Ctrl+Y`) now opens at the first unread message instead
  of the latest, so new messages are immediately visible.

### Fixed

- A session turn lease (`AgentSessionTurnLease`) now serializes concurrent turn
  requests to the session runner, preventing overlapping turns from corrupting
  coordinator state.
- ChatGPT subscription WebSocket pool and task race conditions are resolved: the
  pool tears down HTTP connections deterministically, and WebSocket task
  cancellation can no longer leak or double-fire.
- The MCP tool runtime now fences install-generation boundaries, preventing
  interleaved feature installations from corrupting the runtime.
- Terminal redraw glitches during sub-agent delegation are fixed: the render
  coordinator no longer leaves stale frames when agent status changes.
- Shared-chat unread counts are now computed correctly when the reader is
  reopened after new messages arrive.
- A timing-dependent test (`readBridgeAbandonsOnTimeout`) is stabilized with a
  wider margin between the bounded timeout and the simulated slow read.
- A flaky HTTP transport test (`chatGPTHTTPFallbackDoesNotRetryCallbackFailure`)
  is stabilized: the local test server now sends an explicit HTTP `.end`
  terminator before closing the channel, preventing a transport-level close from
  racing ahead of the final body chunk.

## [1.2.2] - 2026-08-10

### Added

- A transient `Chat` reader is now available in the terminal for live shared-chat
  messages. `Ctrl+Y` opens or closes it (`Ctrl+O` also works where supported),
  with compact total/unread counts and expanded message navigation; entries stay
  out of the main transcript.

### Changed

- Shared-chat messages delivered while the coordinator or a delegated agent is
  already working are injected into the next tool result so the recipient can
  reply immediately and resume its current turn. Idle and standby recipients
  retain queued delivery, with a lossless fallback when no further tool call is
  made.
- Task-graph summaries now show total and color-coded status counts, use
  terminal-safe plain text outside ANSI output, and present more compact task
  details.

### Fixed

- Terminal shared-chat observations now reconnect after an unexpected
  non-cancelled stream end or backend replacement, while bounded retries avoid a
  hot loop when an empty stream repeatedly closes.
- Operator messages to `@coordinator` now wake shared-chat processing immediately
  instead of waiting for the safety poll.
- Terminal escape and OSC sequences, including multiline and unknown payloads,
  are drained safely instead of leaking bytes into prompt input.

## [1.2.1] - 2026-08-09

### Fixed

- Coordinator-originated `agent.message` traffic now wakes shared-chat
  transcript observers immediately. Direct coordinator→sub-agent messages no
  longer depend on the periodic safety poll before their blue terminal card (or
  ACP update) is emitted.
- The terminal `@` autocomplete no longer shows only `@coordinator` and `@all`
  when agents are live. The input panel now pulls the current shared-chat roster
  while a mention token is being edited, instead of depending solely on roster
  notifications, which the bounded terminal queue evicts first and which the
  coordinator published only on a roster-signature change. A dropped roster
  event is now also re-published on the next coordination poll, and `/agent` no
  longer clears the mention entries from the panel catalogue.
- Live shared-chat messages are now rendered by ACP clients. A sub-agent that
  reports through `agent.message` reaches the ACP host as a standard
  `agent_message_chunk` instead of being visible only in the terminal UI. The
  renderer is attached once per session incarnation, is kept in a bridge-scoped
  registry so no session-state rebuild (prompt refresh, `@agent` routing,
  `set_model`) can silently drop it, is attached after a `session/load` history
  replay so transcripts are never interleaved, skips operator traffic the client
  already displays, and is awaited to quiescence by `session/close` and
  `shutdown`.

## [1.2.0] - 2026-08-09

### Added

- Project memory now uses a durable, per-workspace graph outside the working
  tree. Existing `MEMORY.md` content is imported lazily and left untouched,
  while graph mutations are persisted atomically.

- Automatic memory recall is enabled by default: relevant project facts are
  injected transiently into main and delegated turns without entering
  conversation history, snapshots, or prompt cache keys. Retrieval uses local
  BM25 by default; optional endpoint-based embeddings add semantic ranking and
  are configured from `/setup`.

### Changed

- The terminal `@` autocomplete now builds display labels and routing IDs from
  one live participant snapshot. Departed agents are removed from handle
  resolution immediately, while their aliases remain reserved against reuse;
  returning instances with the same stable ID recover their original route.

- Replies from a delegated agent to a direct human-operator message now use the
  dedicated `agent.message` destination `operator` instead of being routed to
  the coordinator. Operator replies remain visible through the transient room
  transcript and never enter the coordinator mailbox. If a provider completes
  that direct conversational turn without calling `agent.message`, its final
  output is delivered to `operator` as a non-duplicating runtime fallback.

- Shared chat delivery is now serialised in each recipient's work loop instead
  of tied to a tool call. The inline-delivery mechanism that appended live
  messages to the result of the next tool boundary has been removed: every
  message — to an idle, running or standby agent — is drained from the bounded
  mailbox and queued as a prompt, so the reply is the next turn of that agent,
  independent of any future tool call. This fixes the case where a standby agent
  never replied because it had no tool to execute. A message is never lost or
  delivered twice, and the coordinator room drains its mailbox even while busy
  (pending batch shown to observers, synthetic turn held back until the room goes
  idle and re-armed at turn end).

- The blue shared-chat message card now reliably reaches every active observer
  within the transcript bound. The coordinator replays the bounded room
  transcript to each newly attached observer, shared-chat messages are never
  dropped from the terminal event queue (backpressure instead of eviction), and
  the TUI deduplicates by message id.

- `@` autocomplete now lists active agents by readable handles derived from
  their display names (`@dev`, `@code-reviewer`) via an actor-isolated mention
  catalogue, instead of opaque `@agent-Base64` blobs. Routing always resolves
  back to the stable participant id; aliases are never recycled within a session,
  duplicate names get numeric suffixes, and the legacy `@agent-Base64` spelling
  remains accepted for backward compatibility.

## [1.1.4] - 2026-08-07

### Added

- Live messages (`AgentSharedChat`): while sub-agents are active, the human
  operator, the coordinator LLM, and the agent instances share a bounded,
  in-memory chat room. From the terminal, `@coordinator` messages the live
  coordinator, `@all` broadcasts to the coordinator and every active agent, and
  the `@agent-…` handle addresses one instance directly. The `agent.message` tool
  exposes the same destinations (`direct`, `coordinator`, `peers`, `all`); direct
  messages wake idle recipients immediately. Every reply travels back through the
  same chat via `agent.message`: both the coordinator and delegated agents are
  instructed that ordinary model output is not part of the chat, so any reply to
  a chat message must be sent through `agent.message` regardless of the sender.
  The chat is transient and never written to a session snapshot or task
  checkpoint.

### Changed

- Runtime prompt composition now separates the cacheable static system prefix
  from the dynamic user context: working directory and response language stay in
  the static prefix, while workflow/task graph, agent roster, and memory travel
  in the dynamic initial message preserved across snapshot restore and
  conversation compaction.

## [1.1.3] - 2026-08-05

### Changed

- `agent.create` now advertises only the canonical batch payload
  `{"agents":[...]}`, where every item carries an explicit `profile` and a
  `binding:<id>` model reference. Delegation no longer falls back to a profile's
  default binding: the model must pick an authorized one from the delegatable
  roster. Legacy root fields and aliases stay input-compatible but are no longer
  model-visible, and conflicting aliases are rejected.
- Sub-agent routing resolves profiles and bindings against a consistent
  `settings.json` snapshot, validating model, provider, capability, and
  authentication before a task is claimed. The resolved provider, model, key, and
  generation parameters are handed to the child backend instead of being looked
  up a second time, so the effective provider cannot change between validation
  and backend creation.
- The TUI command that authors project guidance is now `/agents-md`. It asks the
  model to inspect the current working directory and create or update its
  `AGENTS.md` without assuming a project type. The former `/make-agents` name
  keeps working as a hidden alias.
- Custom ACP extensions are namespaced: `model/preload` and `session/set_model`
  are now `_zencode/model/preload` and `_zencode/session/set_model`.
- ZenCODE-specific data moved out of standard ACP fields and into the `_meta`
  extension object. The model catalog returned by `initialize` and `session/new`
  is now `_meta.models`, and the `rawInput` carried by `tool_call` updates and
  permission requests is now `_meta.rawInput`.
- Subscription usage is delivered as an immediate custom
  `_zencode/usage/subscription` JSON-RPC notification instead of a
  `subscription_usage_update` session update that did not satisfy the ACP
  `usage_update` schema. Context-window usage keeps using the valid
  `usage_update` with `used`/`size`.

### Added

- `/agents-md` verifies its own post-condition against the turn's tracked file
  changes. When the turn ends without creating `AGENTS.md`, or leaves an existing
  file untouched, ZenCODE reports it instead of returning silent success.

### Removed

- The modal `Ctrl+R` reverse history search was removed from the prompt editor,
  together with its panel hints and help text. Ordinary history recall with the
  arrow keys is unaffected.

### Fixed

- Session shutdown waits for in-flight prompt tasks before flushing, closing a
  race at session close.
- Restoring a single task graph preserves the other graphs of a multi-graph
  session, and installing the task orchestrator is idempotent under its exclusive
  ownership guard.
- Optional-feature installations are serialized per feature ID, so concurrent
  requests for the same feature no longer interleave.
- Agent settings are loaded without a stale cache and mutated under
  cross-process exclusive coordination, so delegation cannot run against an
  outdated `settings.json` snapshot. The persisted JSON format is unchanged.

### Security

- Error messages rendered by the ChatGPT OAuth callback server are HTML-escaped,
  and the OAuth `state` parameter is now required when a callback URL is pasted
  manually.
- Sensitive environment values (token, secret, auth, key, password) are redacted
  in MCP bridge logs.
- Timeout input is validated at the optional-feature installation entry point,
  and a force-unwrapped URL construction in the MCP browser OAuth configuration
  was replaced with a guarded failure.

## [1.1.2] - 2026-08-05

### Changed

- Expanded tool blocks now syntax-highlight the `parameters` JSON with the same
  palette used for fenced code blocks in chat: keys, strings, numbers and
  literals keep their classic colors while punctuation and indentation stay on
  the neutral parameter gray. Raw multi-line string bodies rendered inside a
  `"""` block remain flat, so prose is never tokenized as data.
- Prompt editing now follows the Emacs/readline conventions so that motion works
  on keyboards without `Home`/`End` keys: `Ctrl+A`/`Ctrl+E` move to line
  start/end, `Ctrl+B`/`Ctrl+F` move by character, `Ctrl+P`/`Ctrl+N` move by
  line or history entry, and `Alt+<`/`Alt+>` jump to the start/end of the whole
  draft. Escape sequences prefixed by a second `ESC` (macOS terminals that send
  `Option` as `Meta`) are decoded as Alt-modified keys, so `Option+←/→` performs
  word motion there.
- The `local.exec` access-mode toggle moved from `Ctrl+A` to `Ctrl+G`, freeing
  the standard line-start binding. Panel hints, `/help`, and `Docs/zen.md` list
  the current shortcuts.
- Release builds of `zen` now strip local symbols before the binary is verified,
  archived, or installed. CI, the release workflow, and both install scripts run
  `strip -u -r` on macOS and `strip --strip-all` on Linux, and optional Swift
  features are stripped with `strip -S` after a successful release build.

## [1.1.1] - 2026-08-03

### Added

- Persistent process support for optional features (`FeaturePersistentProcess`
  and `FeaturePersistentService`): compatible features such as Xcode tools can
  now reuse one long-lived session-scoped process instead of spawning a new one
  per invocation.

### Changed

- Prompt input field rewritten with a new `TerminalPromptEditor`, inline
  autocompletion, refined key handling, panel layout, and history navigation.

### Fixed

- Xcode tools now reuse one session-scoped feature process and MCP bridge for
  discovery and invocation, so Xcode consent is requested once per ZenCODE
  session instead of once per tool call.
- `zen --doctor` diagnostics corrected; unused agent-runtime and ACP
  configuration fields removed.

## [1.1.0] - 2026-08-02

### Added

- `/plan save` persists the active plan, or the latest non-empty assistant
  response, in the project task-graph plan library; `/plan load` restores the
  latest save as an unapproved plan in a session without an active plan and
  never resumes old execution state.
- Agent profiles now have a backwards-compatible `readOnly` setting that
  centrally removes mutable catalog-owned core tools. Existing manifests decode
  a missing value as `false`; the default Planner and Reviewer enable it.
- Task-graph checkpoints can carry optional saved-plan metadata while remaining
  compatible with existing schema-1 checkpoints.

### Changed

- Delegated agents now derive their tool grant exclusively from a selected,
  configured profile, and the model-visible workflow policy prefers suitable
  sub-agents for non-trivial, independently scoped work. **Migration:**
  `agent.create` now requires `profile` (or `agent`) and rejects request-level
  tool overrides such as `toolNames`; configure the required tools on the
  profile instead.
- Conversation compaction now uses provider-aware prompt budgets, preserves a
  larger useful suffix and bounded summaries, accounts for transport overhead,
  and applies conservative retry targets after context-window failures.
- Xcode feature descriptors now direct models to prefer applicable Xcode tools
  over shell, filesystem, search, SwiftPM, or `xcodebuild` alternatives.
- Terminal presentation now uses centralized semantic styling for thinking,
  tools, sub-agent activity, status, Markdown, and permission dialogs, with
  tool output visually attenuated without dimming model responses.

### Fixed

- Concurrent ACP prompts now share one in-flight runtime-backend preparation;
  actor reentrancy during asynchronous backend hydration can no longer invoke
  the backend factory multiple times for the same runner.
- Read-only agents assigned to a task retain `tasks.update` for attempt progress
  and lifecycle reporting, while `tasks.create`, `tasks.retry`, `tasks.cancel`,
  and other mutating core tools remain restricted.
- `/telegram on` can attach an already-running local turn to Telegram and keeps
  progress reporting synchronized when Telegram is enabled or disabled during
  generation.
- Voice transcription handling, terminal first-row and streamed-thinking
  rendering, sub-agent activity presentation, and related color consistency.
- Context compaction edge cases across shared runtime, ChatGPT, and Anthropic,
  including tiny transcripts, impossible budgets, provider payload inflation,
  cache invalidation, and retry convergence.

## [1.0.11] - 2026-08-01

### Added

- Native Linux arm64 CI and release artifacts alongside the existing Linux
  x86_64 builds, providing downloadable binaries for ARM servers and devices
  such as Raspberry Pi.

### Changed

- Interactive setup is now part of `ZenCODECore`: first-run setup opens
  automatically when required, `/setup` rebuilds the runtime and restores the
  active conversation, and setup tests now live with the Core test target.
- Expanded tool parameter JSON and metadata values now reuse the peach-orange of
  compact tool values instead of medium gray, keeping both presentation modes
  visually consistent while preserving the orange-title-over-content hierarchy.

### Removed

- The separate public `ZenCODESetup` product and target. Setup APIs such as
  `ZenCODESetupRunner` are now exported by `ZenCODECore`.

### Fixed

- A detailed in-progress tool block that exactly filled the scrolling region
  scrolled its title past the top margin before completion could replace it,
  leaving a stale hourglass copy in the transcript beside the completed result.
  The rewriteable row capacity now reserves the cursor row needed after the
  block's terminating newline.

## [1.0.10] - 2026-07-31

v1.0.9 was tagged but never published: its Linux release gate failed on the
flaky test fixed below, so no release assets were produced for that tag.

### Added

- Downloadable macOS arm64 and Linux x86_64 binaries from successful CI runs,
  retained as workflow artifacts for 30 days. Verified tag builds also publish
  versioned archives and SHA-256 checksums as persistent GitHub Release assets.
  This is the first release whose assets are actually published, see the fix
  below.

### Fixed

- Release workflow now publishes the verified binaries it builds. The release
  gate ran the test suite in parallel, which could park Foundation's
  process-global lifecycle state and stall the step until the job timeout, so
  the archive, upload, and publish steps were skipped and every GitHub Release
  from v1.0.0 to v1.0.8 was created without assets. The gate now matches CI with
  `swift test --no-parallel`, and its timeout allows for the clean, uncached
  build it performs.
- Removed an unsupported `timeoutSeconds` argument from the `feature.build`
  invocation in `SwiftFeatureManagementTests`.
- Flaky ACP concurrency test `concurrentACPPromptsReserveTheSessionExactlyOnce`,
  which dispatched both prompts and opened the completion gate without waiting
  for the first prompt to reach the backend. Because `Task` does not start its
  body synchronously, a slow runner could let the first prompt finish and
  release its reservation before the second one began, so no rejection was
  recorded. The test now pins the first prompt with the same `startGate` used by
  the other lifecycle tests in the suite, making the reservation contention
  deterministic.

## [1.0.8] - 2026-07-30

### Changed

- `xcode-tools` is now a fully self-contained macOS-only optional package. The
  former root `XcodeToolsFeature` library product was removed: its MCP bridge
  discovery and policy, request compatibility normalization, workspace matching,
  execution, presentation, and tests now live entirely in the package-local
  implementation. The root graph exports no Xcode feature product, `ZenCODECore`
  imports no Xcode implementation module, and Linux builds no longer compile
  Xcode runtime metadata or compatibility shims (removed
  `LinuxXcodeToolCompatibility`).
- Telegram runtime files reorganized out of `ZenCODETUI` into
  `Sources/ZenCODECore/ZenCODE/Telegram`, with the `TerminalChat+Telegram`
  adapter moved under `Chat/Telegram`, keeping terminal presentation separate
  from the Telegram runtime.
- Simplified the direct MCP tool runtime (`DirectMCPToolRuntime`), the direct
  tool executor, the memory service, and tool-selection presentation across the
  root package.

### Fixed

- Optional-feature upgrade and installation from setup: bounded installation
  diagnostics and logging, executable resolution validation, and feature
  management rendering across `SwiftFeatureOptionalInstallation`,
  `SwiftFeatureManagementTools`, `SwiftFeatureRuntimeValidation`, and the setup
  runner.
- Linux test compatibility for the bundled-feature catalog parity suite.

## [1.0.7] - 2026-07-30

### Added

- New optional macOS feature package `desktop-tools` (`desktop.run`): typed
  desktop control covering permission/system inspection, app and window
  enumeration, PNG screenshots attached to the model's multimodal context,
  pointer/keyboard/clipboard input, and app/window management. It is installed
  on demand like every other optional package, never executes caller-supplied
  shell or AppleScript code, and is not offered on Linux.

### Fixed

- Startup task recovery now skips checkpoint scanning and its interactive
  selection when `zen` runs in `--acp` mode, preserving JSON-RPC-only I/O.

### Changed

- Optional Swift features are now standalone SwiftPM packages under
  `Sources/Features` rather than executable products in the root package or
  files installed beside `zen`. The installer removes the legacy
  `zen-features/` directory, preserves a source checkout, and offers on-demand
  installation through `zen --install-features`; selected packages are built as
  Builder-compatible local features in `~/.zencode/features/<id>/`.

## [1.0.6] - 2026-07-29

### Added

- Startup recovery for incomplete task graphs. Interactive sessions now scan
  the current project for unfinished work and present it in the same orange,
  scrollable picker used by setup. Operators can resume a graph, start fresh
  without changing saved work, or mark obsolete graphs with `[x]` and delete
  them selectively.
- Exact-graph recovery semantics: a startup choice is resolved by
  `sessionID + graphID`, and the selected graph is made active/current and
  persisted before the model backend starts. Other graphs in the same
  checkpoint are preserved, while superseded active graphs are archived.
- Declarative tool-presentation metadata shared by direct tools, MCP tools, and
  Swift Features, including structured titles, locations, arguments, statuses,
  and change summaries.
- Expanded Browser feature observability, including bounded console and network
  diagnostics with filtering and redaction.

### Changed

- Tool output rendering now uses the shared presentation contract across the
  compact and expanded TUI views, ACP updates, bundled features, and delegated
  tools, with clearer orange-family hierarchy and parameter formatting.
- ChatGPT subscription sessions now prefer Responses WebSockets for the root
  session, retry replay-safe transient failures within a bounded budget, and
  fall back to HTTP/SSE for the remainder of the logical session when the
  WebSocket path is unavailable. Delegated sessions start directly on
  HTTP/SSE to avoid accumulating long-lived connections.
- Telegram turn reporting and permission handling now preserve tool-call order,
  accumulate assistant content cleanly, and provide richer inline progress
  without duplicating the final response.

### Fixed

- Task recovery no longer restores whichever graph happened to be current when
  an old checkpoint was written. The exact graph selected by the operator is
  now authoritative, including when one previous session contains multiple
  incomplete graphs. Persisted active attempts are marked `interrupted` and
  their tasks become `blocked` instead of being assumed to still be running.
- ChatGPT WebSocket lifecycle, continuation parsing, connection fallback, and
  close handling across transport resets and replay-safe retries.
- Anthropic subscription thinking-block accumulation and thinking payload
  handling across streamed responses.
- Expanded tool rendering, active-tool selection, tool-name normalization, and
  related Linux build compatibility.

## [1.0.5] - 2026-07-28

### Fixed

- ChatGPT prompt-cache persistence crash: persisted cache keys now use a
  compact SHA-256 hash of a canonical session-identity encoding instead of
  embedding the full system prompt. The previous reversible representation
  could grow to tens of kilobytes per session and, with hundreds of sessions,
  exceed macOS's 4 MiB `UserDefaults` limit. Added bounded storage with LRU
  eviction, value validation, legacy-format migration, and a dedicated
  mutation lock.
- `MCPFeatureConfiguration` protocol dispatch crash: `makeExecutor`,
  `toolNamePrefix`, and `descriptionPrefix` are now protocol requirements with
  dynamically dispatched defaults, replacing the statically dispatched
  `fatalError` default that trapped even when a conformance supplied its own
  implementation.

### Changed

- Telegram progress reporting: the turn reporter now accumulates assistant
  content and emits tool-call messages inline, replacing the previous stream
  of separate system messages (turn started, voice received, transcription
  ready, file-change summary). The final response is delivered once on
  completion, reducing notification noise.

## [1.0.4] - 2026-07-27

### Fixed

- ChatGPT prompt-cache routing: separated the canonical `prompt_cache_key`,
  now persisted by session identity, from the rotating WebSocket session ID
  that changes after compaction, failure recovery, or stream-interruption
  replays. The cache key no longer rotates on transport resets, so prompt
  caching survives continuation replays and connection failures.
- Prompt-skill tools (`skills.list`, `skills.read`) in delegated sub-agents:
  the parent session's prompt-skill tool provider is now propagated to each
  sub-agent, keeping the intrinsic skill selection always-on at every
  delegation depth.

### Changed

- Broad internal refactoring across the MCP transport codec and clients, the
  browser CDP feature layer, the ACP bridge and update pipeline, the remote
  generation and subscription clients, the SwiftNIO HTTP/SSE/WebSocket
  transport, and the terminal input and rendering layer.

## [1.0.3] - 2026-07-27

### Added

- Continuous integration workflow running the full build, test, and release
  gate on macOS 26 and Ubuntu 24.04 with Swift 6.3.
- Release verification workflow enforcing the strict `vX.Y.Z` tag contract
  against `ZenPackageMetadata.version`.
- Contribution, security, and changelog documents plus issue and pull request
  templates.

### Changed

- Expanded project documentation.

### Fixed

- Linux CI deadlock in `FeatureProcessRunner`: Foundation's global process
  reaper could suppress a child's terminationHandler after SIGKILL, hanging the
  cooperative thread pool and cascading test timeouts; added a bounded reaping
  fallback and an explicit exit monitor.
- Cross-platform Xcode MCP candidate detection on Linux, replacing the no-op
  shim that misclassified ACP-provided servers.
- `exec.job` tool handling.

## [1.0.2] - 2026-07-26

### Changed

- New rendering for the sub-agents section.
- Improved rendering of agent model bindings.

### Fixed

- `swift-tools-feature` test handling and related layout issues.

## [1.0.1] - 2026-07-25

### Added

- Session language setup and an editing-files renderer.
- New prompt-skills management.

### Changed

- Complete `TerminalChat` isolation and a lifetime token for the NIO transport.

### Fixed

- Anthropic thinking-effort handling.
- `upgradeRejected` handling in the ChatGPT WebSocket transport.
- ChatGPT model selection.
- Installer and Linux build issues.
- Tool authorization handling.

## [1.0.0] - 2026-07-24

First stable release.

### Added

- Native-Swift coding agent for the terminal and ACP, distributed as a single
  compiled binary with no Node runtime.
- Provider-agnostic generation: any OpenAI-compatible endpoint, plus browser
  sign-in with an existing ChatGPT or Claude subscription.
- Cross-platform SwiftNIO HTTP/SSE/WebSocket transport shared by macOS, Linux,
  and Windows via WSL.
- Agentic workflows with a dependency-aware task graph (`/plan`, `/workflow`,
  `/review`) and capability-based delegation to sub-agents.
- `/bindings` command for agent model bindings.
- Granular `/tools` selection with file-change tracking and `/undo`.
- Dynamic Swift Features as durable tools, including bundled search, web,
  browser, Git, Swift, and Xcode feature executables.
- Selectable prompt skills, installable from GitHub or a local folder.

### Changed

- Removed local inference in favor of remote providers.
- Removed the dedicated Xcode agent profile.

[Unreleased]: https://github.com/gerardogrisolini/ZenCODE/compare/v13.0.0...HEAD
[13.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v12.1.0...v13.0.0
[12.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v12.0.0...v12.1.0
[12.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v11.1.0...v12.0.0
[11.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v11.0.0...v11.1.0
[11.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v10.2.0...v11.0.0
[10.2.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v10.1.1...v10.2.0
[10.1.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v10.1.0...v10.1.1
[10.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v10.0.0...v10.1.0
[10.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v9.1.1...v10.0.0
[9.1.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v9.1.0...v9.1.1
[9.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v9.0.0...v9.1.0
[9.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v8.1.0...v9.0.0
[8.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v8.0.3...v8.1.0
[8.0.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v8.0.2...v8.0.3
[8.0.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v8.0.1...v8.0.2
[8.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v8.0.0...v8.0.1
[8.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v7.0.1...v8.0.0
[7.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v7.0.0...v7.0.1
[7.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.3.3...v7.0.0
[6.3.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.3.2...v6.3.3
[6.3.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.3.1...v6.3.2
[6.3.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.3.0...v6.3.1
[6.3.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.5...v6.3.0
[6.2.5]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.4...v6.2.5
[6.2.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.3...v6.2.4
[6.2.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.2...v6.2.3
[6.2.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.1...v6.2.2
[6.2.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.2.0...v6.2.1
[6.2.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.1.3...v6.2.0
[6.1.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.1.2...v6.1.3
[6.1.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.1.1...v6.1.2
[6.1.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.1.0...v6.1.1
[6.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.0.1...v6.1.0
[6.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v6.0.0...v6.0.1
[6.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v5.0.2...v6.0.0
[5.0.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v5.0.1...v5.0.2
[5.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v5.0.0...v5.0.1
[5.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v4.1.0...v5.0.0
[4.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v4.0.2...v4.1.0
[4.0.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v4.0.1...v4.0.2
[4.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v4.0.0...v4.0.1
[4.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v3.2.0...v4.0.0
[3.2.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v3.1.0...v3.2.0
[3.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v3.0.1...v3.1.0
[3.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.4.0...v3.0.0
[2.4.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.6...v2.4.0
[2.3.6]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.5...v2.3.6
[2.3.5]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.4...v2.3.5
[2.3.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.3...v2.3.4
[2.3.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.2...v2.3.3
[2.3.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.1...v2.3.2
[2.3.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.3.0...v2.3.1
[2.3.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.2.0...v2.3.0
[2.2.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.8...v2.2.0
[2.1.8]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.7...v2.1.8
[2.1.7]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.6...v2.1.7
[2.1.6]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.5...v2.1.6
[2.1.5]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.4...v2.1.5
[2.1.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.3...v2.1.4
[2.1.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.2...v2.1.3
[2.1.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.1...v2.1.2
[2.1.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.1.0...v2.1.1
[2.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.3.0...v2.0.0
[1.3.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.6...v1.3.0
[1.2.6]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.5...v1.2.6
[1.2.5]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.4...v1.2.5
[1.2.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.3...v1.2.4
[1.2.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.1.4...v1.2.0
[1.1.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.1.3...v1.1.4
[1.1.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.1.2...v1.1.3
[1.1.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.1.1...v1.1.2
[1.1.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.11...v1.1.0
[1.0.11]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.10...v1.0.11
[1.0.10]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.8...v1.0.10
[1.0.8]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.7...v1.0.8
[1.0.7]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.6...v1.0.7
[1.0.6]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.5...v1.0.6
[1.0.5]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.4...v1.0.5
[1.0.4]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.3...v1.0.4
[1.0.3]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.2...v1.0.3
[1.0.2]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/gerardogrisolini/ZenCODE/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/gerardogrisolini/ZenCODE/releases/tag/v1.0.0
