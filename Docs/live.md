# GPT-Live conversations

`/live` is a conversation by voice with OpenAI's GPT-Live about your chat
session, on your ChatGPT subscription, in the interactive terminal and in the
macOS app. The model of the session can be of any provider, as long as it is not
a [live model](voice.md#live-voice): it keeps doing the work in the chat, while
GPT-Live talks with you about it and passes it
[what you ask for by voice](#requests-by-voice). With a live model, which speaks
by itself, use [`/voice`](voice.md#commands).

ZenCODE reaches GPT-Live the way the terminal of Codex does. **This is not a
public API: OpenAI can change it or refuse it.**

## Requirements

- A Mac.
- At least one ChatGPT subscription account, added in `zen --setup` >
  **Providers and models**. Without one, `/live` is an unknown command.
- The **GPT Live** feature, installed from `zen --setup` > **Features** or with
  `zen --install-features gpt-live-tools`. It adds no tools, so `/tools` does
  not list it.
- The **Microphone** permission. macOS asks for it the first time, for the app
  that runs ZenCODE: your terminal, or `ZenCODE`.

With several ChatGPT accounts, a call uses the one the project uses (see
[Subscription Accounts](zen.md#subscription-accounts)).

## Commands

| Command or key | Effect |
| --- | --- |
| `/live` | Starts a call. While one is on, pauses or resumes it. |
| `/live on` | Starts a call. |
| `/live off` | Ends the call. |
| `/live pause` | Stops the spoken answer and closes the microphone. |
| `/live resume` | Listens again. |
| `Esc` | Stops the answer being spoken. While a turn runs, it also asks to stop the turn, as usual. |

The commands also run while a prompt is generating. Telegram, `zen -p`,
`--jsonl`, and ACP do not have them. A call never starts by itself, and the
choice is not saved: every new `zen`, or app, starts with it off.

`/live` and `/voice` are never on together: turning one on turns the other off.
On a live model `/live` does not start. Selecting a live model during a call
ends the call, and [live voice follows that model](voice.md#starting-and-stopping).

Once the call is open, a notice names the model, when the server tells it, and
says whether GPT-Live sees the screen and what goes to OpenAI. The terminal's
input panel shows `live starting`, `live on`, `live speaking`, or
`live paused`; the status bar has the
[symbols of live voice](voice.md#what-the-interface-shows).

## Which session the call is about

The call is about one chat session: it reads it, sees what it shares, and your
requests by voice go to it. A change of model, agent, or tools in it leaves the
call on, unless the new model is a live one.

**In the terminal** the call follows the session you are in. After
`/sessions new`, or loading a saved session, a new call opens about that
session. A paused call stays paused.

**In the macOS app** there is one call for the whole app, and it stays on the
session where you started it, whatever the window shows. The row of that session
in the sidebar has the voice symbol, and only in that session `Esc` stops the
spoken answer.

- `/live` or `/live on` typed in another session moves the call there.
- `/live off`, `/live pause`, and `/live resume` act on the call wherever it is,
  and answer where you typed them.
- `/voice on` in another session ends the call and starts voice there.
- `/live` or `/live on` typed in a session with a live model moves voice there
  instead: the call ends and voice follows that model.
- A new or loaded session in the session of the call takes the call with it.
  Closing that session ends the call.

## What GPT-Live knows and does

- It hears you, answers by voice, and can see the shared screen. It has no
  tools: it cannot read or change files, run commands, or look anything up. The
  session does that, when you [ask for it](#requests-by-voice).
- ZenCODE tells it how to behave, for example to keep its answers short and
  never to report work as done before the session says so. These are
  instructions to a model, which may not follow them: the chat shows what was
  really asked and done.
- When the call opens, it gets the latest messages you and ZenCODE wrote in the
  chat: at most 40 and about 12 KB, long ones shortened, without tool calls and
  their results.
- While the call is open and not paused, it is told what happens in the session,
  also in the work you start by typing: when a turn starts and ends, what the
  model writes in it, the messages an agent sends you, and that a consent waits.
  It is asked to sum up the results aloud.
- A call that you resume, or that reconnects, also gets the last things said in
  it.
- It speaks the response language of the setup, else the system one, unless you
  ask for another.

## Requests by voice

Ask for work as you would say it. GPT-Live is told to pass to the session what
concerns the project or the computer, current facts, corrections to the work in
progress, requests to stop it, and your answers to the questions of the agent.
The session works on it as on a typed prompt: with its model, tools, consents,
history, plans, and sub-agents.

- A request that starts a turn shows in the chat as GPT-Live passed it on, which
  may not be your exact words, followed by the written answer. The terminal heads
  it `By voice:`. GPT-Live sums the answer up aloud.
- What GPT-Live answers by itself is only heard. The model of the session gets
  what you and GPT-Live said since your previous request together with your next
  one. The chat does not show it.
- **While a turn runs**, the request goes to that turn: its model reads it as
  soon as the tool it is running ends, also a request to stop. Such a request
  shows in the `Chat` reader of the shared chat (Ctrl+Y, see
  [terminal](zen.md#live-agent-chat) and [app](app.md#shared-chat)), not in the
  conversation. To stop at once, press `Esc`: it does not wait for a model, and
  asks before it stops the turn, as usual.
- If the turn ends without reading it, the request waits in the prompt queue. If
  you stopped the turn, it is not done, and GPT-Live is told to tell you.
- When the session is busy and no turn can take the request, it waits in the
  prompt queue, and GPT-Live is told its position.
- **Consents are given on screen only.** GPT-Live is told that one waits, with
  the name of the tool and nothing else. It is not told about menus and other
  requests on screen: answer them there.
- What you say is never a command or an `@mention`. A request can answer a
  question of the [Planner](planner.md) or of a `/goal`, but it never approves a
  plan: after `/plan approve`, write the Goal. Until then, no request by voice is
  taken.
- A request that starts a turn takes the files you attached with `/attach`, as a
  typed prompt does.
- **In the app**, you can remove a request that waits in the queue, and GPT-Live
  is told. If you attach files while a request waits, that request takes no
  attachments.

## Screen

GPT-Live sees the screen only while the session of the call shares it. Ask for
the share by voice or in the chat: the model of the session starts
`macos.screen`, so it must accept images, and the share needs the `macos-tools`
feature and the Screen Recording permission (see
[Screen sharing](voice.md#screen-sharing)).

The images of the share go to the call as video, when the server accepts it.
With video, GPT-Live is told to answer by itself about what it sees, and to ask
the session when something has to be done on it or small text has to be read.
Without video it is told to ask the session about anything on screen, and the
notice at the start says `It does not see your screen.`

## Pause, reconnection, and end

- After 5 minutes without speech the call pauses itself, and the microphone is
  off. It never does while a turn runs. `/live resume` listens again.
- A pause closes the call, and resuming opens a new one. While the call is
  paused you hear nothing about the work: read it in the chat.
- Neither a pause nor the end of the call stops the work you asked for.
- When the connection drops, GPT-Live closes the call, or the default microphone
  or speaker changes, ZenCODE opens it again by itself, up to three times in a
  row. Then it says `Live: the call ended.` with the reason, and `/live on`
  starts it again.
- When Telegram drives the session, the call ends, and no request by voice is
  taken. After `/telegram off`, `/live on` starts it again.

## Model, voice, and usage

- The server chooses the GPT-Live model. The environment variable
  `ZENCODE_GPT_LIVE_MODEL`, set for `zen` or the app, asks for another one.
- ZenCODE does not choose the voice: it is the one chosen in ChatGPT.
- Calls count against the limits of your ChatGPT plan. A request by voice also
  uses the model of the session, as a typed prompt does.

## What goes to OpenAI

A call sends to OpenAI, **also when the model of the session is of another
provider**:

- the audio of your microphone;
- the recent text of the chat, and the name of the project folder;
- while the call is open and not paused, what happens in the session, also for
  typed prompts: what the model writes, the messages an agent sends you, the
  error of a turn that fails, and the name of a tool that waits for your
  consent. Each of these texts is at most 4,000 bytes, without blocks of code;
- the shared screen, while GPT-Live sees it.

The words of the call also go to the provider of the session's model: with a
request, ZenCODE adds the transcription of what you and GPT-Live said since the
previous one. The session keeps it in memory with the request, so the provider
gets it again with the later prompts of the session.

ZenCODE writes neither the audio nor that transcription to disk or to its logs.
The requests and their answers are part of the chat, which is saved as usual; a
saved session does not hold the spoken exchanges.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| `ZenCODE: unknown command '/live'.` | Use a Mac, and add a ChatGPT subscription account in `zen --setup`. |
| `ZenCODE: no installed and enabled feature can make live calls.` | Install or enable **GPT Live** in `zen --setup` > **Features**. |
| `ZenCODE: /live is available only in the interactive terminal.` | Run `zen` in an interactive terminal, or use the app. |
| `Microphone access is not granted.` | Allow your terminal app, or ZenCODE, under *System Settings > Privacy & Security > Microphone*, then run `/live` again. |
| `Live: the selected model is a live model and already speaks by itself, so /live does not start.` | Use `/voice`, or select another model with `/models`. |
| `The ChatGPT Subscription sign-in has expired.` | Sign in again with `zen --setup`. |
| `GPT-Live is not available with this ChatGPT plan (HTTP 403)` | Your plan does not give access to GPT-Live. Use another account. |
| A message about a usage or rate limit | Wait until the limit ends. |
| `The GPT-Live request failed with HTTP …` | OpenAI refused the request. Try again later; the route is not public and may have changed. |
| `GPT-Live is not responding.` or `GPT-Live cannot be reached.` | Check the network, then run `/live on`. |
| `The live call could not connect.` or `The live call did not connect in time.` | Check the network, then run `/live on`. |
| `Live: GPT-Live reported a problem: …` | The call stays open. If it stops answering, run `/live off`, then `/live on`. |
| GPT-Live says that it does not see the screen | Ask to share it, by voice or in the chat. With `It does not see your screen.` at the start, the call has no video. |
| GPT-Live says that ZenCODE did not take the request | It is told why, and asked to tell you. After `/plan approve`, for example, write the Goal first. |
| `ZenCODE: a request by voice was not done: …` | A request that waited did not run. The rest of the line says why. |
| GPT-Live says it passed a request on, but nothing happens | Look at the screen: the request may wait in the queue, or behind a consent or a menu. During a turn it is in the `Chat` reader. If it is nowhere, ask again or write it. |
