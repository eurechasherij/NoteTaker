# NoteTaker

A small macOS menu bar app that records meetings and writes Markdown notes. Everything runs on this Mac:

- **Recording**: your microphone and the call audio (all system audio, through a Core Audio tap) go to separate files in `~/Library/Application Support/NoteTaker/meetings/<id>/`. No bot joins the call. A new file starts every 5 minutes, so if the app quits mid-meeting only the last few minutes are lost.
- **Meetings window**: upcoming meetings with Join and record, New recording, New note (write without recording, record into it later), a live timer with Stop recording, and a notes field you can type in during the call. Your notes go into the note and Claude uses them for the summary.
- **Transcription**: whisper.cpp runs inside the app with the model file you choose in Settings. It is loaded only while a meeting is transcribed, then freed. No server, no login service, no cloud speech-to-text. In Settings, add the languages your meetings use (for example English and Indonesian) so each piece is read as one of them; with none chosen, Whisper guesses.
- **Speaker names**: your mic lines get your name. Call lines get the name Google Meet showed as speaking (needs the extension below), else "Others".
- **Summary**: the transcript text goes to Claude Code (`claude -p`, your own subscription). The audio never leaves the Mac.
- **Calendar**: Google Calendar through macOS Calendar. The menu shows your next meetings, has a refresh button, and re-syncs every 15 minutes, so moved or cancelled meetings update.
- **Output**: `<date>-<title>-<id8>.md` in the notes folder you choose (default `~/Documents/NoteTaker`). Meetings whose title contains one of your private keywords (set in Settings) stay in the app folder.

## Requirements

- macOS 26 on Apple silicon
- `brew install whisper-cpp` (the app links Homebrew's libwhisper and ggml)
- A Whisper ggml model file of your choice, for example `ggml-large-v3-turbo-q8_0.bin`, and optionally the Silero VAD model `ggml-silero-v5.1.2.bin` (from huggingface.co/ggml-org/whisper-vad). Without VAD, Whisper invents lines on silence.
- Claude Code installed and signed in, for summaries
- Your Google account added in System Settings > Internet Accounts with Calendars on

## Build and install

```bash
./build.sh
```

This builds a release, installs `~/Applications/NoteTaker.app` and signs it ad hoc, with the signing requirement pinned to the bundle id so permissions stay after a rebuild. Open it once, then allow Microphone, System Audio Recording and Calendars when macOS asks.

Then open Settings from the menu and choose your Whisper model file. You can switch models at any time; "Transcribe again" on a meeting reruns it with the current model.

## Meet speaker extension

The `extension/` folder is a Chromium extension. In Aside or Chrome, open the extensions page, turn on Developer mode, choose "Load unpacked" and select `~/Personal/NoteTaker/extension`.

During a recording the app listens on `127.0.0.1:47321`; the extension posts each speaker change there. When nothing listens, the posts fail quietly. Meet changes its page often: if names stop appearing, the speaker detection in `extension/content.js` needs an update.

## Automation

`open notetaker://record` starts a recording (titled from the calendar event happening now), `open notetaker://stop` stops it.

## Limits

- Speaker names work for Google Meet in the browser only. Two people talking at once gets one name.
- With speakers instead of headphones, the mic hears the call. Mic lines that match call lines are dropped as echo.
- Recording starts about 2 seconds after you press Record while the audio devices start.
