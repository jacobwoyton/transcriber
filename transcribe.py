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
FALLBACK_DIR = Path.home() / "Transcripts"
SAMPLE_RATE = 16000
MAX_CHUNK = 35 * SAMPLE_RATE
SEARCH = 5 * SAMPLE_RATE
WINDOW = 1600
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


def chunks(audio):
    """Split at the quietest point in the last 5 s of each 35 s window."""
    position = 0
    while position < len(audio):
        end = min(position + MAX_CHUNK, len(audio))
        if end < len(audio):
            tail = audio[end - SEARCH : end].reshape(-1, WINDOW)
            end = end - SEARCH + int(np.argmin((tail**2).mean(axis=1))) * WINDOW
        yield position, end
        position = end


def clock(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600:02d}:{seconds % 3600 // 60:02d}:{seconds % 60:02d}"


def format_text(segments, timestamps, language):
    if timestamps:
        return "\n\n".join(f"[{clock(s['start'])}] {s['text']}" for s in segments)
    separator = "" if language in ("ja", "zh") else " "
    paragraphs, current = [], ""
    for segment in segments:
        current = (current + separator + segment["text"]).strip()
        if len(current) > 600 and current[-1] in ".?!…。？！":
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

    model, failed = None, False
    for index, path in enumerate(args.files):
        try:
            emit("progress", index, value=0.0)
            audio, warning = decode(path)
            if model is None:
                from mlx_audio.stt import load

                model = load(str(MODEL_DIR))
            started, segments = time.perf_counter(), []
            for start, end in chunks(audio):
                result = model.generate(
                    audio[start:end],
                    language=args.language,
                    transcript_mode="clean" if args.clean else "verbatim",
                )
                if result.text.strip():
                    segments.append({"start": start / SAMPLE_RATE, "text": result.text.strip()})
                emit("progress", index, value=end / len(audio))
            if not segments:
                raise RuntimeError("Keine Sprache erkannt")
            output = save(format_text(segments, args.timestamps, args.language), path, args.output_dir)
            emit("done", index, output=str(output.resolve()), warning=warning,
                 duration=len(audio) / SAMPLE_RATE, elapsed=time.perf_counter() - started)
        except Exception as error:
            failed = True
            emit("error", index, message=str(error) or type(error).__name__)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
