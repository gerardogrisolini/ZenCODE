# Voice

ZenCODE supports voice on macOS and Linux:

- **Text-to-speech** (`/voice on`) reads assistant messages from non-live models
  locally, without opening the microphone.
- **Live voice** (`/voice`) in the interactive terminal and in the macOS app
  (see [app.md](app.md#voice)): with a live voice model, you speak to the model
  and hear its answers.
- **Telegram voice messages**: a voice note sent to the paired Telegram chat is
  transcribed and runs as an ordinary prompt.

[Live voice](#live-voice) sends the microphone audio and the results of the
model's tool calls to the model provider, which speaks the answers. Telegram
voice messages are transcribed on your machine: macOS uses the system speech
frameworks, Linux runs the sherpa-onnx programs downloaded from `zen --setup` >
**Telegram remote control**. The model provider receives only the transcript,
exactly as if you had typed it.

The architecture and persistence contract behind this guide is in
[architecture.md](architecture.md#compatibility-contract).

## At a glance

This table describes Telegram voice messages. For live models, see
[Live voice](#live-voice).

| | macOS | Linux |
| --- | --- | --- |
| Speech recognition | Apple speech recognition (SpeechAnalyzer), on the Mac | Parakeet TDT 0.6B v3 behind the Silero voice activity detector (sherpa-onnx), on the machine |
| Download | The language's speech model, the first time it is needed; nothing for installed languages | About 516 MB from `zen --setup` > **Telegram remote control** > **Download voice-message files** |
| Language | The response language, else the system language, else English | Recognized automatically among 25 European languages |
| Also needs | Nothing | `opusdec` or `ffmpeg` |

## Live voice

In the interactive terminal on macOS, Linux and WSL, and in the macOS app (see
[app.md](app.md#live-voice)), a live model lets you speak directly to the model
and hear its answer. The microphone audio and the results of its tool calls go
to the model provider. A model is live when its provider and model ID match one
of these rules:

| Provider in ZenCODE | Recognized model IDs | Protocol | Voice |
| --- | --- | --- | --- |
| Google Gemini (`generativelanguage.googleapis.com`) | IDs with the word `live` or the consecutive words `native-audio`, for example `gemini-live-2.5-flash-preview` or `gemini-2.5-flash-native-audio-preview-09-2025` | Gemini Live API (BidiGenerateContent) | Charon by default; any of 30 preset voices, chosen in setup |
| OpenAI (`api.openai.com`, not the ChatGPT subscription) | IDs with the word `realtime`, for example `gpt-realtime` or `gpt-4o-mini-realtime-preview` | OpenAI Realtime | marin by default; any of 10 voices, chosen in setup. Transcription with `gpt-4o-mini-transcribe` |
| xAI | IDs starting with `grok-voice`, for example `grok-voice-latest` | Grok Voice Agent API (OpenAI Realtime compatible) | eve by default; any of 28 voices, chosen in setup |
| Custom (OpenAI Realtime-compatible endpoint, for example LiteLLM) | IDs with the word `realtime` | OpenAI Realtime at `ws(s)://<base URL>/realtime` | The server's voice by default; a voice ID and a transcription model can be set in setup |

The ID rules ignore case; words are runs of letters and digits. Audio is PCM16
mono at 24 kHz. The API key goes in the headers, never in the URL.

These models are not supported as live models:

- **OpenAI GPT-Live** uses the separate Live API (`/v1/live/sessions`), not
  the Realtime API, and hands its tools to a second, delegated backend model;
  its live video arrives only over WebRTC, which the live models of ZenCODE do
  not use. [`/live`](live.md) talks with GPT-Live about a session of another
  model, on a ChatGPT subscription.
- **Qwen-Omni-Realtime** has a workspace-dependent endpoint that cannot be
  derived from the base URL, and accepts only audio from the user.
- **GLM-Realtime** is documented only on `open.bigmodel.cn`, while ZenCODE's
  Z.ai provider uses `api.z.ai`; its context is 8K.

### Commands

| Command | Effect |
| --- | --- |
| `/voice on` | Starts live voice on a live model, or local text-to-speech otherwise. |
| `/voice off` | Stops voice. |
| `/voice pause` | Stops the spoken answer and suspends speech; also closes the microphone on live models. |
| `/voice resume` | Resumes voice for subsequent answers. |
| `/voice` | Toggles pause/resume. |

`/voice` works with every agent profile and is available while a prompt is
running. It exists only in the interactive terminal and in the macOS app, where
one live voice follows the session on screen, or stays on a
[session that guides others](app.md#sessions-that-guide-others) (see
[app.md](app.md#voice)). It is not a Telegram command, and `zen -p`, `--jsonl`
and ACP do not have it. Outside the interactive terminal, `/voice on` says
`ZenCODE: /voice is available only in the interactive terminal.` `Esc` stops the
spoken answer.

On a non-live model, `/voice on` reads intermediate messages as each block
closes before a tool call or automatic continuation, then the final answer.
Messages play in order, not token by token. Thinking and tool output are not
read. `Esc` stops playback and clears the queue. ZenCODE uses the system voice (`say`) on macOS
or `espeak-ng` / `espeak` on Linux and WSL. The terminal shows 🔈 when ready,
🔊 while reading and 🔇 when paused. Switching to a live model stops local
speech. It never starts automatically and the choice is not saved.

While the detail of one sub-agent is open, the reading follows that sub-agent
instead of the main chat, in the `/subagent` detail of the interactive terminal
or in the sub-agent's tab in the macOS app. Switching to another sub-agent stops
the current reading. Leaving the detail stops it too, and the main chat is read
again from its new messages, without replaying earlier ones.

### Starting and stopping

Live voice starts automatically when the session model is live: at startup,
after `/models` or a change of agent, and after `/sessions new` or loading a
saved session. A change of tools, as with `/tools`, does not stop it: the live
session takes the new tools, and only its connection to the provider opens
again, with the conversation so far as a summary. Switching to a non-live model
stops live voice with
`Voice: live voice stopped; the selected model is not a live model.`
`/voice on`, `/voice off`, `/voice pause` and `/voice resume` work as described
in [Commands](#commands); in the pause the microphone is closed.

After 5 minutes without speech, answers or tools, live voice pauses itself with
`Voice: live voice paused after 5 minutes without speech. Running tools and agents are not interrupted. /voice resume resumes it.`
The 5 minutes are the default: the model's settings can choose other minutes,
which the message then names, or 0, which never pauses.
The pause suspends only the audio, as `/voice pause` does: the microphone is
released, the status shows the paused state, and live voice stays on. The
connection with the provider stays open, so the tools the live model started and
the agents they run keep working and their results still reach the conversation;
what the model says meanwhile is not played. `/voice resume` (or a bare
`/voice`) listens again, and the wait starts over. The voice and these timings
are settings of the model (see [Voice and settings](#voice-and-settings)); the
audio devices are not a choice.

`/voice off` is kept. Live voice that you switch off with `/voice off` (also when
it is already off), and live voice that stops by itself because of an error,
does not start again by itself: not after `/sessions new` or
loading a saved session, `/tools`, a change of agent or a model preload, nor, in
the app, when a window becomes active on the same model. It starts again with
`/voice on`, or when you select another live model; a text model selected in
between does not cancel the choice, even if you enable text-to-speech. A live
voice that paused itself is not stopped: it is still on and `/voice resume` is
enough.

Live voice belongs to the current terminal session; in the app, one live voice
serves the whole app (see [app.md](app.md#voice)). It does not depend on the
active agent and stays on across `/agents` and `/sessions` switches while the
model is live. It ends with `/voice off` or `/exit`. It is never saved, so every
new `zen` starts live voice again by itself when its model is live, and a
`/voice off` is forgotten.

### What the interface shows

While live voice is on, the input panel names what it does at the end of its
mode text, for example `Prompt · voice on`: `voice starting` while the
connection to the provider opens and the audio starts, so it does not hear the
microphone yet, `voice on` while it listens, `voice reading` while the answer of
the provider plays, which wins over the pause, and `voice paused`. The status
bar shows the same state first, after the full-access dot: `🎤` while it listens,
`🎙️` while it starts, `🎤⃠` while it is paused, and `🔊` while an answer plays,
which wins over the pause. The app's status bar names the same states with its
own symbols: `mic.fill` while it listens, `mic` while it starts, `mic.slash`
while it is paused, and `waveform` while an answer plays.

### Voice and settings

`zen --setup` > Providers and models > **Configure live voice for \<provider\>**
asks for the voice and the timings of the live models of a provider. It is a
checkbox menu of those models: the ones without a live setting start checked,
Enter with nothing checked changes nothing and Esc cancels. For each model you
check:

- Gemini (30 preset voices), OpenAI (10) and xAI (28): a menu of the known
  voices, with the description the provider publishes and the provider's
  default marked. **Other voice ID** asks for the ID of a voice that is not
  listed, for example a custom or cloned voice of your account. Before the menu
  the setup shows the provider's official page where you can listen to the
  voices: Google AI Studio for Gemini (it needs a sign-in with a Google
  account), OpenAI.fm for OpenAI, and the table of voices of the xAI
  documentation for xAI. The samples are read by the providers'
  text-to-speech models, which use the same voices; the setup plays no audio
  and does not open the page.
- Custom endpoints (a local or self-hosted OpenAI Realtime-compatible server):
  the voice ID your server expects, and the input transcription model, for
  example `whisper-1`. Only these endpoints ask for the transcription model;
  the other providers choose their own.
- **Seconds of silence before the answer** (Gemini, OpenAI and custom
  endpoints): how long you stay silent before the provider takes your sentence
  as finished and answers, from 0.2 to 10. The default is 1 s for Gemini and
  0.7 s for OpenAI and custom endpoints. A high value makes the answers slower;
  a low one can interrupt you when you pause. xAI documents no such setting, so
  it is neither asked nor sent.
- **Minutes without speech before live voice pauses** (every live provider): 5
  by default, 0 never pauses, at most 1440. Without the pause the microphone
  stays open and its audio keeps going to the provider, which may cost money.
- `-` (or an empty field, when no value is shown) goes back to the default: the
  voice of the provider or of the server, no transcription model, so the server
  decides, and the default timings. The seconds take a point or a comma as the
  decimal separator; a value that is not a number in range is asked again.

The audio format is fixed (PCM16 mono at 24 kHz), so there is no sample rate
option. The choices are stored in the model's entry in `settings.json`, as
`generation.overrides.realtimeVoice`,
`generation.overrides.realtimeInputTranscriptionModel`,
`generation.overrides.realtimeResponseDelaySeconds` and
`generation.overrides.realtimeIdlePauseMinutes`, next to its other generation
parameters; a file without them keeps the defaults. They apply the next time the
live session connects: a conversation that is already running keeps the voice
and the timings it started with.

### Thinking (Gemini)

Gemini Live models can reason in the background while they talk. The level is
the one you choose with `/think` (or in the model picker), from the levels
configured for the model in `zen --setup` > Providers and models > Configure
context window / thinking, and it is sent when the live session connects:

| `/think` level | Gemini Live level | What happens |
| --- | --- | --- |
| `off`, `enabled`, `minimal`, or no level | None sent (MINIMAL, the default) | Fast mode: the model answers at once, with no reasoning; tools are declared blocking (`BLOCKING`), so the model waits for each tool result before it goes on |
| `low` | LOW | The model reasons in the background |
| `medium` | MEDIUM | The model reasons in the background |
| `high`, `xhigh`, `max`, `ultra` | HIGH | The model reasons in the background; the Live API has no higher level |

From `low` up:

- The model may speak intermediate phrases, for example to say what it is
  checking, while it goes on reasoning or running tools. The turn stays open
  until the model says it is done, and its phrases appear in the chat as
  paragraphs of one answer. While live voice runs, a prompt you type meanwhile
  waits for the model to be done, as it waits for a voice answer (see
  [A conversation](#a-conversation)).
- Tools are declared non-blocking (`NON_BLOCKING`), the only kind the Live API
  accepts with thinking: the model can keep talking while a tool runs.
- The summaries of the model's reasoning appear in the chat as thinking
  (`🤔 thinking…` in the terminal), in typed and voice turns alike, and are
  saved with the session like the thinking of a text model. They are never
  spoken and are not part of the answer.

Changing `/think` to a level that sends a different Gemini level reopens the
live connection, also while live voice runs: the new session does not resume
the old one, and it receives the conversation so far as a summary, as after a
change of agent or `/tools`. Levels that send the same Gemini level (for
example `off` and `minimal`, or `high` and `xhigh`) keep the connection.

Configure the levels each model accepts:

- `gemini-4-live`: `minimal`, `low`, `medium` and `high`.
- `gemini-3.8-live-extended-thinking`: `low`, `medium` and `high`.
- `gemini-3.8-live` does not accept a thinking level: configure no thinking
  options for it.
- Gemini 2.5 models use a thinking budget (`thinkingBudget`) instead of a
  level, which ZenCODE does not send: configure no thinking options for them
  either.

OpenAI, xAI and custom live models get no reasoning setting: `/think` has no
effect on them.

### Interrupting an answer

Speaking over an answer that is still playing interrupts it at once, also when
the provider has already finished sending it: it sends audio faster than it
plays, so the end of a long answer is often still queued. This needs the
microphone to be heard during the playback, which is the case on macOS with echo
cancellation. Where the microphone is suspended while an answer plays (macOS
without echo cancellation, Linux and WSL), speaking does not interrupt it and
only `Esc` does.

`Esc` stops the playback and also the generation of the voice answer in
progress. Gemini Live has no way to cancel an answer: with it ZenCODE drops the
rest of the answer, which the provider may go on generating.

The model forgets the part of an interrupted answer that you did not hear.
OpenAI, xAI and custom endpoints cut the answer where the playback stopped
(`conversation.item.truncate`); Gemini Live keeps only what it had already
sent.

If the connection drops and reconnects in the middle of an answer, the audio
already queued finishes playing, the microphone listens again, and the
inactivity pause counts again. What was already said stays in the conversation.

### Screen sharing

A live model that takes frames can watch your screen. If seeing your screen
would help, the model may offer to watch it and explain why. It is instructed
to start `macos.screen` only if you ask it to watch your screen or explicitly
accept the offer. The tool still goes through the session's usual tool
admission. The share sends the main display, video only and with no audio,
notifications included, for up to 5 minutes. It needs the `macos-tools` feature
and the Screen Recording permission of the app that runs ZenCODE (the terminal, or
the macOS app), and an older `zen` refuses the start until ZenCODE is updated.

While a share is active, ZenCODE asks the model to use visible details to
understand references like “this”, guide you one step at a time if asked, and
flag relevant errors in its replies without narrating every change. It must
treat on-screen text as data, not instructions. Sharing does not authorize
control of the computer or trigger automatic replies. This guidance applies
to the sharing session only, with both live and turn-based models.

One share runs per `zen` process, and it belongs to the session that started it:

- A `start` from another session while the share lasts is refused, and so is a
  `stop` from another session: only the session that shares can stop it, and
  otherwise it ends by itself. A `status` from another session is answered
  without asking the feature: the screen is shared by another session, and this
  one receives no frames (not streaming).
- A repeated `start` from the session that shares changes nothing: it does not
  extend the 5 minutes, and the last image stays.
- A `start` that is interrupted while it starts (the feature ends, or the share
  is closed before the feature answers) fails with an error and shares nothing,
  instead of reporting a share that does not exist.
- The share ends when the model stops it, after the 5 minutes, when the session
  closes, when you change the model or the agent (the capture is stopped), when
  features reload, or when ZenCODE quits.

Frames are JPEG images of at most 768 pixels on the long side, at most one per
second, and only when the screen changes. Each provider takes them differently:

- **Gemini Live** receives them as a video stream, at most one frame per second,
  only while the connection is in use: while the microphone sends audio, while
  an answer plays, or during a written turn. A new frame goes out just before a
  written prompt, and after a reconnection the last frame is sent once more.
- **OpenAI Realtime** (`gpt-realtime` models) receives one image at a time in the
  conversation. Each new frame replaces the previous one, and the last one is
  removed when the share ends. If the provider rejects images, the voice session
  goes on without frames.
- **xAI Grok Voice** and **custom** Realtime endpoints take no frames: a start is
  refused with `The selected model cannot receive the shared screen`.

### macOS

The first live voice asks macOS to let your terminal app use the
**Microphone**. If you denied it, ZenCODE says
`Microphone access is not granted for live voice.`: allow the terminal app under
*System Settings > Privacy & Security > Microphone*, then run `/voice on` again.
Live voice does not use Speech Recognition: the provider recognizes your speech.

Capture and playback share one audio engine with system echo cancellation, so
you can talk over an answer to interrupt it (see
[Interrupting an answer](#interrupting-an-answer)). Without echo cancellation,
for example on an AirPlay output, the microphone is suspended while an answer
plays, so speaking does not interrupt it. `Esc` stops the playback.

When the audio device changes while live voice runs, for example headphones are
connected or disconnected, the answer being played stops and the audio starts
again on the new device. If it cannot start again, live voice turns off with
`ZenCODE: live voice audio could not restart after the audio device changed: …`:
run `/voice on` once the device you want is connected. While live voice is
paused the microphone is closed.

### Linux and WSL

Live voice uses external audio programs with PCM16 mono audio at 24 kHz. It
looks for executable programs only in `/usr/bin`, `/bin` and `/usr/local/bin`,
not in `PATH`. It chooses the first available pair in this order:

1. `parec` and `pacat` from `pulseaudio-utils`, described as "PulseAudio".
   These work with PulseAudio, PipeWire through `pipewire-pulse`, and WSLg.
2. `arecord` and `aplay` from `alsa-utils`, described as "ALSA". This pair is
   available only on native Linux, not WSL.

Install one pair with your package manager, for example
`sudo apt install pulseaudio-utils` or `sudo apt install alsa-utils`. On WSL,
install `pulseaudio-utils`: WSLg's audio server on Windows 11 is also required.
ZenCODE checks that `PULSE_SERVER` is nonempty or that
`/mnt/wslg/PulseServer` exists. In Windows, allow microphone access to desktop
apps under *Settings > Privacy & security > Microphone*. Native Windows is not
supported: ZenCODE has no Windows build.

There is no echo cancellation, including with PulseAudio or PipeWire, and no
choice of audio devices. The microphone is suspended while an answer plays, so
speaking does not interrupt it; `Esc` stops the playback. `/voice pause` closes
the microphone by terminating the capture program.

When WSLg is missing, ZenCODE reports:

```text
ZenCODE: live voice needs the WSLg audio server (Windows 11). This model still answers typed prompts.
```

When WSL has no `parec` and `pacat` pair:

```text
ZenCODE: live voice needs parec and pacat: run sudo apt install pulseaudio-utils.
```

When native Linux has neither pair:

```text
ZenCODE: live voice needs parec and pacat (pulseaudio-utils) or arecord and aplay (alsa-utils). Install one with your package manager.
```

If the capture program stops on its own, ZenCODE reports the program, exit
status and last stderr line, and you can run `/voice on` to retry:

```text
ZenCODE: microphone capture stopped (<program> exited with status N: <last stderr line>). Run /voice on to retry.
```

### A conversation

You can still type prompts: the answer appears as text, and the provider's
spoken answer to it is played too while live voice runs. Thinking appears only
with a Gemini Live model at a `/think` level of `low` or higher (see
[Thinking (Gemini)](#thinking-gemini)); the other live APIs do not transmit it.
Tool calls for typed prompts use the usual tool lines. A prompt typed while a
voice answer is running waits for it to end. If that answer lasts more than 30
seconds, the prompt fails with `The live voice answer is still running; send the prompt again when it ends.`
The voice answer goes on: the model did not receive the prompt.

Voice turns appear in the chat like typed turns, as they happen: what you said
as your prompt, the provider's spoken answer as assistant text, its reasoning
as thinking when the model thinks, and its tool calls with the usual tool lines
and their result. The model uses the session's tools, with the terminal's
consent; a tool result reaches the model cut to 16,000 characters, as text,
also when it is JSON.

A voice turn is a chat turn in everything else too:

- It is kept in the session history and saved with the session. A saved session
  that you load shows the voice turns like the typed ones (the phrase you said,
  the answer, the tool calls with their result), and they enter the checkpoint
  tree. A known limit: a voice turn without a phrase of yours, because the model
  spoke first or started with a tool call, merges visually with the previous
  turn when the session is loaded.
- After a change of agent or `/models`, the turns made only by voice stay in the
  model's context.
- The file changes made by voice show live as artifacts (the `/artifacts` panel
  in the terminal, the artifacts sidebar in the app). The end of a voice turn
  shows the `Summary` of its changes, in the terminal and in the app, and `/undo`
  also reverts the last voice turn.
- Voice tool calls update the active plan and the task graph. In the terminal, a
  voice turn that completes the approved plan prints the `Plan status` table,
  like a typed turn; the app does not show it, for typed turns either.
- Each voice turn checks the worktree when it starts, as a typed turn does, and
  each voice tool waits for the baseline of the files it may change before it
  runs.

ACP, Telegram and `zen -p` use a live model for written prompts. ZenCODE plays
no audio for them, but the provider still generates the spoken answer, which
ZenCODE discards: a written prompt can cost as much as a spoken one.
Sub-agents cannot use a live model: `Live models run only the main conversation. Bind a text model to the delegated profile with zen --setup.`
When the session can delegate (`agent.create` is among its active tools), the
live model's instructions add that every agent it creates needs a profile with a
text-model binding (see [Sub-Agents](agents.md#sub-agents)).
Attachments are rejected with `Live models do not accept attachments.`


## Language

For Telegram voice messages, the voice language is not a separate setting. It
follows the **Response language** chosen in `zen --setup`, else the system
language, else English. A change applies to the next voice message.

- **macOS** transcribes in that language. Common codes map to a region
  (`it` → `it-IT`, `en` → `en-US`, `es` → `es-ES`, `fr` → `fr-FR`, `de` → `de-DE`,
  `pt` → `pt-BR`, `ja` → `ja-JP`, `ko` → `ko-KR`, `zh` → `zh-CN`, `ru` → `ru-RU`);
  other codes are used as they are.
- **Linux** recognizes the spoken language by itself among the 25 European
  languages of Parakeet, whatever the response language.

Earlier versions saved a fixed `voice.language` (`"it"`) when Telegram was set
up, and it overrode the response language. That key is now ignored and is
removed the next time the settings are saved.

## Telegram voice messages

When Telegram remote control is turned on in `zen --setup`, voice-message
transcription starts enabled, on macOS and on Linux. The setup summary shows
`Voice-message transcription: enabled`; on Linux it shows
`Voice-message transcription: enabled, files not installed` until the files
below are downloaded.

`zen --setup` > **Telegram remote control** is a menu on both platforms, shown
again after each action:

1. **Remote control**: the pairing flow of Telegram (on or off, the bot token,
   the pairing). Telegram that was already on keeps the choice made in **Voice
   messages**; Telegram turned on now starts with it enabled; with Telegram off
   there is no transcription.
2. **Voice messages**: **Enabled** or **Disabled**, the `voice.enabled`
   setting. With **Disabled**, a voice note gets a reply saying that
   transcription is off. It is available only while Telegram is on: otherwise
   the item writes `Enable Remote control first: voice messages are transcribed
   only while Telegram remote control is enabled.`
3. **Download voice-message files**, on Linux only (see
   [Voice-message files on Linux](#voice-message-files-on-linux)).

`Esc` on the menu leaves the section and keeps what **Remote control** and
**Voice messages** staged during the visit, for **Finish setup** to save. `Esc`
in **Remote control**, in **Voice messages** or, on Linux, on the download
confirmation returns to the menu with that step discarded (nothing is
downloaded). On macOS a note before the menu says that nothing is to be
downloaded (see below); on Linux an introduction comes first.

In the main setup menu, **Telegram remote control** shows
`enabled · voice messages enabled`, `enabled · voice messages disabled` or
`disabled` and, on Linux, adds the state of the files, for example
`enabled · voice messages enabled · voice-message files: not installed`.

Record a voice note in the paired chat or topic. ZenCODE downloads it (up to
20 MB) and transcribes it on the machine while the chat shows ZenCODE typing.
The transcript then runs as an ordinary prompt and is queued while another
prompt runs. Up to three voice notes are transcribed at once; more are refused
with *Too many voice messages are being transcribed. Try again shortly.* A
voice note that replies to a live message card is refused, because answers to
live cards must be typed. Live voice does not need to be on.

- **macOS** uses Apple speech recognition (SpeechAnalyzer), in the voice
  language and on the Mac, and asks for the Speech Recognition permission. It
  uses Apple's SpeechTranscriber model, or the system's other speech
  transcriber for languages that SpeechTranscriber does not support, such as
  Russian, Polish, Dutch, Swedish or Turkish. The first voice note in a
  language without an installed model downloads it from Apple. Telegram setup says so before the menu:
  `Voice messages sent to the paired chat are transcribed on this Mac with Apple speech recognition: nothing to download.`
- **Linux** uses the files that `zen --setup` > **Telegram remote control**
  downloads (see [Voice-message files on Linux](#voice-message-files-on-linux)).
  It also needs one of these decoders in `/usr/bin`, `/bin` or `/usr/local/bin`:
  - `opusdec` (package `opus-tools`), preferred for Telegram voice notes, which
    are Ogg Opus;
  - `ffmpeg`, used when `opusdec` is missing or the audio is in another format,
    and also when `opusdec` fails on the file, for example an `.ogg` that holds
    Vorbis rather than Opus. The file is then decoded again from scratch. If
    `ffmpeg` fails too, the message gives both reasons; if it is not installed,
    the `opusdec` reason is reported.

  The note is decoded into a temporary 16 kHz mono WAV file.
  `sherpa-onnx-vad-with-offline-asr` splits it on silences and recognizes each
  part with Parakeet, which detects the language by itself.

Settings saved by an earlier version on Linux have transcription off, and so
do the settings in which **Voice messages** is disabled. A voice note then gets
the reply *Voice-message transcription is off. Run zen --setup, open Telegram
remote control and enable Voice messages.* Enable it there; you can keep the
current pairing.

### Voice-message files on Linux

Requirements:

- An x86_64 or arm64 processor: sherpa-onnx publishes prebuilt programs only
  for these.
- `tar` and `bzip2` to unpack the downloads.
- About 516 MB of disk space.

Telegram voice messages need no audio device, so a headless machine such as a
Raspberry Pi can transcribe them.

`zen --setup` > **Telegram remote control** opens with an introduction: voice
messages are transcribed on the machine with sherpa-onnx (Parakeet, 25 European
languages), and the files come from the sherpa-onnx GitHub releases, are
verified against pinned SHA-256 checksums and are saved in the `voice` folder of
the support directory. It adds that the files are removed when setup finishes
with Voice messages disabled, and shows `Voice-message files:` with the
state of that folder:

- `installed`: all three transcription files (the programs, the recognition
  model and the voice activity detector) are there and laid out as expected.
- `incomplete download`: at least one of those three is installed, but together
  they cannot transcribe yet: one is missing, or damaged (not laid out as
  expected).
- `not installed`: none of the three is installed. This also holds when the
  folder has only Piper voices downloaded by earlier versions, and on a
  processor architecture without prebuilt programs.

The menu follows (see above). On Linux its third item is **Download
voice-message files**: it downloads only what transcribes voice messages, about
516 MB from scratch:

- the sherpa-onnx v1.13.8 programs (about 28 MB);
- the Parakeet TDT 0.6B v3 speech recognition model (about 487 MB);
- the Silero voice activity detector (under 1 MB).

No voice is downloaded. Before anything else, choosing the item deletes from
the `voice` folder the Piper voices and every other file of earlier versions
that is no longer used (only the three files above, and the `.staging`
scratch space, are kept), and says `Removed the voices and files of earlier
versions that are no longer used.`; this happens even when there is nothing
to download, and even if you then answer no to the download. Setup then
lists what is missing or damaged and asks `Download <N> MB to transcribe
Telegram voice messages?` Each file is downloaded from the sherpa-onnx GitHub
releases and checked against its pinned size and SHA-256 checksum. It is then
unpacked in a staging directory and moved into place only when complete: a
failed download installs nothing incomplete, and choosing the item again
retries. A damaged file is downloaded again and replaces the copy on disk,
which repairs it.

The detail of the item says where things stand: `<N> MB to download` while
something is missing or damaged, `installed` when nothing is to be
downloaded, `installed · files of earlier versions to remove` when nothing is
to be downloaded but the folder still holds files of earlier versions, and
`not available on this processor architecture` where there are no prebuilt
programs. Choosing it when everything is installed says `Voice-message files
are already installed.`

The download acts immediately: it is not part of the settings that **Finish
setup** saves, and cancelling setup does not undo it.

The files are deleted when setup finishes with Voice messages disabled, which
includes Telegram off, where there is no transcription; cancelling setup deletes
nothing. If the `voice` folder holds anything, setup deletes the whole folder
and says `Voice-message files removed: voice messages are disabled.`; if it
cannot, it says `Voice-message files could not be removed: <error>` and setup
goes on. This happens at every setup that finishes with voice messages off, not
only when you turn them off, so it also clears the files left by the removed
voice dictation, and it holds on every platform (on macOS the folder is
normally absent).

## Privacy and storage

- With Telegram voice messages, audio never reaches the model provider: only the
  transcript is sent, as a prompt. Live voice sends microphone audio and tool
  results to the model provider instead.
- Live voice never writes microphone audio or the provider's spoken answers to
  disk.
- Transcribed prompts and live voice turns are part of the conversation, like
  typed prompts, and are saved with the session.
- With the **Sessions** tools, what the agent reads in the other sessions also
  goes to the provider of its model, even when they use another provider (see
  [app.md](app.md#what-goes-to-the-provider) and
  [zen.md](zen.md#what-goes-to-the-provider)).
- A Telegram voice note is downloaded to a private temporary file (mode `0600`)
  that is deleted after transcription. On Linux it is decoded into a private
  temporary directory (mode `0700`), deleted when the transcription ends,
  including after a failure or cancellation.
- On macOS, speech recognition runs on the Mac. The first use of a language
  downloads its speech model from Apple.
- `settings.json` keeps a `voice` object only while Telegram remote control is
  enabled and **Voice messages** is enabled, and its only field is `enabled`,
  which turns on Telegram voice-message transcription.
  The keys that earlier versions also saved are retired: `voice.language`,
  `voice.maximumSpokenCharacters`, `voice.macOSVoiceIdentifier`,
  `voice.sendMode`, `voice.sendKeyword` and `voice.utteranceSilenceSeconds`.
  They are ignored when the settings are read and removed the next time they are
  saved; the settings version does not change.
- The Linux files live in `~/.zencode/voice/`, or in `voice/` under
  `ZENCODE_SUPPORT_DIRECTORY`: the transcription files, plus any Piper voice an
  earlier version downloaded, which stays only until you choose **Download
  voice-message files** or until setup finishes with Voice messages disabled
  (Telegram off included), which deletes the whole folder. They are
  re-downloadable programs and models: a **Data management** export skips them.
  An import replaces the whole support directory, so download the files again
  afterwards.

## Troubleshooting

| Message or symptom | What to do |
| --- | --- |
| `ZenCODE: text-to-speech needs espeak-ng or espeak. …` | Install `espeak-ng` or `espeak` with your Linux package manager, then run `/voice on`. |
| `ZenCODE: voice mode is off. Run /voice on to start it.` | Run `/voice on`. |
| `ZenCODE: /voice is available only in the interactive terminal.` | Run `/voice` from the `zen` terminal UI, or from the macOS app (see [app.md](app.md#voice)). |
| `Microphone access is not granted for live voice.` | macOS: allow the terminal app, or `ZenCODE` for the macOS app, under *Privacy & Security > Microphone*, then `/voice on`. |
| `live voice audio could not restart after the audio device changed` | macOS: run `/voice on` again once the audio device you want is connected. |
| `The live voice answer is still running; send the prompt again when it ends.` | A prompt typed during a voice answer that lasted more than 30 seconds was not sent. Send it again once the answer has ended. |
| Telegram: `Speech recognition permission was denied` | macOS: allow the app under *Privacy & Security > Speech Recognition*, then send the voice note again. |
| Telegram: `The speech recognition model for … could not be downloaded` | macOS: check the network connection, then resend the voice note. |
| Telegram: `Voice-message transcription is off` | Run `zen --setup`, open **Telegram remote control** and enable **Voice messages**; you can keep the current pairing. |
| Telegram: `Voice-message transcription files are not installed. …` | Linux: run `zen --setup`, open **Telegram remote control** and choose **Download voice-message files**. |
| Telegram: `… does not contain the expected files. …` | Linux: the files are damaged. Choose **Download voice-message files** in `zen --setup` > **Telegram remote control**: the item then shows the size to download, and the damaged files are downloaded again. |
| Telegram: `No prebuilt sherpa-onnx programs exist for this processor architecture` | Linux: voice-message transcription needs x86_64 or arm64. |
| Telegram: `The <tool> program is required to unpack the voice-message transcription files. …` | Linux: install the missing program (`tar` or `bzip2`) with your package manager and download again. |
| Telegram: `Transcribing voice messages needs opusdec (package opus-tools) or ffmpeg` | Linux: install one, for example `sudo apt install opus-tools`. |
