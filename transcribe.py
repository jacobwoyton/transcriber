"""Transcribe audio or video files locally with Cohere Transcribe 2 (MLX)."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"  # everything runs from the local model folder

import numpy as np

ROOT = Path(__file__).resolve().parent
MODEL_DIR = ROOT / "models" / "cohere-transcribe-2.0"
SPEAKER_MODEL_DIR = ROOT / "models" / "nemotron-3-diarization"
FALLBACK_DIR = Path.home() / "Transcripts"
SAMPLE_RATE = 16000
MAX_CHUNK = 35 * SAMPLE_RATE
SEARCH = 5 * SAMPLE_RATE
WINDOW = 1600
MIN_PAUSE = 3200  # 0.2 s; shorter gaps also occur inside words
SENTENCE_END = tuple(".?!…。？！")
MIN_TURN_CHUNK = 4 * SAMPLE_RATE  # shorter clips make language detection unreliable
LANGUAGES = "auto ar de el en es fr it ja ko nl pl pt vi zh".split()


def find_ffmpeg():
    # Apps started from Finder do not get the Homebrew PATH.
    for candidate in (shutil.which("ffmpeg"), "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"):
        if candidate and Path(candidate).exists():
            return candidate
    raise RuntimeError("ffmpeg fehlt (brew install ffmpeg)")


def decode(path):
    if not path.is_file():
        raise RuntimeError("Datei nicht gefunden")
    result = subprocess.run(
        [find_ffmpeg(), "-nostdin", "-v", "error", "-i", str(path.resolve()), "-map", "0:a:0",
         "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-"],
        capture_output=True,
    )
    audio = np.frombuffer(result.stdout[: len(result.stdout) // 4 * 4], dtype=np.float32)
    if audio.size == 0:
        raise RuntimeError("Keine lesbare Tonspur gefunden")
    warning = None
    if result.returncode != 0:
        warning = "Datei ist beschädigt, das Transkript ist eventuell unvollständig"
    return audio, warning


def chunks(audio, cuts=()):
    """Split at the quietest point in the last 5 s of each 35 s window, and at the given cuts."""
    position = 0
    while position < len(audio):
        end = min(position + MAX_CHUNK, len(audio))
        cut = next((c for c in cuts if c >= position + MIN_TURN_CHUNK), None)
        if cut is not None and cut <= end and len(audio) - cut >= MIN_TURN_CHUNK:
            yield position, cut
            position = cut
            continue
        if end < len(audio):
            tail = audio[end - SEARCH : end].reshape(-1, WINDOW)
            end = end - SEARCH + int(np.argmin((tail**2).mean(axis=1))) * WINDOW
        yield position, end
        position = end


def clock(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600:02d}:{seconds % 3600 // 60:02d}:{seconds % 60:02d}"


class Speakers:
    """Who speaks when, as one probability per speaker and time step."""

    def __init__(self, model, audio):
        import mlx.core as mx

        self.probabilities = np.array(model.generate(audio).speaker_probs.astype(mx.float32))
        self.rate = len(self.probabilities) / (len(audio) / SAMPLE_RATE)

    def at(self, start, end, default):
        first = min(int(start * self.rate), len(self.probabilities) - 1)
        mean = self.probabilities[first : max(first + 1, int(end * self.rate))].mean(axis=0)
        return int(mean.argmax()) if mean.max() >= 0.2 else default

    def changes(self, audio):
        """Sample positions of pauses between two speakers. Changes without a pause are left out."""
        active = np.flatnonzero(self.probabilities.max(axis=1) > 0.5)
        runs = []
        for step, speaker in zip(active, self.probabilities[active].argmax(axis=1)):
            if runs and runs[-1][0] == speaker:
                runs[-1][2] = step
            else:
                runs.append([speaker, step, step])
        runs = [run for run in runs if run[2] - run[1] >= 2 * self.rate]  # skip brief mix-ups
        silence = 0.02 * float((audio**2).mean())
        cuts = []
        for before, after in zip(runs, runs[1:]):
            if before[0] == after[0]:
                continue
            edges = sorted((before[2], after[1]))
            first = max(0, int((edges[0] / self.rate - 0.4) * SAMPLE_RATE))
            last = min(len(audio), int((edges[1] / self.rate + 0.4) * SAMPLE_RATE)) - MIN_PAUSE
            levels = [(float((audio[i : i + MIN_PAUSE] ** 2).mean()), i) for i in range(first, last, WINDOW // 10)]
            if levels and min(levels)[0] < silence:
                cuts.append(min(levels)[1] + MIN_PAUSE // 2)
        return cuts


def split_words(text, words):
    """Cut the text at the start of each timed word, so words without a time are never lost."""
    pieces, cursor = [], 0
    for word in words:
        start = text.find(word["word"], cursor)
        if start < 0:
            continue
        cursor = start + len(word["word"])
        pieces.append([start, word["start"], word["end"]])
    if pieces:
        pieces[0][0] = 0
    ends = [piece[0] for piece in pieces[1:]] + [len(text)]
    return [(text[start:end], begin, stop) for (start, begin, stop), end in zip(pieces, ends)]


def speaker_turns(segments, speakers, language):
    """Group the words into turns: [speaker, start time, text]."""
    separator = "" if language in ("ja", "zh") else " "
    runs, current = [], 0
    for segment in segments:
        pieces = split_words(segment["text"], segment["words"])
        pieces = pieces or [(segment["text"], segment["start"], segment["end"])]
        for index, (text, start, end) in enumerate(pieces):
            current = speakers.at(start, end, current)
            if index == 0 and runs:
                runs[-1][2] += separator
            if runs and runs[-1][0] == current:
                runs[-1][2] += text
                runs[-1][3] += 1
            else:
                runs.append([current, start, text, 1])
    # One or two words in the middle of someone else's sentence are a mix-up, not a turn.
    turns = []
    for index, (speaker, start, text, count) in enumerate(runs):
        inside = turns and index < len(runs) - 1 and turns[-1][0] == runs[index + 1][0]
        if inside and count <= 2 and turns[-1][2].rstrip()[-1:] not in SENTENCE_END:
            speaker = turns[-1][0]
        if turns and turns[-1][0] == speaker:
            turns[-1][2] += text
        else:
            turns.append([speaker, start, text])
    numbers = {}
    return [(numbers.setdefault(s, len(numbers) + 1), start, " ".join(text.split())) for s, start, text in turns]


def format_turns(turns):
    return "\n\n".join(f"Sprecher {speaker} [{clock(start)}]\n{text}" for speaker, start, text in turns)


def format_text(segments, timestamps, language):
    if timestamps:
        return "\n\n".join(f"[{clock(s['start'])}] {s['text']}" for s in segments)
    separator = "" if language in ("ja", "zh") else " "
    paragraphs, current = [], ""
    for segment in segments:
        current = (current + separator + segment["text"]).strip()
        if len(current) > 600 and current[-1] in SENTENCE_END:
            paragraphs.append(current)
            current = ""
    if current:
        paragraphs.append(current)
    return "\n\n".join(paragraphs)


def save(text, source, output_dir):
    """Write a new file; never overwrite an existing one."""
    targets = [output_dir] if output_dir else [source.parent, FALLBACK_DIR]
    for index, folder in enumerate(targets):
        try:
            folder.mkdir(parents=True, exist_ok=True)
            number = 1
            while True:
                suffix = "" if number == 1 else f" {number}"
                target = folder / f"{source.stem}{suffix}.txt"
                try:
                    with target.open("x", encoding="utf-8") as handle:
                        handle.write(text + "\n")
                    return target
                except FileExistsError:
                    number += 1
        except OSError:
            if index == len(targets) - 1:
                raise


def main():
    parser = argparse.ArgumentParser(prog="transcribe", description=__doc__)
    parser.add_argument("files", nargs="+", type=Path)
    parser.add_argument("--language", choices=LANGUAGES, default="auto")
    parser.add_argument("--clean", action="store_true", help="remove fillers and repetitions")
    parser.add_argument("--timestamps", action="store_true", help="prefix each ~30 s block with its time")
    parser.add_argument("--speakers", action="store_true", help="label up to 8 speakers, with the time of each turn")
    parser.add_argument("--output-dir", type=Path, help="default: next to the audio file")
    parser.add_argument("--events", action="store_true", help="JSON lines for the Mac app")
    args = parser.parse_args()

    def emit(event, index, **data):
        if args.events:
            print(json.dumps({"event": event, "index": index, **data}), flush=True)
        elif event == "progress":
            print(f"\r{args.files[index].name}: {data['value']:.0%}", end="", file=sys.stderr, flush=True)
        elif event == "done":
            print(f"\r{args.files[index].name}: {data['duration']:.0f} s Audio in {data['elapsed']:.0f} s", file=sys.stderr)
            if data["warning"]:
                print(f"Warnung: {data['warning']}", file=sys.stderr)
            print(data["output"])
        elif event == "error":
            print(f"\r{args.files[index].name}: {data['message']}", file=sys.stderr)

    model, speaker_model, failed = None, None, False
    for index, path in enumerate(args.files):
        try:
            emit("progress", index, value=0.0)
            audio, warning = decode(path)
            if model is None:
                from mlx_audio.stt import load

                model = load(str(MODEL_DIR))
            started, segments, speakers = time.perf_counter(), [], None
            if args.speakers:
                if speaker_model is None:
                    if not SPEAKER_MODEL_DIR.is_dir():
                        raise RuntimeError("Sprechermodell fehlt, bitte setup.sh ausführen")
                    from mlx_audio.vad import load as load_speaker_model

                    speaker_model = load_speaker_model(str(SPEAKER_MODEL_DIR))
                speakers = Speakers(speaker_model, audio)
            # The model writes one language per chunk, so speakers get chunks of their own.
            cuts = speakers.changes(audio) if speakers and args.language == "auto" else ()
            for start, end in chunks(audio, cuts):
                result = model.generate(
                    audio[start:end],
                    language=args.language,
                    transcript_mode="clean" if args.clean else "verbatim",
                    word_timestamps=args.speakers,
                )
                if result.text.strip():
                    offset = start / SAMPLE_RATE
                    words = [{"word": w["word"], "start": w["start"] + offset, "end": w["end"] + offset}
                             for s in result.segments for w in s.get("words", [])]
                    segments.append({"start": offset, "end": end / SAMPLE_RATE,
                                     "text": result.text.strip(), "words": words})
                emit("progress", index, value=end / len(audio))
            if not segments:
                raise RuntimeError("Keine Sprache erkannt")
            if speakers:
                text = format_turns(speaker_turns(segments, speakers, args.language))
            else:
                text = format_text(segments, args.timestamps, args.language)
            output = save(text, path, args.output_dir)
            emit("done", index, output=str(output.resolve()), warning=warning,
                 duration=len(audio) / SAMPLE_RATE, elapsed=time.perf_counter() - started)
        except Exception as error:
            failed = True
            emit("error", index, message=str(error) or type(error).__name__)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
