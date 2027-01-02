# ZenCODE for macOS

A native SwiftUI app that replicates the terminal chat of `zen` in a window,
with Liquid Glass and the colors of the terminal UI. It runs the same chat
sessions as `zen`: the same models, agents, tools, skills, plans, goals, and
tool consent, read from the same settings. It is a host app of the public Chat
API (see [embedding.md](embedding.md)), kept in this repository as the
standalone SwiftPM package `Sources/ZenApp`.

## Requirements

- macOS 26 and the Swift 6.4 toolchain that the project requires (see the
  [project README](../README.md)).
- ZenCODE configured by `zen --setup`. The app reads the settings, the
  provider keys, and the saved sessions from the support directory that `zen`
  writes
  (`~/.zencode`, or the directory in `ZENCODE_SUPPORT_DIRECTORY`; see
  [zen.md](zen.md)). The API keys and sign-ins are in the secret store of the
  system (see
  [Saved API Keys and Sign-ins](zen.md#saved-api-keys-and-sign-ins)). `ZenCODE.app`
  is not the same program as `zen`, so macOS may ask for the password of your
  login keychain the first time the app reads them: choose **Always Allow**.
  When the app cannot read them, its window says why. It has no setup of its
  own: run `zen --setup` once in a terminal to configure ZenCODE. When ZenCODE
  is not configured, `zen --ui`
  does not open the app and does not start the setup: it stops with
  ``ZenCODE is not configured. Run `zen --setup` to configure it, then start zen
  again.`` and exit status 1. If the app itself finds no configuration (for
  example when it is started with `swift run`), the window says that ZenCODE
  is not configured and asks you to run `zen --setup` in a terminal, then to
  start the app again.
- The app is not sandboxed. It has the access of the user who starts it, as
  `zen` does, so the workspace access of the Chat API is granted without
  asking. The commands of `local.exec` that you did not approve are the
  exception: as in the terminal, they run in a
  [command sandbox](zen.md#command-sandbox) that limits what they write and
  takes their network away.

## Run and build

On macOS, `zen --ui` opens the app on the current folder. The app runs as one
instance with one window, which holds the sessions of every project:

```bash
cd /path/to/your/project
zen --ui
```

The first `zen --ui`, and the first one after each ZenCODE update, builds the
package in release mode from the checkout that `zen` was built from, or from
the installer copy in `~/.zencode/source/`, into `~/.zencode/app/`: the
SwiftPM scratch path `app/build` keeps the next builds incremental, and the
app is installed in `app/current`. The build needs the Swift toolchain and can
take a few minutes, and the first one needs network access to fetch the
package dependencies. Then `zen` opens
[`ZenCODE.app`](#the-app-in-applications) through macOS and exits: the terminal
returns at once, and closing it does not close the app. `zen` prints
`Started the ZenCODE app in <workspace>.`, and the app it starts has the
environment of the terminal. The output of the app goes to
`~/.zencode/app/ZenCODE.log`, also when you open the app from the Finder. An app
that exits within about 1.5 seconds of starting is reported in the terminal
with the end of that log. When ZenCODE is not configured, `zen --ui` stops with
the not-configured message and exit status 1, without starting setup: run
`zen --setup` first.

With the app already open, `zen --ui` starts no other instance (except
[when it cannot use `ZenCODE.app`](#the-app-in-applications)). It hands the
folder to the app, which comes to the front and selects the first session open
there, or opens one, and `zen` prints:

```text
The ZenCODE app is already open: opened <workspace> in it.
```

The open app keeps the environment, agent, model, and skills it started with.
When you pass `--agent`, `--model`, or `--skills`, `zen` adds a line such as
`--agent was not applied: it takes effect when the app starts.` When this
`zen --ui` built or updated the app, it also adds `The open app is the previous
build: quit it and open it again to use the new one.`

`zen --ui` accepts only the options that the app reads, and forwards them to
it: `--agent NAME`, `--model MODEL_ID`, `--skills LIST`,
`--working-directory PATH`, and `--worktree NAME` (see
[zen.md](zen.md#command-line-options)). For example, `zen --ui --agent Reviewer
--working-directory ~/Projects/site` starts the app with a session on
`~/Projects/site` and the Reviewer agent, and `zen --ui --worktree fix-login`
opens a Git worktree (see [Worktrees](#worktrees)). `--agent`, `--model`, and
`--skills` apply only when the app starts. An unknown agent is reported in the
terminal, and the options of the other modes (`-p`, `-f`, `--jsonl`, `--acp`,
`--tui`, `--telegram`, and the limits of a turn) are refused. The app reads the
same five options from its own command line and
ignores the others, such as the ones AppKit and Xcode add; a wrong one (an
unknown agent, a missing value) is shown in the window, without the setup hint.

For development, run the package with `swift run`. It is outside the root
package: root commands such as `swift build` and `swift test` do not build it.
Run it from the workspace folder, with the same options after the product
name:

```bash
cd /path/to/your/project
swift run --package-path /path/to/ZenCODE/Sources/ZenApp ZenCODE
```

From a checkout of ZenCODE, `swift run --package-path Sources/ZenApp ZenCODE`
opens the checkout itself as the workspace. Unlike `ZenCODE.app`, every
`swift run`, and every run from Xcode, is an instance of its own.

Such a build is signed ad hoc and reads the settings of `~/.zencode`: macOS asks
to let it read your saved keys, and a first start would move them to the
keychain under its own signature. While you develop, set
`ZENCODE_SUPPORT_DIRECTORY` to a directory for tests.

A release build:

```bash
swift build -c release --package-path Sources/ZenApp --product ZenCODE
```

The product is the `ZenCODE` executable; `swift run` and a release build give
it bare, and only the copy in `/Applications` is an `.app` bundle, which is
what `zen --ui` opens. The app delegate gives the bare executable a regular
activation policy, which is what gives it a menu bar and a key window. It also
sets the ZenCODE icon at launch (the symbol on a rounded dark tile, drawn from
the `icon.svg` in the resource bundle next to the executable, which is why
`zen --ui` installs the resource bundles with it), so the icon shows in the
Dock and in ⌘Tab while the app runs, while the Finder shows the bare executable
with the generic icon.
`ZenCODE --write-app-icon PATH` writes the same icon as an `.icns` file and
exits without starting the app: `zen --ui` runs it to give `ZenCODE.app` its
icon. The bare executable always starts on a folder: without
`--working-directory`, on the one it was started from.

### The app in /Applications

`zen --ui` keeps the app in `/Applications` as `ZenCODE.app`, and opens that
copy. When the bundle is missing or is of another build, `zen --ui` first adds
or replaces it, and prints
`Added /Applications/ZenCODE.app: open it to work on your projects.` (or
`Updated /Applications/ZenCODE.app.`). The bundle is a self-contained copy of
`app/current`: the executable in `Contents/MacOS`, the resource bundles in
`Contents/Resources`, and the ZenCODE icon as `Contents/Resources/ZenCODE.icns`,
with the bundle identifier `com.zencode.app`. `zen --ui` signs it with the
hardened runtime and the certificate that signed `zen` (see
[Code Signing on macOS](zen.md#code-signing-on-macos)). macOS then asks to use
the key: enter the password of your login keychain and choose **Allow**, not
**Always Allow**. When `zen` has no certificate, the app is signed ad hoc. It is
also signed ad hoc, with a warning, when you refuse or do not answer within 180
seconds. Its `Info.plist` holds the reasons macOS shows with the permission
requests, among them `ZenCODE listens to the microphone in live voice.` for the
microphone and `ZenCODE turns Telegram voice messages into text.` for speech
recognition.

Open `ZenCODE.app` from the Finder, Launchpad, Spotlight, or the Dock, and it
asks for no folder: its window shows your [projects](#projects) in the sidebar,
with no session open. Choose **New Session** from the **+** of a project, open
its group and click a saved session, or click **Add Project**. The bundle also
ignores a `--worktree` passed without `--working-directory`. Opened this way,
the app reads the settings of `~/.zencode` and has the environment of the Finder
instead of the terminal's (`local.exec` still runs the commands in a login
shell).

However you open `ZenCODE.app`, also with `zen --ui`, macOS asks the
permissions for `ZenCODE`, not for your terminal: the microphone of live voice
and of `/live`, the speech recognition of Telegram voice messages, the
protected folders (such as Documents), and the Calendars, Reminders, Contacts,
and Automation (Mail, Messages, Notes, Photos) access of the `macos.*` tools,
which the `Assistant` profile uses on macOS. Permissions you gave to your
terminal do not count: macOS asks for them again. Grant them to `ZenCODE` under
*System Settings > Privacy & Security*. Signed with the certificate of `zen`,
the app keeps them from one build to the next; signed ad hoc, macOS may ask them
again after a rebuild, and for your saved keys too.

Adding the bundle never stops `zen --ui`. It cannot use `ZenCODE.app` when the
bundle cannot be added or replaced (for example when `/Applications` is not
writable), when the one there has another bundle identifier or is a symbolic
link (it is left as it is), or when `ZENCODE_SUPPORT_DIRECTORY` selects a
directory other than `~/.zencode`, since the Finder would start the bundle on
`~/.zencode`. `zen --ui` then starts the executable of `app/current` instead:
each `zen --ui` is an instance of its own, and macOS asks the permissions for
your terminal. A bundle you delete is added again at the next `zen --ui`.

## Windows and workspaces

The app has one window, which holds the sessions you work in, each on its own
runner (see [Parallel sessions](#parallel-sessions)). They can be in different
folders: the window works on several [projects](#projects), which the
[sidebar](#sessions) groups. It has no window tabs, and no command opens a
second one; the only other window is **Worktree**, which asks what to
do with a [worktree](#worktrees). The title bar shows the selected session's
title and the path of its folder. **File > New Session** (⇧⌘N) adds a session
to the window, in the folder of the selected session (see
[Parallel sessions](#parallel-sessions)).
`/exit` closes its session (it is refused while a turn runs, as in the
terminal), and **File > Close Session** runs `/exit` in the selected session.
A session that opened others which are still open
[asks first whether to close them too](#closing-a-session-that-opened-others).
The window closes when its last session closes. Closing the window quits the
app, and quitting waits for the sessions to shut down, for about 5 seconds at
most. After a `--worktree` launch, closing the window or quitting first asks
what to do with the worktree (see [Worktrees](#worktrees)).

### Projects

The projects are the folders in which the app opened a session or that you
added to it, and those whose agents you chose with `/agents`, also in the
terminal. In the sidebar a project is a folder, while memory, agents, saved
sessions, and plans are shared by folder name (see
[Project Key](zen.md#project-key)). Only folders that still exist are listed,
never the support directory, a temporary directory, or anything inside them.
So a worktree that ZenCODE creates, which lives in the support directory, is
never a project: a session open in it is in the sidebar group of its repository
(see [Worktrees](#worktrees)). A worktree you create elsewhere is a folder like
any other. The list is read again when the window comes to the front.

**Add Project**, a button in the sidebar's part of the toolbar, asks for a
folder and adds it: the window selects its first session there, or opens one. A
window with no session has the same button, under
`Choose a project in the sidebar, or add one.`

**Remove Project…**, in the context menu of a project's header in the sidebar,
takes the project out of the list, after a confirmation. It removes what
`<support>/projects` keeps of the folder and never the folder itself: its saved
sessions, memory, and plans stay too. The agents chosen with `/agents` and the
subscription accounts chosen with `/subscriptions` for the project stay when
`<support>/projects` lists another folder with the same name, also one that does
not exist now, such as one on a disk that is not connected, or when its
`project.json` cannot be read (or has another version). Otherwise they are
forgotten, also in the terminal and for any other folder of that name that the
app does not list, such as one you use only in the terminal; the confirmation
says which. The item is disabled while a session of the window is open in the
folder or in a ZenCODE worktree of the same name, and while a session is
opening. A removed project is listed again when a session opens there, when you
add it with
**Add Project**, or when you choose its agents with `/agents`.

### Worktrees

`zen --ui --worktree NAME` opens the app on the Git worktree `NAME` of the
repository of the current folder (or of `--working-directory`). `zen` creates or
reuses the worktree, with the branch `NAME` and in the support directory, as the
terminal does (see [Git Worktrees](zen.md#git-worktrees)), then starts the app
with `--worktree NAME` and `--working-directory <worktree>`, so the line
`Started the ZenCODE app in <workspace>.` shows the worktree path. With the app
already open, `zen --ui --worktree NAME` opens the session in the worktree as
**New Session with Worktree** does, with the same question at the end.

**New Session with Worktree** asks for a worktree name and creates or reuses
it. The item in the File menu uses the repository of the selected session; the
one in the menu of the **+** of a project uses the repository of that folder.
After a valid confirmation, the new session opens in the window, in the
worktree's folder. Existing sessions remain in their own directories. Cancel or
a blank name opens nothing, and preparation errors are shown in the prompt.
When the last session using that worktree closes (including with the sidebar
**×**), or the window closes, the app opens **Worktree** after those sessions
stop. Other sessions stay open. Reopen the worktree after completing the
decision; closing the dialog without choosing keeps it. Quitting directly
without a pending decision does not merge or remove menu worktrees.

In the sidebar, a session in a worktree that ZenCODE created is in the group of
its repository, and its row reads `Worktree NAME`. The **+** of that group opens
in the project's folder: for another session in the same worktree, use
**File > New Session** with that session selected, or **New Session with
Worktree** with the same name. A worktree whose repository cannot be found, or
now has another folder name, keeps a group of its own.

The project memory, saved sessions, task graphs, and project agents are those of
the repository. When the app starts with `--worktree`, sessions that work in
that worktree get the `Git worktree:` section of the system prompt.

After a `--worktree` launch, when the window closes or on a quit (⌘Q), the app
opens **Worktree** instead of quitting. A worktree already
managed by the launch uses this flow even if the menu reuses it. Both flows
show the worktree name and path and offer:

- **Keep worktree** (the default) leaves the worktree and its branch; resume it
  with `zen --worktree NAME`.
- **Merge into `<branch>` and remove** commits uncommitted changes as
  `zen: worktree NAME`, merges the branch into the branch checked out in the
  main working tree, then removes the worktree and deletes the branch.
- **Remove without merging** asks for confirmation, then removes the worktree
  and deletes its branch; its changes are lost.

Closing the Worktree window without choosing keeps the worktree. Merge and
remove only run after sessions using the worktree have stopped. If Git cannot
inspect the repository, only **Keep worktree** is available. In the menu flow,
the dialog shows the result or Git's error and **Done** closes just the dialog;
if the app's window is closed, the app quits normally. In the launch flow, all
sessions
shut down first, and success quits the app. An error (for example a merge
conflict, which is aborted and leaves the worktree in place) shows Git's message
and a **Quit ZenCODE** button. The Worktree window is not restored at the next
launch and is not listed in the Window menu.

## Conversation

The app is all in Nunito: code, diffs, tool output, the composer, and the status
bar too. The faces are in the app, with their license (SIL Open Font License
1.1, in `OFL.txt` beside them). Nothing is monospaced, so code and output in
columns, such as an ASCII table in a code block, do not line up as in a terminal.
When the faces cannot be used the app has the system font, in the same sizes.
Nunito has 0.3 points more between its characters (`ZenFonts.tracking`), except
in the text fields, the one of the composer included: they ignore it.
The dot between two pieces of information has two spaces on each side
(`ZenDotSeparator`), one more than in the terminal. The text of a message, the
tooltips, and the alerts keep the terminal's ` · `.

The conversation has one text size, 14 points, for everything: prompts, answers,
Markdown headings, code, tool calls, cards, labels, counters, the
chat reader, and the composer. Only the text of the model's reasoning, the
target of a tool call (its command or file), and its details are one size
smaller. Bold and color tell a heading or a label apart, as in the terminal;
only the title of the welcome view is larger.
The transcript has one font (`ZenFonts.transcript`), and so have the transcript
of a sub-agent, the cards of the tasks and artifacts sidebars, the turn headers
of the latter, and the composer with its queued prompts and the names it
suggests.
The text of the reasoning and the target and details of a tool call are at 13
points (`ZenFonts.detail`), beside and under a `Thinking` title and a tool name
that are bold and in the size of the rest, so the closed lines of the two look
alike. The line numbers of code and diffs are two points under the code beside
them: 12 points (`ZenFonts.gutter`), and 11 in the details of a tool call
(`ZenFonts.detailGutter`). The numbers of a block are as wide as each other, and
so are the markers of a diff, so its code starts in one column.
On a dark background the primary text is a light gray, as in a terminal profile,
not pure white. The composer's key hint is at 12 points
(`ZenFonts.keyHint`). The [status bar](#status-bar) below it
(`ZenFonts.status`), the chat reader, the rest of the
sidebars, the choice popovers, and the dialogs have the size of the conversation
(`ZenFonts.text`), with 13 points for the secondary lines outside the
conversation (`ZenFonts.small`), 15 for the text of their glass buttons
(`ZenFonts.button`), and larger titles. The only smaller characters are the
reasoning, the target and details of a tool call, the line numbers, the key
hint, the number on a toolbar badge, and the glyphs of the small
controls. The fonts are in `ZenFonts` alone. What macOS draws has its own font:
the menu bar, context menus, the title of the window, tooltips, and alerts and
confirmation dialogs.

The transcript shows what the terminal shows:

- Your prompts, with their attachments, and the slash commands you ran. An
  attached image shows small in the prompt (at most 320 × 200 points) and a
  click shows it larger in Quick Look; a video shows as its name and a click
  plays it in Quick Look. An attachment whose file is gone, or that has none
  (an image sent from Telegram), opens from its bytes, through a private
  temporary copy removed when Quick Look closes. The
  prompts a command builds (`/plan`, `/goal`, `/review`, an approved plan, a
  Planner continuation) are hidden, as in the terminal; a reply you type to
  one of them shows as your prompt.
- Assistant text as Markdown: headings, lists, quotes, tables, task lists,
  links, and fenced code with syntax highlighting computed off the main
  actor. The highlighter, the language aliases of a fence (`sh`, `py`, `h`,
  `golang`, `txt`, and the others), and the header of the block
  (`Code · Swift`) are the terminal's, so a block reads the same in both. The
  one exception is a language without a grammar of its own (an unknown or
  missing fence): the terminal also colors the common keywords, types,
  constants, and `@` attributes, and the app colors only strings, numbers, and
  comments.
  Fences marked `diff` or `patch` show the added and removed lines in color;
  `diff-<language>` names the language in the header (`Code · Diff · Swift`).
  An HTML comment at the start of a block is hidden, and the rest of the block
  is drawn.
- The model's reasoning, as a `Thinking` block that is open while it streams
  and stays open when the reasoning ends, until a later block opens: the next
  one the model streams, or one you click. Its Markdown emphasis, including
  bold, remains styled in the terminal's muted thinking tone, with the
  terminal's muted colors for inline code, headings, and links (darker ones in
  the light appearance). The shared
  `ThinkingMarkdownSource` prepares it for both renderers; as text streams,
  adjacent bold ChatGPT titles (`**First****Second**`) are separated without
  showing their joined `****` markers. The same presentation applies to
  reasoning in sub-agent tabs. When switching blocks, the transcript lays out
  the collapsed rows and returns to the bottom before opening the next block.
  Clicking the title closes the open block; a block you close while its reasoning
  still streams stays closed for the rest of it. A session you load starts with
  every block closed.
- Tool calls, one line each with the tool, its target, and, for the calls
  that ran in this session, the duration the Core measured (a call of
  a saved session you load has none), between a disclosure chevron at the
  start, as in the `Thinking` block, and a status glyph at the end. Click a
  line for the details the tool declares (parameters, code, diff, list). The
  row itself keeps the metadata of the call (its status, its summary, its
  time) and nothing the tool returned, except for a call that failed: it
  keeps its output, the description of the error, which the details show.
  Opening a line reads nothing more, and a call that succeeded opens without
  an output.
- The file-change summary at the end of a turn, with the patch of each file
  behind a disclosure, its lines numbered like the artifacts' diffs, and the
  `/undo` hint. The file artifacts of the turns show in the artifacts sidebar
  instead.
- The notices of the commands and of the session operations.
- The sub-agent card (`👥 Sub-Agents`), after the conversation while
  sub-agents are in progress (queued or running). Click a sub-agent in it to
  open its tab (see [Sub-agent tabs](#sub-agent-tabs)).

The task graph is not part of the conversation: it shows in the
[tasks sidebar](#tasks-sidebar).

The list follows the bottom while a response streams, and its end stays above
the composer and the bars under it. When the whole conversation is shorter
than the view, it stays just above the composer, so a `Thinking` block
collapsing to its preview does not leave the remaining rows at the top of an
otherwise empty list. Scroll up to stop following; once more
than a screenful of chat (the height shown between the bars) is left under
the view, a button scrolls back to the latest message. Scroll back to the
bottom to follow it again. The visible block coalesces rapid token updates
while the session keeps applying every snapshot. An empty session shows, as
the terminal's startup summary does, the version, the agent (when one is
selected), the active tools, the active skills, and the working directory,
then the commands you can run.

**Find in Transcript…** (⌘F) opens a search bar above the conversation. It
searches the visible rows and the live block, including attachment names, tool
targets and the error descriptions of the failed calls, and notices. Return or
the down arrow selects
the next match, the up arrow selects the previous one, and Esc closes the
search. The current match is highlighted and centered in the list.

The artifacts sidebar, on the right of the window, shows the file artifacts
of the session: the files each turn created, modified, or deleted, the ones
of the sub-agents included, grouped by turn (`Turn N · K files`), oldest
first, one card per file operation with the status icon, the file name and
its folder, the line counts, and the sub-agent that made the change, if any.
A card starts collapsed; its disclosure reveals the explanation and the diff (a
change of the final newline alone included, with the
`\ No newline at end of file` note under the line that has none, as in the
terminal), or says that there is no diff to
show (a binary file, or a change without evidence of a diff), so every card
opens. A **Whole file** button above the diff shows the whole file with its
changes highlighted, and **Changes only** takes it back to the changed lines with
their context. A card that has only a patch reads the file from disk when the
button is pressed: a file that changed since shows as it is now. The choice belongs to the open
card: it is not saved, and a card that closes and opens again starts on the
changed lines. Like any long diff, either view shows its first lines and
**Show N more lines** reveals the rest, up to 4,000 lines of the file. A card
you have not opened yet shows a soft orange border, the composer's, until you
open it: showing or scrolling the sidebar does not count, a new card of the same
file starts unread, and a new or loaded session starts over; the badge of the
**Artifacts** button counts these cards, also while the sidebar is closed.
Nothing of it is saved.
As in the terminal, the diff, a captured patch included, numbers its
lines in one column (the old line of a removed line, the new line of the
others) and colors the source of each line in the language of the file,
chosen from its extension (Swift, Python, TypeScript, and the other
languages the terminal colors); text, documentation, and unknown files keep
the diff colors. The sidebar updates
live while a turn runs. The **Artifacts** button at
the end of the toolbar and `/artifacts` show and hide it; it never opens by
itself. Whether it shows belongs to each session: it is not saved,
`/sessions new` and a session loaded in its place keep it, and a session added
to the window starts with it hidden. Artifacts are runtime-only, so a loaded
session shows none.

### Memory sidebar

The memory sidebar shows the project memory of the selected session's agent in
the place of the artifacts sidebar: the entries of the memory graph of the
session's folder that the agent wrote, newest first, archived ones
included, as the terminal's `/memory` panel lists them (see
[zen.md](zen.md#browsing-project-memory)). The **Memory** button of the
toolbar and the bare `/memory` show and hide it, also while a turn runs; it
never opens by itself. The sidebar shows one content at a time: the artifacts,
the memory, or the [tasks](#tasks-sidebar). Choosing another content replaces
the one that shows, and the button of the content that shows hides the sidebar.
Which content shows, and whether the sidebar shows, belong to each session, as
for the artifacts.

- The header names the agent, `Memory · <agent>`. Without entries the sidebar
  says `No memory entries for <agent> in this workspace.`
- Each entry is a card, collapsed at first: a dot, orange for an active entry
  and grey for an archived one, its summary on at most two lines (muted when
  archived), and its creation time, category, and tags below it.
- An open card shows the whole content, which you can select, then the ID,
  status, category, author, tags, source, trust, confidence, access count,
  creation and update dates, and embedding model, never the embedding vector.
- Without a search, the sidebar reads 30 entries at a time. While more exist,
  the last row is a spinner, and the next 30 load when it scrolls into view; if
  they cannot be read, the row shows the error and **Retry**.
- A search field, `Search memory...`, sits under the list in every state. The
  text typed runs the search of `memory.search` (see
  [memory.md](memory.md#browsing-entries-with-memory)): BM25, fused with the
  semantic ranking when an embedding endpoint is configured (the text is then
  sent to it), over the agent's entries, archived ones included, and only the
  first 200 characters count. The search starts 250 ms after the last key. The
  list is the answer, read in one call, by relevance and not newest first, and at
  most 50 entries: there are no pages of 30 while a search is active. The search
  keeps following the memory, and the text stays when the sidebar hides and shows
  again. With no entry found, the sidebar says `No memory entries match the
  search.`
- The right end of the search field counts the entries: `N entries` without a
  search, and `Matches: N of M` with one, as the terminal's `/memory` search
  says it (the entries the search found, at most 50, of all the agent's entries,
  archived ones included). It follows the list: it changes when the search's
  answer replaces the entries and when the memory is read again.
- While it shows, the sidebar follows the memory: when an entry changes (a
  tool of an agent, another session, the sidebar itself), it reads the loaded
  entries again a moment later, keeping your scroll position. It reads
  everything again when it appears and when the session changes (another one
  selected, a new or loaded one, another agent). A hidden sidebar reads
  nothing.
- Where the agent's memory tools allow it, an open card has **Archive** (an
  active entry, `memory.archive`), **Restore** (an archived entry,
  `memory.restore`), and **Delete** (both `memory.archive` and
  `memory.write`), the rule of the terminal's keys; a read-only agent, or one
  without the memory tools, sees none. **Delete** asks for a confirmation that
  names the entry, and removes it from the graph with no way back.
- One write runs at a time: while it runs the buttons are disabled, and its
  outcome or its error shows under them. Right before each write the sidebar
  reads the session's grant again and refuses an action it no longer allows;
  if the session's agent or folder changed, it writes nothing and reads the
  memory again. A delete reads the entry first: it refuses an entry that
  changed since the card showed it, and shows its new revision instead, and an
  entry that is gone leaves the list.

`/memory context` runs the shared command and prints the memory block of the
last prompt in the conversation; like the bare command, it runs while a turn
runs, and so does a wrong argument, which answers with the usage.

### Tasks sidebar

The tasks sidebar shows the task graph of the selected session on its
`🫧 Tasks` card, in the place of the artifacts or the memory: at the top right
one badge with the graph's state and the overall completion percentage, then
the number of tasks per status, the graph's id and revision, and one row per
task with its status, id, title, complexity, assignee, dependencies, the reason
that holds it back, and, on the right, the badge of its own completion
percentage. It shows the current graph, also a single task that has not run, and
updates live. Without a graph it says `No tasks in this session.`

The **Tasks** button of the toolbar, **Session > Tasks**, and `/tasks` alone
(or with `status`, `list`, or `ls`) show and hide it, also while a turn runs; it
never opens by itself. The button and the menu item write nothing in the
conversation, while a typed `/tasks` is echoed. The other actions, `/tasks show
<id>`, `/tasks retry <id>`, `/tasks cancel <id>`, and `/tasks clear`, run the
shared command and answer in the conversation, without the graph.

The badge of the **Tasks** button counts the changes made to the graph while the
sidebar did not show it, during a turn or outside one: the revisions the graph
gained, and one when a graph appears, is replaced, or is removed (`/tasks
clear`, an agent switch). Showing the tasks sets it to zero. The graph that a
loaded session restores is not a change, and a new or loaded session starts from
zero. The count is not saved.

### Sub-agent tabs

Click a sub-agent in the `👥 Sub-Agents` card to open a tab with its
transcript, or to select its tab when it is open already. While a sub-agent
tab is open, a tab bar shows under the toolbar: **Chat**, the conversation,
always first and never closed, then one tab per sub-agent you opened, in the
order you opened them, each with the agent's status color, its name, and a
close button. The bar scrolls sideways when the tabs do not fit. Tabs open
only when you click: a sub-agent never opens one by itself, and closing the
selected tab selects the tab after it, else the one before it.

A sub-agent tab is read-only. A card at its bottom, where the Chat tab has the
composer, shows the agent: its status, name, profile, task and attempt, model
and token counts, the elapsed time (live while it works, else its duration),
and its latest error. The card has the glass of the composer and stays still
while the conversation scrolls under it. Above it is the agent's
conversation, with the rows of the chat: the brief and the
messages it received, as prompts, its reasoning, its text, and its tool calls
with their metadata, as in the conversation (a call that failed also keeps the
description of its error). While the agent works, the last row is the `Thinking`
block of the current phase: it appears as soon as the phase starts, even
before its reasoning streams, and the whole reasoning grows inside it,
paragraph after paragraph, until the conversation has it, so it is never
empty; only a running tool call, which has its own row, replaces it. As in the
conversation, that reasoning stays open when the phase ends: the closed row the
tab reads afterwards is the same block, still open. One block at a time is
open, and a click on its title opens or closes it. The rows the tab reads the
first time start with every block closed, except the live one while a phase
streams. The tab follows the bottom as the chat does.

The selected tab updates live, at most twice a second, and at once when the
agent starts, ends, or begins a new run. A tab that is not selected keeps the
agent's card up to date, and reads the conversation only when the agent
starts, ends, or begins a new run; the rest is read as soon as you select the
tab. The tab keeps the conversation it read for as long as it stays open:
ZenCODE keeps nothing once a sub-agent ends, so a finished agent's tab shows
the last conversation it read, the end of the last run included, and a tab
whose agent ZenCODE no longer tracks keeps what it showed last. A tab that
never read a conversation (an agent that ended before you opened its tab)
says that it is not available.

The chat panel (see [Shared chat](#shared-chat)) and the composer, with the
status bar at its bottom, are in the Chat tab only, which keeps its scroll
position and your draft while another tab shows. When the session waits for an answer while
another tab shows, the Chat tab shows a dot, and the window never switches to
it by itself: the tool consents and the requests for a line of text are
sheets of the window, over any tab, and the menus of the commands open in a
popover above the composer, or under the toolbar button that launched their
command, in the Chat tab only, so a menu that waits while another tab shows
opens again when you select the Chat tab. The commands you launch (the
toolbar buttons, the menu items, Save Session, loading or deleting a saved
session) select the Chat tab before they start, so you see their result.
**New Session** adds a session to the same window instead. **Show Chat Reader** (⌃Y)
and the **Chat** button of the toolbar select the Chat tab and open the reader. Esc works
in the Chat tab only: in a sub-agent tab it does nothing. ⌘. (**Stop** in the
**Session** menu) stops the turn from any tab, without changing tab, asking
first (see [Stopping a turn](#stopping-a-turn)). The
toolbar and the sidebar (the artifacts, the memory, or the tasks) are not part
of a tab.
The tabs belong to their session: they are not saved, a `/sessions new`
typed in the session or a loaded session closes the sub-agent tabs and shows
the Chat tab, and closing the session stops them.

## Composer

The composer is at the bottom of the window.

- Typing `/` suggests the slash commands you can run, and after a command
  and a space its arguments, as in the terminal.
- Typing `@` at the start of the draft suggests the live mentions of the
  shared chat (`@coordinator`, `@all`, and one `@agent-name` for each active
  agent). A line that starts with a mention is a message to the chat, not a
  prompt: see [Shared chat](#shared-chat).
- ↑ and ↓ walk the prompts you sent in the session. While the chat reader is
  open, ↑ and ↓ scroll its message instead, and ←, →, Home, and End change
  message, even in the composer.
- A prompt sent while a turn runs waits as a `queued` chip above the field,
  which you can remove, and runs when the turn ends. At most 32 prompts wait:
  a full queue refuses the prompt with the terminal's message, keeping your
  draft. A command sent during a turn is never queued: `/help`, `/artifacts`,
  `/memory` (with any argument), `/stats`, `/tasks` (alone, which shows or hides
  the tasks sidebar, or with `status`, `list`, or `ls`, which do the same),
  `/telegram`, `/telegram off`, `/voice`, and `/live` (with any argument) run at
  once, beside the turn, and any other command, your `/exit`
  included, is refused with the terminal's message, keeping your draft. So is
  `/telegram on` (see [Telegram](#telegram)). A message to the chat is never
  queued either: it is sent at once. What you ask for by voice in a `/live` call
  can wait among the prompts too (see
  [Requests by voice](live.md#requests-by-voice)).
- The paperclip opens the attachment picker (images and movies), and files
  dropped on the composer are attached, one `/attach` each. While a line runs
  or Telegram drives the session, the paperclip and drops are disabled instead
  of adding a refusal to the conversation. `/attach list` and `/attach delete`
  work as in the terminal.
- **Stop** (Esc in the Chat tab, ⌘., **Session > Stop**, or the stop button)
  stops the turn, asking first (see [Stopping a turn](#stopping-a-turn)). The
  queue is kept. While a consent sheet shows, Esc denies the call instead.
  While live voice plays an answer, Esc also stops it (see [Voice](#voice)); it
  never clears the draft.
- Under the field, a line names the keys that do something now, in
  the words of the terminal's input panel, after its mode, `Prompt` (or `Next
  prompt` while a turn runs): `Prompt · Enter send · Ctrl+G access · Ctrl+Y
  chat` while idle, `Next prompt · Enter queue · Ctrl+G access · Ctrl+Y chat ·
  Esc stop` while a turn runs, `Prompt · Enter send · Ctrl+G access · Ctrl+Y
  chat · Esc stop reading` while live voice plays an answer in the session it
  follows (while a turn runs too, the turn's line shows, and Esc stops both),
  and `Prompt · ↑/↓ select · Tab complete · Enter choose · Esc dismiss` (`Next
  prompt · …` while a turn runs) while suggestions show.
  Ctrl+G is **Session > Full Access** and
  Ctrl+Y shows or hides the chat reader (see
  [Toolbar and menus](#toolbar-and-menus)). When the line does not fit while
  a turn runs or live voice plays an answer, `Esc stop` or `Esc stop reading` moves
  ahead of Ctrl+G and Ctrl+Y, as in the terminal.
- The last line of the composer, under a separator that runs from edge to
  edge, is the status bar (see [Status bar](#status-bar)), as the terminal's
  input panel ends with its status line.

The response language is locked on the first prompt you type in a session, as
in the terminal: the configured language, else the system one. It is decided
again after a new or loaded session and after an agent switch.

### Stopping a turn

Stop asks the same question as `Esc` in the terminal (see
[zen.md](zen.md#stopping-a-turn)), in an alert over the window, **Stop the
turn?**. With no sub-agent of the session working, it reads `The turn goes on
until you choose.`:

| Button | What stops |
| --- | --- |
| **Stop** | The turn and the open requests |
| **Cancel** (Esc) | Nothing: the turn goes on |

When sub-agents are working (queued or running), the alert says how many
(`2 sub-agents are working. The turn goes on until you choose.`) and asks what
to stop:

| Button | What stops |
| --- | --- |
| **Stop Coordinator Only** | The turn and the requests of its coordinator. The sub-agents go on, and their consent requests stay open |
| **Stop Sub-Agents Too** | The turn, every sub-agent of the session, and every open request |
| **Cancel** (Esc) | Nothing: the turn goes on |

No stop button is the default, so Return stops nothing. The turn goes on while
the alert is open, and a second Esc or ⌘. opens no other one. If sub-agents
start working while the first alert is open and the turn still runs, its
**Stop** stops nothing and the second alert asks. The answer is only about that
turn: if it ends first, **Stop Sub-Agents Too** still stops the sub-agents, and
a queued prompt starts and is never stopped by the answer. When the turn has
ended and no sub-agent works any more, the alert closes by itself. It also
closes, stopping nothing, when the window shows another session or closes, or
when the session passes to Telegram.

The alert and a request never show together. A consent sheet or another request
that waits when you press ⌘. is answered first, then the alert opens; the
sub-agents are counted then, and no alert opens when the turn has ended and none
is at work. A request that arrives while the alert is open waits behind it.

The background processes of the session go on, except for a turn adopted from
Telegram (see [Telegram](#telegram)): there they stop with **Stop** and with
**Stop Sub-Agents Too**.

While no turn runs, Stop asks nothing: it refuses the open requests and leaves
the sub-agents at work. While Telegram drives the session, Stop does nothing.

## Shared chat

While sub-agents work, the coordinator and the active agents share a live chat
room (see [agents.md](agents.md#messages)), the same one that the terminal
shows in its `Chat` reader. Each session follows its own room: it counts the
messages you have not read on the toolbar's **Chat** button, shows the room's
messages in a panel when you open the reader, sends your messages to it, and
runs the coordinator turns that the messages for the coordinator ask for. The
room is transient, as in the terminal: nothing of it is saved with the session,
and a new or loaded session starts with an empty reader. For a reused session id
the Core keeps the messages it has not delivered yet, and the reader gets them
when it attaches. Each session keeps the latest 512 messages.
While Telegram drives a session, its room is relayed to the linked
chat, as for the terminal, and the coordinator turns that the room asks for run
from Telegram: see [Telegram](#telegram).
A session that guides others also shows the messages of their rooms: see
[Sessions That Guide Others](#sessions-that-guide-others).

### Writing to the chat

A line that starts with `@coordinator`, `@all`, or `@agent-name`, followed by
a message, goes to the room as the operator instead of to the model. The
handle of an agent is the readable one that the terminal offers, derived from
its display name. A mention elsewhere in the line is ordinary text.

- The composer completes the leading mention, as the terminal editor does.
  The list shows `@coordinator`, `@all`, and the active agents, read again
  while the draft starts with `@`; ↑ and ↓ move the highlight, Esc hides the
  list until the next edit, and Tab, Return, or a click completes the whole
  word to `@handle` and a space. Accepting a mention only completes it, with
  Return too: a mention needs a message, so a suggestion never sends the
  draft. Only the first word of a single-line draft is completed.
- Return sends the message at once, also while a turn runs. It is never
  queued, and it is not a prompt of the turn.
- A mention without a message is refused with `ZenCODE message: add a message
  after the live mention.`, and the draft stays.
- A mention that the room does not take shows the failure and puts the line
  back in the field, if it is empty by then: `ZenCODE message: selected agent
  is no longer active.` for an agent that left the room, and `ZenCODE
  message:` followed by the reason for any other failure (for example, the
  room is not ready yet).

### Coordinator turns

When a message for the coordinator arrives (from an agent, or yours with
`@coordinator` or `@all`), the Core offers one coordinator turn on it, as it
does in the terminal. The session takes the turn only while it is idle: no line
runs and no prompt waits in the queue. The turn runs as a hidden coordinator
turn. Its prompt, built by the Core, is hidden like the prompts a command
builds, and the turn shows as any other: the response, the tool calls, the
file-change summary, the status bar. Stop and Esc end it like any turn, and a
prompt you send meanwhile waits in the queue. While the session is busy the
messages wait, and the Core offers them again when it is idle; the same
happens when the turn does not start, for example when you stop it first.
While Telegram drives the session the app takes none: Telegram runs them.

### The chat panel

The panel is titled `Chat` and sits in the Chat tab, above the composer. It
shows only while the reader is open, and has three states:

- Hidden, while the reader is closed, whether messages are unread or not: the
  panel has no compact row, and a message that arrives never opens the reader
  by itself. The signal of the messages you have not read is the badge of the
  **Chat** button of the toolbar (see below).
- One row, `Chat · 0 messages`, while the reader is open on an empty history,
  with a close button.
- Expanded, while the reader is open on messages. It shows one message at a
  time: the header `Chat · i/N` with the `⌃Y close` hint and a close button,
  then `Author: <route>`, for example `Worker [18:05:09] →
  Coordinator`, the label of the terminal reader (the recipient reads
  `Coordinator`, `All`, `Operator`, the name of the agent, or `Agent`; a
  message of a guided session ends with that session in brackets), the
  text, and under it the line of the reader's keys, `↑/↓ scroll · ←/→ message ·
  Home/End first/last`, as the footer of the terminal's reader, with the ‹ and
  › buttons at its right end. The text is plain, never Markdown, and
  selectable; it grows to 12 lines and then scrolls.

Opening the reader selects the first unread message, else the newest, and
reads it. Moving onto an unread message marks it and the messages before it
as read, and moving back never makes one unread again. A message that arrives
while the reader is open leaves the selection where it is and counts as new.
Your own messages stay in the history and never count as new.

The **Chat** button of the toolbar shows and hides the reader, as ⌃Y does, and
its badge counts the messages you have not read, even while the reader is
closed or from a sub-agent tab. It disappears at zero, shows `99+`
past 99, and VoiceOver reads the exact number (`N unread`). Opening the reader
or moving onto an unread message lowers it; a new or loaded session resets it
to zero. The button stays available while a turn runs.

While the reader is open in the Chat tab, the keys without modifiers belong to
it, even when the composer has the focus: ← and → show the previous and the
next message, Home and End the first and the last, ↑ and ↓ scroll the text by
a line. They do not move the cursor, recall the history, or move the highlight
of the suggestions. With Shift, Option, Command, or Control a key keeps its
editing meaning, an input method that is composing keeps priority, and Esc is
unchanged. **Show Chat Reader** (**Hide Chat Reader** while the reader is open
in the Chat tab) in the Session menu, ⌃Y, and the **Chat** button of the
toolbar open and close the reader; ⌃Y works with the focus in the composer.
From a sub-agent tab the item and the button select the Chat tab and open the
reader.

## Voice

`/voice` works as in the [terminal](voice.md#commands). With a live model,
you speak to the model and hear its answers. On other models, `/voice on`
reads intermediate messages and final answers aloud in the active session
using the macOS system voice,
without opening the microphone. Showing another session stops local speech.
Select a sub-agent's tab to hear its new replies instead of the chat. Switching
tabs stops the current reading without replaying earlier messages.
`/voice off` stops voice, `/voice pause` suspends it, `/voice resume` resumes
it, and `/voice` alone toggles pause/resume. Esc stops the current answer.

### One live voice for the app

There is one live voice for the whole app, with one microphone. Every session
shows its state in the status bar, and `/voice` in any session turns it on or
off, pauses it, or resumes it for all of them. Live voice follows the active
session: the one the window shows, or the last one that ran `/voice`. It runs
on the model of that session, and uses its tool consent.

When the window shows another session, live voice stops in the previous one,
the spoken answer in progress stops with it, and the new session follows its own
model (see [Live voice](#live-voice)). Closing the active session moves live
voice to the session the window shows next. A `/sessions new` or a session
loaded into the active session counts as a new target, as in the terminal: the
spoken answer stops.

The exception is a session with the [Sessions](#sessions-that-guide-others)
tools. While its live voice is on, paused or not, it keeps the voice when the
window shows another session, so you can look at what it guides and still talk
to it:

- what you say goes to that session, and its spoken answer goes on;
- its row in the sidebar has the voice symbol, and in the other sessions the
  tooltip of the status bar symbol ends with `in another session`;
- `/voice on` in another session moves live voice there; `/voice off`,
  `/voice pause`, `/voice resume`, and a bare `/voice` act on it where it is,
  and answer where you typed them.

It stays there until it goes off, the model of that session is no longer live,
that session loses **Sessions**, or it closes. When the session loses
**Sessions** or closes, live voice moves to the active session at once. After
`/voice off`, an error, or a switch to a model that is not live, it does not move
by itself. It moves to the session on screen when you choose another model there,
or its model is loaded again (a new or loaded session included); when you show
another session; or when you type a `/voice` or `/live` line. Then the usual
rules apply: after `/voice off` or an error, only `/voice on` or another live
model starts it again.

### Live voice

When the active session uses a live model, live voice starts automatically as
that session becomes active, whichever session it comes from and whether its
model was loaded before or after it became active, after the session is
recreated by a change of model or agent, and after a new session or a loaded
session. A change of tools, as with `/tools`, leaves live voice on: only its
connection to the provider opens again. A session that uses a text model starts
nothing. Switching to a non-live model stops live voice, as in the terminal.

`/voice off` is kept for the whole app, as in the terminal: live voice that you
switch off, or that stops by itself after an error, is not
started again by a session that becomes active on the same model, a new or
loaded session, or a change of agent or tools. It starts again with `/voice on`
or when a session with another live model becomes active. A `/voice …` line
typed in a session that is not the active one makes it the active session
without starting live voice first, so the line decides on live voice, unless
live voice [stays on another session](#one-live-voice-for-the-app).

Live voice that stays quiet for 5 minutes, or for the minutes the model's
settings choose (0 never), pauses itself, as `/voice pause` does:
the status bar shows the paused microphone (`mic.slash`), the audio is
released, and live voice stays on. The session's turns, tools and agents are not
interrupted; `/voice resume` (or a bare `/voice`) listens again. See
[Starting and stopping](voice.md#starting-and-stopping).

Voice turns show in the session voice follows like typed turns: what you said as
your prompt, the provider's spoken answer as assistant text, and its tool calls
as the usual tool rows. Their file changes show in the artifacts sidebar as
they happen, and the file-change summary closes the voice turn, with the
`/undo` hint, as it closes a typed one. A session you load shows them like the
typed turns. There is no change to the interface. For the live model rules and
the rest of live voice, see [voice.md](voice.md#live-voice).

### Stopping the spoken answer

While live voice plays an answer, Esc in the Chat tab stops the playback and the
generation of the answer (see
[Interrupting an answer](voice.md#interrupting-an-answer)); while a turn runs,
it stops the turn and the answer. The answer stops at once, also while the turn
waits for your choice (see
[Stopping a turn](#stopping-a-turn)). Changing tab does not stop it: selecting a
sub-agent tab, or going back to the Chat tab, leaves the spoken answer playing.
Only these stop it: Esc in the Chat tab, a new or loaded session, a switch that
moves live voice to another session, and `/voice` when it pauses or stops live
voice.

The spoken answer shows in the status bar of every session, since live voice is
one for the app, but Esc stops it only in the session live voice follows.
Showing another session usually moves live voice there, and the switch already
stops the spoken answer. When live voice
[stays on a session with Sessions](#one-live-voice-for-the-app), its answer
keeps playing while you show another one, and Esc stops it only while you show
that session. Esc never clears the draft. The
other meanings of Esc stay: a consent sheet's Esc denies the call, Esc hides
the suggestion list, and in a sub-agent tab Esc does nothing. ⌘. and the stop
button stop the turn only. While an answer can be stopped, the line under the
composer names `Esc stop reading` (see [Composer](#composer)).

### GPT-Live conversations

`/live` is a call with GPT-Live about a session whose model is not a live one.
[live.md](live.md) covers it, with
[the session it stays on](live.md#which-session-the-call-is-about). It takes the
one microphone, so it and `/voice` are never on together. The app shows it as it
shows live voice, in the status bar and in the sidebar, and `Esc` stops its
answer. [What you ask for by voice](live.md#requests-by-voice) runs in the
session of the call, also while the window shows another one.

### Menu and status bar

**Session > Voice Mode**, checked while `/voice` is on, runs `/voice on` or
`/voice off`; it is unchecked during a `/live` call, and choosing it then runs
`/voice on`, which ends the call. **Pause Voice** (**Resume Voice** while
paused) pauses or resumes what is on, `/voice` or `/live`. The commands select
the Chat tab of the shown session first, and also act on voice that stays on
another session. The status bar shows a speaker for local text-to-speech instead
of a microphone.

While Telegram drives a session, the session refuses `/voice` and `/live` with
the dormant text (see [Telegram](#while-telegram-drives-the-session)).

### Permissions and privacy

The first time live voice starts, it asks macOS for the **Microphone**
permission, and so does the first `/live` call. When the app runs from
[`ZenCODE.app`](#the-app-in-applications), as with `zen --ui`, macOS asks, and
lists the permissions, on behalf of `ZenCODE`. The bare executable has no
bundle of its own, so macOS usually asks on behalf of the app that started it:
Xcode or your terminal for `swift run`, and your terminal for `zen --ui` when
it cannot use `ZenCODE.app`. If you denied it, allow that app under
*System Settings > Privacy & Security > Microphone*, then run `/voice on`
again. **Speech Recognition** is asked only for Telegram voice messages, which
the app transcribes on the Mac (see
[voice.md](voice.md#telegram-voice-messages)).

The microphone audio and the results of the model's tool calls go to the model
provider. Live voice never writes audio to disk (see
[voice.md](voice.md#privacy-and-storage)), and it is never saved itself: it
stops when the app quits, and a `/voice off` is forgotten at the next launch.
A session that guides others sends more than this (see
[What goes to the provider](#what-goes-to-the-provider)), and a `/live` call
sends its own data to OpenAI (see [live.md](live.md#what-goes-to-openai)).

## Sessions That Guide Others

With the **Sessions** tools, the agent of a session can open other sessions of
the app and guide them: it sends them prompts, reads what they write, answers
their questions, and goes on when they finish. You keep working in any of them.
It works as [in the terminal](zen.md#sessions-in-other-tabs), with the sessions
of the window instead of tabs.

### Turn it on

The tools are the **Sessions** group. It is off except for the agents that have
it, such as the recommended [`Assistant`](agents.md#assistant). Tick
**Sessions** in `/tools` for the current session, or add it to an agent in
`zen --setup` > **Agents**.

The voice depends only on the model. For a guide you talk to, make an agent
with a live model and **Sessions** and pick it with `/agents`, or tick
**Sessions** and choose a live model with `/models`. Live voice starts by
itself, and [stays on that session](#one-live-voice-for-the-app) while you look
at the others.

### Ask for it

```text
Open a session in website and ask it to fix the broken links. Tell me when it is done.
```

A new session opens in a [project](#projects) or in the folder of an open
session, with the agent and model you name, else as any new session does, and
what you see does not change. The agent sends plain text, or `/plan`, `/goal`,
`/review`, `/models`, `/think`, and `/exit`; `/models` and `/think` open a menu,
and `/plan delete` and `/plan clear` are yours alone. Your staged attachments
are not sent.

To close a session, ask for it, for example `Close the website session`. The
agent sends `/exit`, which waits for the work ahead of it and then closes that
session. It asks nothing, and it does not move the screen to that session.
Nothing is saved: what `/sessions save` did not keep there is lost.

| Tool | What it does |
| --- | --- |
| `sessions.list` | Lists the other open sessions, with their short id, project, title, agent, model, and state, and the known projects |
| `sessions.open` | Opens a session in a known project, with an agent, a model, and a first prompt if asked |
| `sessions.send` | Sends a prompt to a session, or `/exit` to close it; a session at work queues it |
| `sessions.message` | Writes in the shared chat of a session, to its coordinator, to everyone, or to a sub-agent |
| `sessions.status` | Summarizes a session: its turn, latest tools, changed files, tasks, sub-agents, queue, and waiting requests |
| `sessions.read` | Reads the last answer or the shared chat of a session, one page at a time |
| `sessions.answer` | Answers a menu or a question asked by a turn, or by a line the guide sent (see [What only you decide](#what-only-you-decide)) |
| `sessions.stop` | Stops the turn of a session and its sub-agents; without a turn, cancels only a command that waits for an answer, and the sub-agents and their consents stay. The queue stays, and its next prompt starts |
| `sessions.show` | Selects a session and brings the window to the front; see below for when the screen or the window stays as it is |

The tools ask no consent, with one exception: for an agent that is read-only,
`sessions.open`, `sessions.send`, `sessions.message`, and `sessions.answer`
first ask your permission.

### What you see

- A guided session has a link mark in the sidebar. Its tooltip names the guide,
  as in `Guided by “Fix the site”`.
- While you look at another session, the row of the one where live voice listens
  has the voice symbol of the status bar.
- In the guide's conversation, a row tells what happens to the work it sent:

  ```text
  [website · Fix the broken links] finished its turn.
  ```

  A row can also say that the work failed or was stopped, that the session asks
  a question, waits for you, or has a message, or that it was closed.
- The guide's [chat panel](#the-chat-panel) also shows every new message of the
  [shared chat](#shared-chat) of the sessions it guides, whole, as you would
  read it there: between agents, to the coordinator, to you, and from you,
  whether the guide sent it or you typed it in that session. The session follows
  the sender and the recipient in brackets, as in `Worker [18:05:09] → Operator
  [website · Fix the broken links]`. They count in the badge of the **Chat**
  button like the others; yours never do. Messages written before guiding began
  are not shown, and a new or loaded session in the guide drops those already
  received. A `@mention` you type in the guide stays in its own room.
- In a guided session, what the guide sends shows as if you had typed it.

`sessions.show` does not move the screen while you are typing in a field of the
app, while the composer on screen has a draft, or while the session on screen
waits for an answer, and then the window does not come forward either. When the
session to show waits for something only you can decide, it selects it without
bringing the window forward. The guide never moves the screen otherwise.

### Rules

- The guide sees every session of the window but itself.
- It starts guiding a session with its first call that writes there: it opens
  the session, sends it a prompt or a message, or answers it. Listing, reading,
  and showing guide nothing and are always possible.
- A session has one guide. A guided session cannot guide others, and a session
  that guides cannot be guided. `sessions.stop` is refused in the same cases.
- A plain prompt of the guide answers a Goal or a Planner question of a session
  only when the last turn there was of the guide. Otherwise it does not run: a
  row in that session says so, and the guide is told.
- Guiding ends when either session closes, or when the guide loses **Sessions**:
  unticked in `/tools`, or with an agent or a loaded session without it.
  `/sessions new` and `/sessions load` otherwise keep it. What was already sent
  still runs.
- It is never saved: after the app quits, no session guides another.
- A session that Telegram drives takes no prompt, message, answer, or stop. A
  guide that Telegram drives
  [goes on guiding](#while-telegram-drives-the-guide).
- The guide's Full Access mode does not pass to the sessions it guides: each
  session keeps its own.

### Closing a session that opened others

Your `/exit` in a session that opened sessions which are still open asks first:
**Close the sessions it opened too?** So do **File > Close Session** and the
close button of the sidebar, which run it. The window selects that session and
shows the question on it. A session still opening counts too, named by its
project alone.

- **Close Them Too** closes them, then the session itself. Their turns and
  sub-agents stop, their queued prompts are dropped, and nothing is saved: what
  `/sessions save` did not keep is lost. One still opening closes as soon as it
  opens, without showing or getting its prompt.
- **Keep Them Open** closes the session alone.
- **Cancel**, or Esc, closes nothing.

With one session the buttons say **It**. Only the sessions it opened with
`sessions.open` count, also those it no longer guides, as after you untick
**Sessions**, and never those of yours that it only guided. Closing the window
or quitting the app closes every session without asking. An `/exit` that a guide
sends closes only the session it is sent to and asks nothing: the sessions that
one had opened stay open.

### What only you decide

These are yours, in the session that asks: tool consents, files to attach, and
the menus of the commands you run. So is the `Open tasks from previous sessions`
offer that a new session can show first: answer it there, and the prompt of the
guide waits. The guide answers the other menus and questions of a turn, also of
a turn you started, and of what it sent. It is told to answer only with what you
decided. It cannot answer what is yours, but with voice on it can
[say aloud](#notices-and-tokens) what waits and where. While
[Telegram drives the guide](#while-telegram-drives-the-guide), tool consents and
that offer are asked in the chat too.

### Notices and tokens

The guide starts a turn by itself when the work it sent ends, fails, or is
stopped by you, when that work asks a question it can answer or writes you a
message, and when a session it was opening fails to open. The prompt of that
turn does not show. It starts as soon as the guide is free: not while it runs a
turn or a command, has queued prompts, or waits for your reply to a Goal or a
Planner, and not before its live voice has finished answering, plus one second.
Notices close together go in one turn. A notice can still start while you
speak; with voice paused, the answer is only written. While Telegram drives the
guide, the turn [runs from the chat](#while-telegram-drives-the-guide).

**These turns use tokens, also when you are away.** After a notice the guide can
send more work, and nothing limits how many turns can follow. To stop this,
untick **Sessions** in its `/tools`, or close it. Stop ends the running turn.

Work you do yourself in the other sessions gets no notice. A closed session
starts no turn: the next notice turn tells it. So does a request of the work the
guide sent that only you can decide, which also shows its row, unless
[voice](#voice) is on in the guide and not paused, with live voice or
text-to-speech: then a turn starts to say aloud what waits and in which session,
and it uses tokens too. The guide still cannot answer that request, and one you
resolve before the turn starts is not told. Text-to-speech reads the session on
screen, so there this holds only while the window shows the guide. A `/live`
call of the guide that is not paused starts that turn too, and GPT-Live is given
its answer to sum up aloud. While Telegram drives the guide,
[the chat asks the request](#while-telegram-drives-the-guide) instead, and one
that it cannot ask starts a turn. No notice moves the screen.

In the shared chats of the sessions it guides the guide reads and writes for
you. A message to you reaches it as a notice: it is told to answer only with
what you already decided, and to ask you otherwise. The other messages of the
work it sent start no turn and write no row: the guide is told of the latest
ones, cut short, with its next notice.

### While Telegram drives the guide

A guide handed over with [`/telegram on`](#telegram) goes on guiding, and the
chat gets what you would miss, as
[in the terminal](zen.md#while-telegram-drives-your-tab):

- The turns of the notices run from the chat, once it is free: no turn, queued
  message, question or menu that waits, or Goal or Planner reply. A tool consent
  that waits does not hold them back. The rows stay in the window. These turns
  use tokens too: to stop them, send `/telegram off`, then untick **Sessions**
  or close the guide.
- For the work the guide sent, the chat also asks the tool consents and the
  `Open tasks from previous sessions` offer of a new session, with
  `[project · title]` before the title. The app asks no access to a folder. The
  question stays in its session too: the first answer counts, and it closes
  there when you answer in the chat.
- Reply `/allow`, `/always`, or `/deny`, or tap the menu. The chat asks one
  consent and one menu at a time. A consent without a reply within 10 minutes is
  denied; a menu waits. An **Always** is kept by the session that asked, as if
  given there.
- Requests still open at `/telegram on` are asked then. After `/telegram off`
  they wait in their sessions only.
- What the chat cannot ask (a line of text, files to attach, a menu with focus,
  or a request over 512 KiB) you decide only in its session: a turn says so in
  the chat.
- What you started yourself in the other sessions is not asked in the chat, and
  their shared chats are not forwarded to it. The guide still cannot answer a
  consent.

### What goes to the provider

**What the guide reads in other sessions goes to the provider of its model, also
when those sessions use another provider.** This is what it reads
[in the terminal](zen.md#what-goes-to-the-provider), what you did yourself in
those sessions included. With live voice the provider also gets the audio of
your microphone (see [voice.md](voice.md#privacy-and-storage)).

### Limits

- No tool deletes a session, and only `sessions.send` closes one, with
  [`/exit`](#ask-for-it). Otherwise only you close them, by hand or when you
  [close a session that opened others](#closing-a-session-that-opened-others).
- A stop from the guide asks no confirmation. It stops the turn and its
  sub-agents but, like Esc, not the background commands.
- At most 20 notices wait for a turn; of older ones the guide is told only how
  many there were.

## Tool consent, menus, and requests

A tool that needs consent opens a sheet over the window, whichever tab shows,
with the tool, the command or title, the working directory, and the scope of
**Always allow**. The command is in a code box, whole and selectable; past
eight lines it scrolls inside the box. While the sheet shows, the window waits
for your answer: the composer takes your typing again once you answer.
**Allow once** is the default (Return); **Always allow** remembers the choice
(across sessions for `local.exec`, for the session for the other tools);
**Deny** (Esc) refuses the call. ← and → move the focus; Space does not
choose, as in the terminal. Return and clicks are ignored for half a second
after the sheet appears, after any other key it receives, and after a window of
the app becomes the active one again, as when you come back from another app,
so you pause before Return answers. Key repeats are always ignored, so a
keystroke meant for the composer or for another app cannot approve a call.
Neither can your voice in a [`/live` call](live.md#requests-by-voice): GPT-Live
is only told that a consent waits.

The menus of the commands (`/models`, `/think`, `/agents`, `/tools`,
`/skills`, `/sessions`, `/open`, and the others) open in a popover, and not
in a sheet of the window. The menus of a command you launch with a toolbar
button open under that button, with the arrow pointing at it; all the
others open above the composer, with the arrow pointing at the composer: a
command you type, a menu item, a toolbar button you choose from the
toolbar's overflow menu, and the menus the session asks for by itself. ↑
and ↓ move the highlight, typing filters the list, Return confirms, and Esc
cancels. A click outside the popover cancels the menu, like Esc. In a
menu with checkboxes, Space toggles the highlighted row. The list grows with
its rows up to a maximum height and then scrolls; it does not shrink while you
filter. A request for a line of text is a sheet of the window with a text
field, like the tool consent. `/open` lists the files, URLs, and attachments
of the conversation and opens the one you choose with its default
application.

## Status bar

The status bar is the last line of the composer, under a separator that runs
from edge to edge, as in the terminal's input panel. It has the fragments of
the terminal status bar, in its order and separated by the dot of the app (see
[Conversation](#conversation)), with the voice indicator after the first one,
drawn with an SF Symbol for each state:

- a red dot (`●`) while **Full Access** is on (see
  [Toolbar and menus](#toolbar-and-menus));
- while live voice or a `/live` call is on, its state, in every session, since
  it is one for the whole app (see [Voice](#voice)): `mic.fill` while it
  listens, `mic` while it starts and does not hear the microphone yet,
  `mic.slash` while it is paused, and `waveform` while an answer plays, which
  wins over the pause; the tooltip is `Voice mode: listening`,
  `Voice mode: starting`, `Voice mode: paused`, or `Voice mode: reading aloud`,
  followed by `in another session` where voice does not follow the session;
- the selected agent's name, the model, and the thinking level, with a spinner
  while a turn runs; the model is named as in the terminal, by the provider's
  model id (`claude-opus-5-5`, not the settings' `claude:claude-opus-5-5`);
- the context window, `used / max`, with a gauge. It shows from the start
  of the session, with the limit configured for the model in the settings
  (`0.0k / <max>`), until the first turn reports the window of the runtime;
  without a configured limit it appears with that first report;
- the elapsed time of the turn, live, then the duration of the last response;
- the token counts (`c:` cached, `p:` prompt, `g:` generated);
- the subscription usage (`d:` daily, `w:` weekly), when the provider reports
  it, cleared when `/subscriptions` changes the account;
- the git changes of the workspace (`N files +A -D`), refreshed after each
  command and after every tool that may have changed files, a shell command
  included, of the agent or of a sub-agent.

## Sessions

The sidebar has one group for each [project](#projects), by name, then one for
each other folder with an open session of the window. A session in a ZenCODE
[worktree](#worktrees) is in the group of its repository, which shows the
repository's folder also when that is not a project. A
group holds the sessions of the window in its folder and in ZenCODE worktrees of
it (see [Parallel sessions](#parallel-sessions)), then the saved sessions of
that folder, the newest first (sessions saved at the same time by name, as in
the terminal: `session 2` before `session 10`), with the age, the number of
messages, and the model. Its header has the folder's name, with the path when
another group has the same name, and a **+** whose menu opens a new session in
that folder: **New Session**, or **New Session with Worktree** (see
[Worktrees](#worktrees)). The context menu of the header has
**Remove Project…** (see [Projects](#projects)).
Folders with the same name share their saved sessions (see
[Project Key](zen.md#project-key)). A group starts open when the window has a
session in it. The search field filters the saved sessions of every group by
name or model, and opens all the groups while it filters. A checkmark marks a
saved session that a session of the group has loaded or saved, and its name is
bold when the selected session has it.

A click on a saved session shows it:

- when a session of the window already shows it or is loading it, in that
  folder or in another with the same name (such as a ZenCODE worktree and its
  repository), that session is selected;
- else, when the selected session is in that group, also in a worktree, it
  loads into that session;
- else a new session opens in the group's folder and loads it. If the new session
  first offers incomplete task graphs, it refuses the load: answer the menu,
  then click the saved session again.

The context menu of a saved session has **Load**, which does what a click
does, **Select for Deletion**, and **Delete…**. To remove several, ⌘-click a
row or choose **Select for Deletion**, then click rows to mark or unmark them
without loading them. A selection belongs to one group at a time, and its
group stays open. **Select All** marks only the filtered list of that group;
filtering a session out unmarks it. Click **Delete (N)…** and confirm once for
the selection, or **Cancel** to leave selection mode without deleting.
Selecting another session also ends the selection. Deleting needs a session of
the window open in that group: the selected one when it is there, else the
first one open there, and the result shows in its conversation. A deletion
applies to every folder with the same name, since they share their saved
sessions; when the sidebar lists several, the confirmation says so.

While a saved session loads from the
sidebar, a large spinner takes the place of the conversation, centered in
the chat, with the session's name and the step the load is at (reading the
saved session, closing the current session, loading the model and tools,
restoring the conversation), until the restored conversation, or the
failure of the load, appears. **Save** (⌘S) runs `/sessions save`. Save, a
load into a session, and a deletion are disabled while that session runs a line
or Telegram drives it; they select its Chat tab first. **New Session** (⇧⌘N)
is not a line of the session: it adds and selects a session in the window,
in the folder of the selected session, and it is enabled while a line runs or
Telegram drives that session too (see [Parallel sessions](#parallel-sessions)).
In an app opened from the Finder, with no session yet, **New Session** and
**New Session with Worktree** of the File menu are disabled.
The sidebar's part of the toolbar has **Add Project** and **Save**.
The rest of `/sessions` (`new`, a named snapshot, `compact`, `restore`) is
typed in the composer. A typed `/sessions new` replaces only the selected
session, and keeps the selection of the session it replaces: agent, model,
thinking level, tools, and skills.

### Parallel sessions

**New Session** adds another session to the window and selects it; it
never opens another window. The **+** of a project, a click on a saved
session, **Add Project**, **New Session with Worktree**, and `zen --ui` with
the app already open can add one too, in their folder. Every new
session, however you open it, starts clean, as a first launch of the app in its
folder: with no conversation, with the default agent of
that folder's project (the agent of `--agent`, when the app was launched with
one) and its tools and skills, with the `--model` and `--skills` of the launch,
and with the saved defaults for the rest. It never copies the agent, model,
thinking level, tools, or skills of another session. It runs beside the
others: a turn can run in each session at the same time, and adding a session
does not wait for a turn to end. The new session starts without the Telegram
link of the session that was selected.

Each group of the sidebar lists its sessions of the window, those in a worktree
too, in the order they opened, each by its title, or **New session** while it
has no title. A session in a worktree shows `Worktree NAME` under its title. A
session whose title is missing, or is shared with another session of the group,
also shows `Session` and the first eight characters of its identifier. The
selected session is checked and in bold (**Current session**).
Every other session shows, in place of the checkmark, a close button (**Close
session**) that runs `/exit` in that session; it is disabled while that session
would refuse the line (a turn is running). A [guided
session](#sessions-that-guide-others) also has a link mark, and a session other
than the selected one where live voice or a `/live` call listens has its voice
symbol.
Each row shows what its session does: a bubble with an exclamation mark while a
request waits for an answer, and a spinner while a turn generates or another
line works. A click on a row selects that session in the same window.

Every session runs on a runner of its own, with its own model backend. In every
session you can change the model, the agent, the thinking level, the tools, and
the skills while the other sessions work, and a change never interrupts their
turns. In the app `/models` and `/think` change only their session: they do not
save the model or the thinking level as the defaults of the settings, as they
do in the terminal. A change in a session therefore never reaches the sessions
opened after it, which start from the defaults of their folder and the
launch options (`--agent`, `--model`, `--skills`). **Full Access** belongs
to the session that switches it on, and to its sub-agents: the other sessions,
also those opened later, keep their own mode (see
[Toolbar and menus](#toolbar-and-menus)).

Sessions in the same folder share its files: a change one session makes is seen
by the others, and two sessions that edit the same file can conflict.

Close and Stop act on their own session only, except that `/exit` can also
[close the sessions it opened](#closing-a-session-that-opened-others): `/exit`
closes that session, the window closes after its last session, and Stop ends
the turn of the selected session, not the turns of the others. A saved session
loads into one session at a time (for a click in the sidebar, see
[Sessions](#sessions)). Any other load
of one that is open elsewhere, such as from a typed `/sessions`, is refused:
the requesting session shows `This session is already open elsewhere. Close it
there before loading it here.`, and it keeps its conversation and its draft.

## Telegram

A session can be handed to the linked Telegram chat, as `/telegram`
does in the terminal. The chat side (what it runs and what it receives) is
described in [zen.md](zen.md); this section is what the app does.
`/telegram` is offered only when Telegram is set up and paired (with
`zen --setup`); the setting is read again whenever the status bar is
refreshed. Otherwise every `/telegram` line answers `ZenCODE: unknown command
'/telegram'.`, as in the terminal.

- `/telegram` alone shows the link status.
- `/telegram on` hands the session to the linked Telegram chat.
- `/telegram off` takes it back.
- Any other argument answers `Usage: /telegram [on|off]`.

The app names itself `app` in the texts sent to the chat: for example, `/undo`
in the chat answers to use it in the app after `/telegram off`.

The notices of the channel show as message rows in the conversation: the
activation text `Telegram remote control is active.` with the linked chat, a
topic that could not be created, the poll-health notices, and the failures.
After the first activation the conversation gets the row `Session driven from
Telegram. Type /telegram off to take it back.`

`/telegram` and `/telegram off` run also while a turn runs, beside it.
`/telegram on` is refused while the session runs a line (a turn, or a command
waiting for an answer) with `ZenCODE: command '/telegram' is unavailable while
a prompt is running.` In the terminal `/telegram on` moves a running turn to
the chat; in the app, wait for the turn to end, or stop it, then send
`/telegram on`.

### While Telegram drives the session

The chat runs prompts, voice notes, `/plan`, `/goal`, `/review`, the replies to
pending questions, and `/allow`, `/always`, and `/deny`, as described for the
terminal in [zen.md](zen.md). The app keeps showing the conversation live
(the prompts from Telegram, the responses, the tool calls), but the session is
dormant: it accepts only `/telegram`, `/telegram off`, `/exit`, `/artifacts`,
and `/memory`; the other sessions work as usual, and a session that guides
others [goes on guiding](#while-telegram-drives-the-guide). `/artifacts` and
`/memory` still show and hide their sidebars, so the artifacts and the project
memory can be read meanwhile; `/memory context` and `/artifacts` with an
argument answer as usual. `/tasks` is refused like any other line, but the
**Tasks** button and **Session > Tasks** still show and hide the tasks sidebar,
which follows the graph meanwhile. The session refuses these with
`ZenCODE: this session is driven from Telegram. Use /telegram off to take
it back.`:

- any other line, `/voice` and `/live` included, and a live `@mention` to the
  shared chat;
- the Full Access toggle (⌃G, **Session > Full Access**);
- attaching files;
- loading a saved session into it, or deleting saved sessions through it, from
  the sidebar.

The prompts already queued wait, whole, and run after `/telegram off`. Stop has
no effect on a turn the chat runs: stop it from the chat. A question the
session had open in the window is asked again in the chat. The coordinator
turns that the shared chat asks for run from Telegram, which also relays the
room to the chat, as for the terminal (see [Shared chat](#shared-chat)). An
*Always* given in the chat is saved like one given in the app.

### Taking the session back

`/telegram off` shows only `Telegram remote control stopped.` Unlike the
terminal, it shows no `Catch-up from Telegram:` block, because the window
already showed everything live. A turn still running from Telegram goes on in
the window as its own: the prompts sent meanwhile are queued, the commands that
run during a turn run beside it, and Stop stops it.

### The link and the sessions

A `/sessions new` typed in the window or a loaded session keeps the link, and
the session's Telegram topic moves to it, named after the saved session or,
for a session never saved,
`<folder> · <last 8 characters of the session id>`, like the terminal. The link
is never saved: closing its session ends it. A session that New Session adds
starts without the link.

## Toolbar and menus

The toolbar has one group with the buttons for the agent, the model, and the
thinking level, as icons only (the status bar shows the agent, the model, and
the level), the buttons for the tools and the skills, and a
**Changes** menu (show changes, show changes with the diff, undo changes,
review changes). After a gap, the last group holds the **Chat** button, which
shows and hides the chat reader (as ⌃Y does), with a badge that counts the chat
messages you have not read, then the **Tasks** button, which shows and hides the
tasks sidebar (as `/tasks` does), with a badge that counts the task changes you
have not seen (see [Tasks sidebar](#tasks-sidebar)), then the **Memory** button,
which shows and hides the memory sidebar (as `/memory` does), without a badge,
and, always last, the **Artifacts** button, which shows and hides the artifacts
sidebar, with a badge that counts the artifacts you have not opened yet. Each
badge disappears at zero, shows `99+` past 99, and is read by VoiceOver as the
exact number. The menus of the command a button runs (the agent, the model, the
thinking level, the tools, the skills) open in a popover under that button, with
the arrow pointing at it; when the window is too narrow and you choose the
button from the toolbar's overflow menu, they open above the composer. The items
of the **Changes** menu and of the **Session** menu open their menus above the
composer.
While a prompt is running in the selected session, the buttons whose command
does not run during a prompt (the agent, the model, the thinking level, the
tools, and the skills) and the **Changes** menu are disabled until the line
ends, and the other sessions are not affected; **Chat**, **Tasks**,
**Memory**, and **Artifacts** stay available. The same commands from the
**Session** menu or typed in the composer are still refused, with the same
message.
The **Session** menu has Stop (⌘.), then **Show Chat Reader** (**Hide Chat
Reader**, ⌃Y) in a section of its own, then **Full Access** (⌃G) in a section
of its own, then **Voice Mode** and **Pause Voice** (**Resume Voice**) in a
section of its own, and repeats the agent, model, thinking,
tools, skills, tasks, changes, undo, and help items. Each of those items runs
the slash command it names, so everything is also available from the
composer; **Tasks** instead shows and hides the tasks sidebar, as its toolbar
button does. An item that runs a command selects the Chat tab first, so its
result shows; Stop, **Tasks**, and the **Memory** and **Artifacts** buttons
leave the tab as it is, and
the chat reader item and the **Chat** button select it only to open the reader (see
[Shared chat](#shared-chat)). **Voice Mode**, checked while `/voice` is on,
runs `/voice on` or `/voice off`, and **Pause Voice** (**Resume Voice** while
paused), enabled while `/voice` or a `/live` call is on, pauses or resumes it;
they have no shortcut (see [Voice](#voice)).

**Full Access** (⌃G) is the terminal's Ctrl+G: while it is checked,
`local.exec` and the destructive tools run without the consent sheet. It
bypasses the same approvals as the terminal (see [zen.md](zen.md)), and it
does not enable disabled tools or bypass the permissions of macOS. The commands
of `local.exec` then run without the
[command sandbox](zen.md#command-sandbox). The mode
belongs to the session shown, and to its sub-agents: a switch applies to them
also while a turn runs, from its next tool call, and the other sessions keep
their own mode. The session shows it, with a red dot as the first fragment of
its status bar and the terminal's message in its conversation (`Mode: full
access — local.exec commands run without approval.`, then `Mode: default —
local.exec approvals restored.`). It stays on after `/sessions new` and
`/sessions load` in the same window, which keep its runner. A session opened
later, also one that another session opens with the session tools, starts in
the default mode. It is never saved: every launch starts in the default mode.

## Keyboard shortcuts

| Keys | Where | What it does |
| --- | --- | --- |
| Return | Composer | Sends the prompt, or queues it while a turn runs; a line that starts with a mention goes to the shared chat at once |
| Shift+Return, Option+Return | Composer | Inserts a new line |
| ↑, ↓ | Composer | Recalls the previous or next prompt, from the first or last line of the field, unless the chat reader is open |
| ↑, ↓, Tab | Command and mention suggestions | Moves the highlight, completes the highlighted command or mention |
| Return | Command suggestions | Completes the highlighted command and sends it, unless it takes an argument |
| Return | Mention suggestions | Completes the highlighted mention, never sends |
| Esc | Command and mention suggestions | Hides the list until the next edit |
| ←, →, Home, End | Chat tab, reader open | Shows the previous, next, first, or last chat message, also from the composer |
| ↑, ↓ | Chat tab, reader open | Scrolls the chat message shown, also from the composer, ahead of the history and the suggestions |
| ⌃Y | Menu bar | Shows or hides the chat reader |
| ⌃G | Menu bar | Turns Full Access on or off, for the session shown |
| Esc | Chat tab | Denies the tool call while a tool consent waits, otherwise stops the turn (asking first) and, in the session live voice follows, the spoken answer of live voice; never clears the draft |
| Esc | Sub-agent tab | Does nothing |
| ⌘. | Window | Stops the turn, from any tab, asking first |
| Return, Esc | [Stop alert](#stopping-a-turn) | Return does nothing; Esc cancels the stop and the turn goes on |
| ←, →, Return, Esc | Consent sheet | Moves the focus, chooses the focused button, denies |
| ↑, ↓, Space, Return, Esc | Menu popover | Moves, toggles or chooses, confirms, cancels |
| ⌘F | Menu bar | Finds text in the transcript; Return selects the next match and Esc closes the search |
| ⇧⌘N | Menu bar | Adds a session to the window, in the folder of the selected session (see [Parallel sessions](#parallel-sessions)) |
| ⌘S | Menu bar | Saves the session |

## Commands

The app runs the shared slash commands of the Chat API, with its own
`/artifacts`, `/memory` (alone), `/tasks` (alone, or with `status`, `list`, or
`ls`), `/telegram`, `/voice`, `/live`, and `/exit`, and the
terminal's `/feature` and `/cron`.

| Commands | Notes |
| --- | --- |
| `/help` | Lists the commands you can run |
| `/models`, `/think`, `/agents` | Selection popovers; `/models` and `/think` change their session only and are not saved as defaults |
| `/subscriptions` | Selection popover of the accounts of the model's ChatGPT or Claude subscription, shown only with two or more accounts; the choice is saved for the session's project and the session uses it from its next turn, while the project's other open sessions keep their account until their session is recreated (see [Subscription Accounts](zen.md#subscription-accounts)) |
| `/tools`, `/skills` | Selection popovers; `/skills` also installs and uninstalls |
| `/feature` | Swift feature packages, with the Builder agent only, as in the terminal; see [Features](#features) |
| `/sessions` | List, save, new (this session only), compact, delete, restore |
| `/memory` | Alone, shows or hides the memory sidebar (see [Memory sidebar](#memory-sidebar)); `/memory context` prints the memory block of the last prompt and a wrong argument answers with the usage; every form runs while a turn runs |
| `/attach`, `/open` | Attachment picker and files, default application |
| `/artifacts` | Shows or hides the artifacts sidebar; runs while a turn runs |
| `/changes`, `/undo`, `/review` | Changes (`/changes diff`), undo, review (`/review [focus]`: after `/review` and a space the composer shows a `<focus>` guide, never inserted) |
| `/stats` | Requests, tokens, and times of the optional [usage statistics](zen.md#usage-statistics) (`today`, `week`, `month`, `all`), or the capability advice for the model bindings (`bindings`); runs while a turn runs |
| `/tasks` | Alone, or with `status`, `list`, or `ls`, shows or hides the tasks sidebar (see [Tasks sidebar](#tasks-sidebar)), also while a turn runs; `show`, `retry`, `cancel`, and `clear` answer in the conversation and are refused while a turn runs |
| `/plan`, `/goal` | Planning and goals |
| `/cron` | Prompts scheduled in your crontab, as in the terminal; see [Scheduled prompts](#scheduled-prompts) |
| `/telegram` | Status, `on`, `off` of the Telegram remote control; offered once Telegram is set up; `/telegram` and `/telegram off` run while a turn runs; see [Telegram](#telegram) |
| `/voice` | `on`, `off`, `pause`, `resume`, and alone to pause or resume live voice or local text-to-speech; runs while a turn runs; see [Voice](#voice) |
| `/live` | Conversation with GPT-Live about a session: `on`, `off`, `pause`, `resume`, and alone to start, pause or resume; offered with a ChatGPT subscription account; runs while a turn runs; see [live.md](live.md) |
| `/exit` | Closes the session, and the window with its last session; [asks about the sessions it opened](#closing-a-session-that-opened-others); refused while a turn runs |

### Features

`/feature` manages the Swift feature packages as the terminal's does (see
[builder.md](builder.md)), with the same actions, reports, and prompts, and
only while the session's agent is the Builder (`/agents Builder`); with any
other agent it answers that the command belongs to the Builder. It does not
run while a turn runs. Its confirmations (Yes or No, asked before `delete` and
`promote`) open in the menu popover, as the other requests of the session, and
the enable/disable menu of `/feature list` as a menu with checkboxes.
Cancelling a question cancels the command.

- `/feature <goal>` creates a feature. It asks nothing and scaffolds nothing
  itself: it runs the Builder's creation prompt at once, as a prompt you typed,
  with what follows `/feature` as the goal. The Builder picks the id, the
  names, and the template (basic Swift feature or MCP bridge), scaffolds a
  disabled draft, implements it, validates and builds it, and enables it only
  after both succeed; use `/tools` then to expose the feature in the
  session. A goal that starts with a subcommand word (`build`, `update`,
  `list`, ...) is read as that subcommand.
- `/feature` alone lists the features and prints the usage; it asks nothing.
- `/feature edit <id> [requirements]` does the same with the modification
  prompt; what you typed in the composer meanwhile is kept after the prompt.
- `/feature list`, `status`, `reload`, `enable`, `disable`, `build`,
  `validate`, `delete`, and `promote` work as in the terminal; `delete` and
  `promote` ask for a confirmation first.

### Scheduled prompts

`/cron` schedules headless prompts in the crontab of your user, as the
terminal's does (see [Scheduled Prompts](zen.md#scheduled-prompts-crontab)):
the same `list`, `add`, `remove`, `run`, and `mailto`, with the same checks and
messages, on the same ZenCODE block of the crontab, so the app and the terminal
see and change the same entries. `/cron add` schedules the prompt in the
session's folder, and `-agent` names one of the agents the session offers.
As in the terminal, `/cron` converts the lines that run ZenCRON (see
[Entries written by earlier versions](zen.md#entries-written-by-earlier-versions)).
The runs of cron start `zen`, not the app, so the privacy permissions of
scheduled prompts are those of `zen`. `/cron` is offered with every agent, and
does not run while a turn runs.

`/cron run <n>` starts the entry as cron would and answers at once; its report
is a message of the session that started it when the job ends, and the session
stays usable meanwhile. One `/cron run` runs at a time in the app, whichever
session started it; quitting the app ends it.

## Limits

Some features of the terminal chat are not in the app. They stay in the
terminal:

- Telegram differs from the terminal in two points: `/telegram on` is refused
  while the session runs a line, and `/telegram off` shows no `Catch-up from
  Telegram:` block (see [Telegram](#telegram)).
- Files are attached while no turn runs: the paperclip and composer drops are
  disabled during one.

## Package layout

`Sources/ZenApp` is a standalone SwiftPM package (`ZenApp`, product
`ZenCODE`, plus one library product per library target, for the Xcode
schemes of the previews). It depends on the root package through `path: "../.."`, only on
its public products `ZenCODECore` and `ToolCore`, and on
swift-markdown, which the root graph already resolves. The root graph never
depends on it.

| Target | Responsibility |
| --- | --- |
| `ZenAppTheme` | The palette of the terminal UI as SwiftUI colors, in dark and light, read from the shared `XTermPalette` of `ZenCODECore`, on which the target depends, and the glass helpers |
| `ZenAppMarkdown` | The Markdown renderer on swift-markdown: blocks, tables, diffs, and the syntax highlighter |
| `ZenAppSession` | The composition and the window model, without SwiftUI: one `ChatSessionHost` over the production runner for the sessions of the window, `ZenWorkspaceWindow` holding the sessions of the app's window, one slot per session on a runner of its own (`ZenWindowSession.runner`), the transcript projection, the line routing, the prompt history, the session's tabs with the model of each sub-agent tab, the session's shared chat (its observation of the room and the reader), the model of the memory sidebar (`ZenMemorySidebarModel`), the known projects with their saved sessions (`ZenProjectRegistry`), and the sessions that guide others (`ZenSessionGuide`) |
| `ZenAppTranscript` | The conversation views: prompts, tool calls, thinking, artifacts, summaries, notices, the task-graph and sub-agent cards, and the detail card of a sub-agent tab |
| `ZenAppControls` | The composer (with the completion of slash commands and mentions), the status bar, the consent sheet, the menu popover, and the request sheet |
| `ZenCODEApp` | The app shell: the app's window and the **Worktree** window, the menu bar, the sidebar of the projects and their sessions, the artifacts, memory, and tasks sidebars, the toolbar, the tab bar and the sub-agent tabs, the shared-chat panel, and the launch |

The package has no test target. Build it on its own:

```bash
swift build --package-path Sources/ZenApp
```

### SwiftUI previews in Xcode

Open `Sources/ZenApp/Package.swift` in Xcode. The `#Preview`s are in the
library targets `ZenAppTranscript` and `ZenAppControls`, and each library
target is also a library product so that Xcode creates a scheme for it.
Select the scheme of the file's target (for example `ZenAppTranscript`)
before you open the canvas: with the `ZenCODE` scheme Xcode tries to run the
previews in the executable and stops with the `ENABLE_DEBUG_DYLIB` error,
because a SwiftPM executable target cannot set that build setting. Keep new
previews in a library target, not in `ZenCODEApp`.

See [embedding.md](embedding.md) for the Chat API the app is built on, and
[architecture.md](architecture.md#target-layout) for its place in the layout.
