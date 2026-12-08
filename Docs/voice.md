# Voice

ZenCODE has two voice features, both on macOS and Linux:

- **Voice mode** (`/voice`) in the interactive terminal and in the macOS app
  (see [app.md](app.md#voice)): speak your prompts to any agent and hear the
  answers read aloud.
- **Telegram voice messages**: a voice note sent to the paired Telegram chat is
  transcribed and runs as an ordinary prompt.

For dictation, speech recognition and speech synthesis run on your machine:
macOS uses the system speech frameworks, Linux runs the sherpa-onnx programs
downloaded from `zen --setup` > **Voice mode**. The model provider receives only
the recognized text, exactly as if you had typed it. With a live model, in the
terminal or in the app, [live voice](#live-voice) sends microphone audio and
tool results to the model provider instead.

The architecture and persistence contract behind this guide is in
[architecture.md](architecture.md#compatibility-contract).

## At a glance

This table describes dictation and Telegram voice messages. For live models,
see [Live voice](#live-voice).

| | macOS | Linux |
| --- | --- | --- |
| Speech recognition | Apple speech recognition (SpeechAnalyzer), on the Mac | Parakeet TDT 0.6B v3 behind the Silero voice activity detector (sherpa-onnx), on the machine |
| Spoken answers | A system voice: the one chosen in `zen --setup` > Voice mode, or the best installed one | The Piper voice downloaded in `zen --setup` > Voice mode |
| Talking over an answer | No: the microphone is not heard while an answer or a comment is read, so nothing said over it is dictated; `Esc` stops the reading | No: the microphone is off while an answer or a comment is read; `Esc` stops the reading |
| Download | The language's speech model, the first time it is needed; nothing for installed languages | About 580 MB from `zen --setup` > Voice mode |
| Language | The response language, else the system language, else English | Recognized automatically among 25 European languages; answers are read in the language of the installed voice |
| Telegram voice messages | Apple speech recognition, on the Mac | The Voice mode files plus `opusdec` or `ffmpeg` |

## Voice mode in the terminal

The commands below also control [live voice](#live-voice). The conversation,
options and platform details in this section describe dictation.

### Commands

| Command | Effect |
| --- | --- |
| `/voice on` | Starts voice mode: listen to the microphone and read answers aloud. |
| `/voice off` | Stops voice mode. |
| `/voice pause` | Stops listening and stops reading answers aloud; voice mode stays on. |
| `/voice resume` | Listens and reads answers aloud again. |
| `/voice` | Pauses a listening voice mode, or resumes a paused one. |

`/voice` works with every agent profile and is available while a prompt is
running. It exists only in the interactive terminal and in the macOS app,
where one voice mode follows the active window (see
[app.md](app.md#voice)): it is not a Telegram command, and `zen -p`,
`--jsonl` and ACP do not have it.

While voice mode is on, the input panel names what it does at the end of its
mode text, for example `Prompt · voice on`: `voice starting` until it hears the
microphone (on Linux also while the speech recognizer loads again after a
reading), `voice on` while it listens, `voice reading` while it reads aloud,
which wins over the pause, and `voice paused`. The status bar shows the same
state too, first after the full-access dot: `🎤` while it listens, `🎙️` while
it starts and does not hear the microphone yet, `🎤⃠` while it is paused, and
`🔊` while it reads aloud, which wins over the pause. The app's status bar
names the same states with its own symbols (`mic.fill`, `mic`, `mic.slash`,
`waveform`).

### A conversation

1. Run `/voice on`. On macOS the first start asks for the permissions (see
   [macOS](#macos)); on Linux the speech recognizer takes a few seconds to load
   (`Voice: loading the speech recognizer...`). ZenCODE confirms when it
   listens, for example:

   ```text
   Voice: listening (dictation, it_IT, on-device). Speak or type; answers are read aloud. /voice pauses or resumes, /voice off stops.
   ```

2. Speak. Recognized speech can appear in the prompt draft, the line you type
   in, while you talk (see [The prompt draft](#the-prompt-draft)). A pause of
   about 5 seconds (the pause chosen with the **Send mode** "After a pause" in
   `zen --setup` > Voice mode, see [Options](#options)) ends the utterance, which is
   sent as a prompt. With the Send mode "On a word", the pause does not send:
   you say your word (for example "vai" or "done") at the end instead, and can
   pause as long as you like before it. On Linux an utterance lasts at most 60
   seconds.
3. The draft is sent as a prompt: the typed text and the dictation together.
   Sent by voice, it is queued while a prompt is running, and it can answer a
   pending `/plan` clarification or `/goal` question. Text that would read as a
   slash command is always sent as a plain prompt: voice never runs `/exit` or
   any other command. Two kinds of utterance are not prompts: a yes or no while
   voice mode is asking you about a live-chat message, and a "message to …"
   phrase (see [Live chat by voice](#live-chat-by-voice)). Pressing `Enter`
   sends the draft by the keyboard rules instead. You can keep typing at any
   time.
4. The final answer of every completed turn is read aloud in full, however
   long it is, including turns started from Telegram and the coordinator turns
   that report the results of delegated agents, while the main conversation
   is the voice source. While it is read, voice mode does not listen: what is
   said then, the answer's own echo included, never becomes part of the
   prompt, and the dictation already in the draft stays. Answers are read as
   plain
   text: Markdown markers are dropped, links are read by their text, URLs by
   their host name, table rows cell by cell, and every code block is replaced
   by a short notice such as "Code block omitted." (in English, Italian,
   Spanish, French, German or Portuguese, following the voice mode language).
   A new answer replaces the one being read, or a comment (see below). The
   terminal always shows the whole answer.
5. `Esc` stops the reading without clearing the draft. While a prompt is
   running, `Esc` stops both the generation and the reading.

`/voice pause` stops listening and reading aloud at once; answers that complete
while voice mode is paused are not read later. On macOS the pause also closes
the microphone, and `/voice resume` opens it again.

While voice mode listens, every prompt that runs in the terminal also carries a
short instruction for the model: answer in short sentences, and briefly comment
on what it is doing as it works. The comments the main agent writes before a
tool call are read aloud as they appear, in the same way as answers, as long as
nothing else is being read and voice mode is not asking you about a live-chat
message; otherwise they are skipped and only shown in the terminal. The final
answer interrupts a comment still being read, and `Esc` and `/voice pause` stop
a comment like any other reading. The thinking of the model is not read
aloud. In the main conversation, a `/plan` turn is read like any other, its
comments and its final answer.

With voice mode on, opening a sub-agent's detail with `/subagent` in the
terminal or selecting its tab in the macOS app switches the reading to that
agent's new comments before tool calls, with the same rules as the main
agent's comments. Its past comments, reasoning and final answer are not
read. Returning to the main conversation restores its reading without
replaying anything skipped.

The instruction follows the state of voice mode when each request is made, so
`/voice pause`, `/voice resume` and `/voice off` apply from the next prompt. No
instruction goes out while voice mode is starting, before it first hears the
microphone, since nothing is read aloud yet. It
goes with the prompt it was sent with, so later requests resend that prompt
together with the instruction, also in a saved session that is loaded again. It
does not appear in the text of the history messages or in the transcript, and
it is not part of the system prompt. Delegated agents do not receive it.

### The prompt draft

While voice mode listens, the text recognized but not yet sent appears live at
the end of the prompt draft, the line you type in:

- **macOS** updates it while you speak, about once a second, in both Send
  modes.
  Dictation may correct earlier words while you keep speaking, so the draft can
  change slightly. When you pause briefly while speaking, the dictation
  continues on a new line and what you said before stays; it is all sent
  together.
- **Linux** updates it one speech segment at a time, about a second after you
  stop, and only with the Send mode "On a word". With "After a pause" each
  segment is sent at once, so nothing is shown.

If the draft already holds typed text, the dictation is appended after it, with
a space. When voice sends, the whole draft you see goes out, typed text and
dictation together, without the word, and the draft is cleared. Saying the word
alone sends the draft as it stands; with an empty draft it does nothing. For
example, type `@reviewer ` and say "controlla il diff, vai": the message goes
to Reviewer as a live message.

While an answer or a comment is read aloud, voice mode does not listen: what is
said over a reading is not dictated, so the answer's own voice cannot reach the
prompt. The words already dictated stay in the draft, and listening resumes as
soon as the reading ends; `Esc` stops the reading if you want to speak at once.

- Sent by voice, the draft follows the voice rules: a "message to …" phrase
  or a leading `@` mention sends a live message, a yes or no answers a
  live-chat question, and text that starts with `/` is sent as a plain prompt.
  Sent with `Enter`, it follows the keyboard rules exactly as typed input:
  slash commands run, `@` mentions apply, and a "message to …" phrase is an
  ordinary prompt.
- `Enter` sends the draft, dictation included, and clears it. Voice mode forgets
  everything it had collected, so a later word does not send it again.
- Typing or editing while dictation is shown turns all of it into ordinary text.
  Voice mode forgets what it collected, and later speech is appended at the end
  of the draft. On macOS an edit made while you are speaking restarts
  recognition, so the words being spoken at that moment may be lost. Moving the
  cursor alone is not an edit.
- `Esc` clears the draft, dictation included, when no answer is being read and
  no prompt is running. While an answer is read or a prompt runs, `Esc` stops
  them as before and leaves the draft alone.
- A bare yes or no that answers a live-chat question is still sent at once on
  its own and does not touch the draft.
- When the terminal refuses what voice sends instead of running or queuing it
  (Telegram drives the session, the prompt queue is full, or a live mention
  has no message), the text is not lost: it is recorded in the prompt history,
  as a refused typed line is, and the terminal says
  `Voice: the dictation was not sent. Press ↑ to recall it.` The draft stays
  empty. A voice send that runs or is queued is not added to the prompt
  history, and a live message by voice refused while Telegram drives the
  session is not kept.
- `/voice pause` and `/voice off` drop the collected speech and remove its
  preview from the draft; typed text stays. Typing a command turns a
  dictation shown in the draft into ordinary text, so clear the draft with
  `Esc` first, or the command becomes part of the prompt.

### Live chat by voice

While delegated agents run, the coordinator and the agents write to the
[live agent chat](zen.md#live-agent-chat) shown in the dock at the bottom of the
terminal. With voice mode listening, the messages meant for you are also
handled by voice, one at a time.

**What is announced.** Only a new message from the coordinator or an agent that
names you among its recipients (`→ Operator` or `→ All`), sent while voice mode
listens. Traffic between the coordinator and the agents, and between agents,
stays silent in the dock; so does whatever arrived before voice mode started
or while it was paused, and the transcript replayed after `/resume` or a
reconnection. A message you already read in the dock is skipped.

**The dialogue.** Voice mode says, in its own language, something like
"New message from Reviewer, 2 more waiting. Do you want me to read it?" and
waits for your answer:

- **Yes** reads the whole message as plain text, however long it is, then asks
  "Do you want to reply?". A second **yes** is followed by "Tell me your
  reply.": the next utterance goes to the sender (to the coordinator, or
  directly to the agent)
  and voice mode confirms "Sent.". **No** moves on to the next message waiting.
  A yes or no spoken while the message is still being read is taken as the
  answer to "Do you want to reply?" (on macOS it also stops the reading).
- **No** leaves the message unread in the dock and announces the next one.
- Anything else closes the question: the message stays unread, and the
  utterance is handled as usual, as a prompt or as a "message to …" phrase.
  After "Tell me your reply." or "Tell me the message.", though, the whole
  next utterance is the text, even one that starts with "message to …".
- Silence closes the question too: after 60 seconds without an answer the
  question lapses, the message stays unread, and the next one is announced.

The yes and no words are recognised in English, Italian, Spanish, French,
German and Portuguese whatever the voice language, without case, accents or
punctuation, and only when they are the whole utterance ("yes, but first…" is a
prompt):

| | Yes | No |
| --- | --- | --- |
| English | yes, yeah, yep, sure, ok, okay, please, yes please, go ahead, read it | no, nope, not now, later |
| Italian | sì, certo, va bene, d'accordo, ok, okay, leggi, leggilo, leggila | no, non ora, dopo |
| Spanish | sí, claro, vale, ok, léelo | no, ahora no, luego |
| French | oui, ouais, d'accord, ok, lis-le | non, pas maintenant, plus tard |
| German | ja, jawohl, klar, ok, okay, lies vor | nein, nicht jetzt, später |
| Portuguese | sim, claro, ok, pode ler | não, agora não, depois |

A yes or no that answers a question does not wait for the pause of the Send
mode "After a pause" on macOS: it is sent as soon as recognition has finalized
it, two or three seconds after you stop, as with the Send mode "On a word". On
Linux it is sent after that pause, or, with "On a word", at the end of the
speech segment.

**Sending a message.** At any time, one phrase sends a live message without a
question: the recipient, an optional `:` `,` `.` or `-`, and the text. The
coordinator and the broadcast are reserved words and win over an agent with the
same name; any other name must be the name of an active agent, matched without
case or accents and with any punctuation between its words ("parser reviewer"
reaches `parser-reviewer`); otherwise voice mode says "No active agent is
named …". Without a text, voice mode asks "Tell me the message." and the next
utterance is the text.

| Language | Examples |
| --- | --- |
| English | "message to the coordinator: stop", "send a message to all, take a break", "message to Reviewer: check the diff" |
| Italian | "messaggio al coordinatore: fermati", "manda un messaggio a tutti, pausa", "messaggio a Reviewer: controlla il diff" |
| Spanish | "mensaje al coordinador: para", "envía un mensaje a todos, pausa", "mensaje a Reviewer: revisa el diff" |
| French | "message au coordinateur : arrête", "envoie un message à tous, pause", "message à Reviewer : vérifie le diff" |
| German | "Nachricht an den Koordinator: stopp", "sende eine Nachricht an alle, Pause", "Nachricht an Reviewer: prüfe den Diff" |
| Portuguese | "mensagem ao coordenador: para", "envia uma mensagem para todos, pausa", "mensagem para Reviewer: verifica o diff" |

Voice mode confirms "Sent." or says "Sending failed." (the terminal shows the
reason). A sent message is not a prompt: no turn starts for it.

**Queue and precedence.** Announcements never interrupt an answer being read:
they follow it. The other way round, an answer that completes while the
dialogue is in progress is read first. A "Do you want me to read it?" question
is then asked again; a message already being read, or whose "Do you want to
reply?" was not answered, is dropped (you can still write to its sender with a
"message to …" phrase); after "Tell me your reply." or "Tell me the message."
the text is still awaited once the answer is over. A yes or no said to a
question that an answer has just replaced is never sent as a prompt: it is
dropped when it reaches voice mode while that answer is being read, and on
macOS also when you had already said it, or started saying it within 3 seconds
of the answer starting. Once the answer is over a yes or no is handled as
usual: it answers the question asked again or, with no question pending, it is
a prompt. At most 32 messages wait to be announced; older ones are dropped. The
comments the main agent writes before a tool call never interrupt the live
chat: they are skipped while a question is pending or a message is being read,
and they never change the dialogue.

**Dock and keyboard.** Reading a message aloud marks it as read in the dock,
exactly like opening it there; a declined or lapsed question leaves it unread.
Typed input is never intercepted: a typed `yes` is a prompt. A bare yes or no
that answers the question is sent at once on its own and does not touch the
draft. `Esc`, `/voice pause`, `/voice off`, `/new` and `/resume` drop the
pending question and every queued announcement, with no catch-up later.

### How long voice mode lasts

Voice mode belongs to the current terminal session. It does not depend on the
active agent and stays on across `/agents` and `/sessions` switches. It ends
with `/voice off` or `/exit`. It is never saved, so every new `zen` starts with
voice mode off.

### Options

The **Send mode** item of `zen --setup` > **Voice mode**, on macOS and Linux alike,
tunes how voice mode listens. The pause opens a list of presets with the
current value preselected and the default marked; **Back** or `Esc` keeps the
current value, and after a choice the Voice mode menu comes back so the voice
can still be chosen. A send mode chosen there is kept by every way out of the
Voice mode menu except `Esc`: **Back**, choosing the voice (on macOS,
Automatic or **Use this voice**), and on Linux answering the confirmation to
download a voice or to remove the voice mode files. `Esc` on the Voice mode
menu discards it (see [Esc in Setup](zen.md#esc-in-setup)).

- **Send mode** — how voice mode decides that you finished speaking:
  - **After a pause** (default): the silence after you stop speaking ends the
    utterance and sends it as a prompt. Choosing it goes on to the pause: 2,
    3, **5** (default), 8 or 10 seconds. A longer pause lets you think
    mid-sentence without sending half a prompt; a shorter one answers faster.
    **Back** or `Esc` in the list keeps the current send mode.
  - **On a word**: you type one word (no default; for example `vai`, `done`,
    `fatto`), and from then on the utterance is sent only when what you say
    ends with that word, which is removed from the prompt: "cerca il file,
    vai" sends "cerca il file". Silence never sends, so you can think
    mid-sentence for as long as you like; everything recognized meanwhile is
    shown in the draft (see [The prompt draft](#the-prompt-draft)) and sent
    together once you say the word. The word alone sends the whole draft, typed
    text included; with an empty draft it does nothing. The same word in the
    middle of a sentence is ordinary text. It is compared without case, accents
    or punctuation. A spoken yes or no (see
    [Live chat by voice](#live-chat-by-voice)) cannot be the word, and while
    voice mode is asking you about a live-chat message a bare yes or no is sent
    at once, without the word. `Esc` at the word prompt keeps the current send
    mode; going back to "After a pause" keeps the word for later. On macOS the
    word takes effect once recognition has finalized the phrase ending with it,
    two or three seconds after you stop; on Linux at the end of the current speech
    segment, about a second after you stop. This mode asks for no pause.
The send mode is saved with the other settings when setup finishes
(`voice.sendMode` as `pause` or `keyword`, `voice.sendKeyword` and
`voice.utteranceSilenceSeconds` in `settings.json`) and applies the next time
`/voice on` starts. The main setup menu shows a value that differs from the
default next to the Voice mode status, for example `automatic voice · send on
“vai”`.

Version 6.3.0 saved `walkieTalkie` in place of `keyword`, keeping the word.
That value selects **On a word** again when a word is saved with it, so a
configuration that had the word before 6.3.0 keeps it, and it is written back
as `keyword` the next time the settings are saved. A `walkieTalkie` mode without
a word selects **After a pause**.

Earlier versions (2.4.0) also saved `voice.maximumSpokenCharacters`, a length
limit for reading answers that voice mode no longer has. That key is ignored
when the settings are read and is removed the next time they are saved.

### macOS

- **Permissions.** The first `/voice on` asks macOS to let your terminal app use
  the **Microphone** and **Speech Recognition**. If you denied them, allow the
  terminal app under *System Settings > Privacy & Security > Microphone* and
  *Speech Recognition*, then run `/voice on` again.
- **Recognition.** Apple speech recognition always runs on the Mac. It uses
  Apple's SpeechTranscriber model, or DictationTranscriber for languages that
  SpeechTranscriber does not support, such as Russian, Polish, Dutch, Swedish or
  Turkish. The first time a language is used, macOS downloads its speech model
  from Apple (`Voice: downloading the speech recognition model for …`); later
  starts use the installed model at once.
- **Echo cancellation.** Capture and playback share one audio engine with
  system echo cancellation, so the reading does not come back through the
  microphone. While an answer or a comment is read voice mode also stops
  feeding the microphone to the recognizer, so nothing said over a reading is
  dictated, and speaking no longer interrupts it: `Esc` does. A residual-echo
  filter also discards recognized text that repeats, in order, a passage of the
  text just read, which covers the echo tail after the reading; words of yours
  that merely also occur somewhere in a long answer are kept. When the current
  output cannot run echo cancellation, for example an AirPlay device, voice
  mode starts without it and names the output: switch to a local output or use
  headphones.
- **Audio devices.** When the audio device changes while voice mode is on, for
  example headphones are connected or disconnected, voice mode stops the
  reading in progress, starts its audio again on the new device and says
  `Voice: the audio device changed; listening again.` What you were saying at
  that moment is lost. If the audio cannot start again, voice mode turns off
  with `voice audio could not restart after the audio device changed`. While
  voice mode is paused the microphone is closed.
- **Reading voice.** `zen --setup` > **Voice mode** downloads nothing on macOS.
  After the [Send mode](#options) item it lists the system voices installed for
  the voice mode language, with name and
  quality (standard, enhanced or premium), plus **Automatic**: the best
  installed voice of the exact locale, else of another region of the language.
  Choosing a voice, or Automatic while a voice of the language is installed,
  opens a submenu:
  - **▶ Listen** reads a short sample that says the voice's name, while the
    menu stays usable. A new sample, or leaving the submenu, stops the one
    playing. The sample uses no microphone and is never saved.
  - **Use this voice** applies the choice.
  - **Back** returns to the list unchanged.

  The choice is saved when setup finishes and applies the next time `/voice on`
  starts. Add voices under *System Settings > Accessibility > Spoken Content >
  System voice > Manage Voices*. Siri voices are not available to other apps
  and are not listed. A saved voice that is no longer installed, or that reads
  another language, falls back to Automatic.

### Linux

Requirements:

- An x86_64 or arm64 processor: sherpa-onnx publishes prebuilt programs only
  for these.
- `tar` and `bzip2` to unpack the downloads.
- ALSA (`libasound.so.2`) with a working `default` capture and playback device.
  The recognizer listens and the voice plays on that device.
- About 580 MB of disk space.

Telegram voice messages need no audio device, so a headless machine such as a
Raspberry Pi can transcribe them.

Download the files from `zen --setup` > **Voice mode**:

1. The section shows where the files go and their status (`not installed`,
   `incomplete download`, or the installed voice), then, after the
   [Send mode](#options) item, lists the Piper voices
   of the voice mode language with locale, quality and size. When no voice
   reads that language, every voice is listed. The catalogue has 127 voices in
   25 locales.
2. Choosing a voice lists what is missing and its total size, and asks for
   confirmation:
   - the sherpa-onnx v1.13.8 programs (about 28 MB);
   - the Parakeet TDT 0.6B v3 speech recognition model (about 487 MB);
   - the Silero voice activity detector (under 1 MB);
   - the voice (tens of MB, shown in the list).
3. Each file is downloaded from the sherpa-onnx GitHub releases and checked
   against its pinned size and SHA-256 checksum. It is then unpacked in a
   staging directory and moved into place only when complete: a failed download
   installs nothing incomplete, and choosing the voice again retries.

Exactly one voice is kept: choosing another one replaces it without downloading
the shared files again. **Remove voice mode files** deletes everything. `Esc` on
the download or the removal confirmation returns to the Voice mode menu with
nothing downloaded or removed. The
section acts immediately: downloads are not part of the settings that **Finish
setup** saves, and cancelling setup does not undo them. The Send mode option,
on the other hand, is a setting: it is saved by **Finish setup** like on macOS.

While voice mode runs, `sherpa-onnx-vad-alsa-offline-asr` listens and
`sherpa-onnx-offline-tts-play-alsa` reads each answer, as separate processes.
Without echo cancellation the microphone is off while an answer or a comment is
read. It turns back on when the reading ends or `Esc` stops it: the recognizer
then loads again, which takes a few seconds, and until it listens the input
panel shows `voice starting`. A recognizer that does not start within 60
seconds turns voice mode off. `/voice off` and leaving `zen` wait until both
programs have ended.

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
| Custom (OpenAI Realtime-compatible endpoint, for example LiteLLM; not DS4) | IDs with the word `realtime` | OpenAI Realtime at `ws(s)://<base URL>/realtime` | The server's voice by default; a voice ID and a transcription model can be set in setup |

The ID rules ignore case; words are runs of letters and digits. Audio is PCM16
mono at 24 kHz. The API key goes in the headers, never in the URL.

These models are not supported as live models:

- **OpenAI GPT-Live** runs tools on a server-side backend, so it cannot use
  ZenCODE's local tools.
- **Qwen-Omni-Realtime** has a workspace-dependent endpoint that cannot be
  derived from the base URL, and accepts only audio from the user.
- **GLM-Realtime** is documented only on `open.bigmodel.cn`, while ZenCODE's
  Z.ai provider uses `api.z.ai`; its context is 8K.

### Starting and stopping

Live voice starts automatically when the session model is live: at startup,
after `/models`, a change of agent or `/tools`, and after `/sessions new` or
loading a saved session. Switching to a non-live model stops it with
`Voice: live voice stopped; the selected model is not a live model.`
`/voice on`, `/voice off`, `/voice pause` and `/voice resume` work as for
dictation; in the pause the microphone is closed.

After 5 minutes without speech, answers or tools, live voice pauses itself with
`Voice: live voice paused after 5 minutes without speech. Running tools and agents are not interrupted. /voice resume resumes it.`
Only the audio is suspended, as with `/voice pause`: the microphone is released,
the status shows the paused state, and the voice mode stays on. The connection
with the provider stays open, so the tools the live model started and the
agents they run keep working and their results still reach the conversation;
what the model says meanwhile is not read aloud. `/voice resume` (or a bare
`/voice`) listens again, and the 5 minutes start over. The voice is a setting of
the model (see [Voice and settings](#voice-and-settings)); the audio devices are
not a choice.

`/voice off` is kept. Live voice that you switch off with `/voice off` (also when
it is already off), and live voice that stops by itself because of an error,
does not start again by itself: not after `/sessions new` or
loading a saved session, `/tools`, a change of agent or a model preload, nor, in
the app, when a window becomes active on the same model. It starts again with
`/voice on`, or when you select another live model; a text model selected in
between starts nothing and does not cancel the choice. A live voice that paused
itself is not stopped: it is still on and `/voice resume` is enough.

### Voice and settings

`zen --setup` > Providers and models > **Configure live voice for \<provider\>**
asks for the voice of the live models of a provider. It is a checkbox menu of
those models: the ones without a live setting start checked, Enter with nothing
checked changes nothing and Esc cancels. For each model you check:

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
- `-` (or an empty field, when no value is shown) goes back to the default: the
  voice of the provider or of the server, and no transcription model, so the
  server decides.

The audio format is fixed (PCM16 mono at 24 kHz), so there is no sample rate
option. The choices are stored in the model's entry in `settings.json`, as
`generation.overrides.realtimeVoice` and
`generation.overrides.realtimeInputTranscriptionModel`, next to its other
generation parameters; a file without them keeps the defaults of the table
above. They apply the next time the live session connects: a conversation that
is already running keeps the voice it started with.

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
  read aloud and are not part of the answer.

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
already queued finishes playing, the microphone listens again, and the 5-minute
idle timeout counts again. What was already said stays in the conversation.

### macOS

With echo cancellation you can talk over an answer to interrupt it (see
[Interrupting an answer](#interrupting-an-answer)). Without echo cancellation
the microphone is suspended while an answer plays, so speaking does not
interrupt it. `Esc` stops the playback.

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

Voice turns appear in the chat like typed turns, as they happen: what you said
as your prompt, the provider's spoken answer as assistant text, its reasoning
as thinking when the model thinks, and its tool calls with the usual tool lines
and their result. The model uses the session's tools, with the terminal's
consent; a tool result reaches the model cut to 16,000 characters, as text,
also when it is JSON. The per-turn voice instruction, reading answers and
comments aloud, and shared-chat announcements are disabled in live mode.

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
Attachments are rejected with `Live models do not accept attachments.`

## Language

For dictation and Telegram voice messages, the voice language is not a separate
setting. It follows the **Response language** chosen in `zen --setup`, else the
system language, else English. A change applies the next time `/voice on`
starts and to the next Telegram voice message.

- **macOS** listens and reads in that language. Common codes map to a region
  (`it` → `it-IT`, `en` → `en-US`, `es` → `es-ES`, `fr` → `fr-FR`, `de` → `de-DE`,
  `pt` → `pt-BR`, `ja` → `ja-JP`, `ko` → `ko-KR`, `zh` → `zh-CN`, `ru` → `ru-RU`);
  other codes are used as they are. The reading voice must read the same
  language.
- **Linux** recognizes the spoken language by itself among the 25 European
  languages of Parakeet. Answers are read in the language of the installed
  voice. The response language only selects the voices that `zen --setup` > Voice
  mode lists first, so pick a voice of the language your answers are written in.

Earlier versions saved a fixed `voice.language` (`"it"`) when Telegram was set
up, and it overrode the response language. That key is now ignored and is
removed the next time the settings are saved.

## Telegram voice messages

When Telegram remote control is configured in `zen --setup`, voice-message
transcription is on, on macOS and on Linux. The setup summary shows
`Voice-message transcription: enabled`.

Record a voice note in the paired chat or topic. ZenCODE downloads it (up to
20 MB) and transcribes it on the machine while the chat shows ZenCODE typing.
The transcript then runs as an ordinary prompt and is queued while another
prompt runs. Up to three voice notes are transcribed at once; more are refused
with *Too many voice messages are being transcribed. Try again shortly.* A
voice note that replies to a live message card is refused, because answers to
live cards must be typed. Voice mode does not need to be on.

- **macOS** uses the same Apple speech recognition as voice mode, in the voice
  language and on the Mac, and asks for the Speech Recognition permission. The
  first voice note in a language without an installed model downloads it from
  Apple.
- **Linux** uses the files of `zen --setup` > Voice mode, with any voice installed.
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

Settings saved by an earlier version on Linux have transcription off. A voice
note then gets the reply *Voice-message transcription is off*. To turn it on,
open the Telegram section of `zen --setup` again; you can keep the current pairing.

## Privacy and storage

- With dictation and Telegram voice messages, audio never reaches the model
  provider: only the recognized text is sent, as a prompt. Live voice sends
  microphone audio and tool results to the model provider instead.
- Voice mode, live voice included, never writes microphone or synthesized audio
  to disk, and the recognizer's partial results are never saved. On Linux, the
  mandatory WAV output of the synthesizer is pointed at `/dev/null`.
- Dictated and transcribed prompts, and live voice turns, are part of the
  conversation, like typed prompts, and are saved with the session.
- A Telegram voice note is downloaded to a private temporary file (mode `0600`)
  that is deleted after transcription. On Linux it is decoded into a private
  temporary directory (mode `0700`), deleted when the transcription ends,
  including after a failure or cancellation.
- On macOS, speech recognition runs on the Mac. The first use of a language
  downloads its speech model from Apple.
- `settings.json` keeps a `voice` object only while something is set: `enabled`
  turns on Telegram voice-message transcription, `macOSVoiceIdentifier` is
  the macOS reading voice, and `sendMode`, `sendKeyword` and
  `utteranceSilenceSeconds` are the [Send mode](#options) options.
- The Linux files live in `~/.zencode/voice/`, or in `voice/` under
  `ZENCODE_SUPPORT_DIRECTORY`. They are re-downloadable programs and models:
  a **Data management** export skips them. An import replaces the whole support
  directory, so download the files again afterwards.

## Troubleshooting

| Message or symptom | What to do |
| --- | --- |
| `microphone access is not granted` | macOS: allow the terminal app under *Privacy & Security > Microphone*, then `/voice on`. |
| `speech recognition is not allowed` | macOS: allow the terminal app under *Privacy & Security > Speech Recognition*, then `/voice on`. |
| `echo cancellation is unavailable with the current audio output (…)` | macOS: switch to a local output or use headphones if the answer comes back through the microphone. |
| `The speech recognition model for … could not be downloaded` | macOS: check the network connection, then run `/voice on` again or resend the voice note. |
| `speech recognition stopped repeatedly` | Run `/voice on` to retry. On Linux, check the audio device. |
| `Voice mode files are not installed` | Linux: download them from `zen --setup` > Voice mode. |
| `… does not contain the expected files` | Linux: choose the voice again in `zen --setup` > Voice mode, or remove the files and download them again. |
| `No prebuilt sherpa-onnx programs exist for this processor architecture` | Linux voice features need x86_64 or arm64. |
| `The tar program is required…` / `The bzip2 program is required…` | Install the missing program with your package manager and choose the voice again. |
| `speech recognition could not start: … Unable to open: default` | Linux: ALSA has no usable default device. List the devices with `arecord -l` and configure the default one, for example in `~/.asoundrc`. |
| `speech recognition could not start: no answer from the recognizer after 60 seconds` | Linux: the speech recognizer did not finish loading. Run `/voice on` to retry. |
| `voice audio could not restart after the audio device changed` | macOS: run `/voice on` again once the audio device you want is connected. |
| `the answer could not be read aloud: …` | Linux: the voice could not play; check the ALSA playback device, or reinstall the voice. |
| Telegram: `Voice-message transcription is off` | Open the Telegram section of `zen --setup` again; you can keep the current pairing. |
| Telegram: `Transcribing voice messages needs opusdec (package opus-tools) or ffmpeg` | Linux: install one, for example `sudo apt install opus-tools`. |
| `/voice is available only in the interactive terminal` | Run `/voice` from the `zen` terminal UI, or from the macOS app (see [app.md](app.md#voice)). |
| An utterance is never sent | Pause for about 5 seconds after speaking (or the pause chosen with the Send mode "After a pause" in `zen --setup` > Voice mode), and reduce background noise. With the Send mode "On a word", say your word at the end. |
| An utterance is sent before you finish | Choose the Send mode "After a pause" with a longer pause in `zen --setup` > Voice mode, or "On a word" so that only your word sends. |
| `The live voice answer is still running; send the prompt again when it ends.` | A prompt typed during a voice answer that lasted more than 30 seconds was not sent. Send it again once the answer has ended. |
| `Voice: the dictation was not sent` | The terminal refused what voice sent, and the line above says why: Telegram drives the session (`/telegram off` takes it back), the prompt queue is full, or a live mention has no message. Press `↑` to recall the text, then `Enter`. |
| Answers are read in the wrong language | Set the Response language in `zen --setup`; on Linux, also choose a voice of that language in `zen --setup` > Voice mode. |
