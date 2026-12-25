# Transcriber

A small Mac app that turns audio and video files into text, entirely offline. Drop a file on the window and get a
`.txt` transcript. It runs [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) on the
Mac's GPU through [mlx-audio](https://github.com/Neywa-Labs/mlx-audio).

<img src="docs/screenshot.png" width="440" alt="Transcriber window with two finished transcripts, a third file in progress and speaker labels turned on">

- Takes any format ffmpeg can read, plus recordings dragged straight from Voice Memos
- 14 languages, detected automatically: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese,
  Korean, Polish, Portuguese, Spanish, Vietnamese
- Optional speaker labels for up to 8 people
- Optional filler-word removal and timestamps
- Also available as a terminal command and a Claude Code skill
- Never overwrites existing files

The app's interface, its messages and the Claude skill are currently in German.

## Requirements

- Mac with Apple silicon, macOS 14 or later. Transcribing uses about 5 GB of memory; developed on an M1 Pro with 16 GB.
- Xcode, and `brew install ffmpeg uv`
- About 5 GB of disk space (the models are a 4.5 GB download)

## Install

```bash
git clone https://github.com/jacobwoyton/transcriber.git ~/Developer/transcriber
~/Developer/transcriber/setup.sh
```

This installs `~/Applications/Transcriber.app`, `~/.local/bin/transcribe` and the skill in
`~/.claude/skills/transcribe`. Keep the cloned folder where it is: the app and the command run from it.

## Use

**App:** drop files on the window, or click it to choose them.

**Terminal:**

```bash
transcribe interview.m4a --speakers
```

| Option | Effect |
|---|---|
| `--language en` | set the language, recommended for clips under 4 seconds |
| `--speakers` | label who is speaking, with the time of each turn |
| `--clean` | remove fillers and repetitions |
| `--timestamps` | add a time to each block of about 30 seconds |
| `--output-dir DIR` | save somewhere else |

**Claude Code:** ask it to transcribe a file.

Transcripts are saved next to the source file. Recordings dragged from Voice Memos go to `~/Transcripts`.

With `--speakers`, the transcript looks like this ("Sprecher" is German for "speaker"):

```text
Sprecher 1 [00:00:00]
Schön, dass du heute Zeit hast. Wie bist du eigentlich auf die Idee gekommen?

Sprecher 2 [00:00:05]
Eigentlich durch Zufall.
```

## Limits

- Speaker labels are not perfect. Expect mistakes with similar voices, short interjections and people talking over each
  other. Speakers get numbers, not names. So far this was tested on assembled conversations, not on real meetings.
- If a recording switches languages, parts of it can be missing without a warning. `--speakers` with automatic language
  detection reduces this, because pauses between speakers then start a new section.
- No live transcription; text appears when the file is done

## Privacy

Audio is processed locally and never uploaded. Only `setup.sh` needs the internet. If you ask Claude to read or
summarize a transcript, that text is sent to Claude.

## Layout

| Path | Purpose |
|---|---|
| `transcribe.py` | decoding, splitting, transcription, speaker labels |
| `app/Transcriber.swift` | user interface, runs `transcribe.py` |
| `app/build.sh` | builds and installs only the app |
| `skill/`, `bin/` | Claude Code skill and terminal command |
| `setup.sh` | sets everything up |

## License

[MIT](LICENSE). Cohere Transcribe 2 (Apache 2.0),
[Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization) (OpenMDW 1.1), mlx-audio (MIT) and
ffmpeg are separate projects under their own licenses and are not included here.
