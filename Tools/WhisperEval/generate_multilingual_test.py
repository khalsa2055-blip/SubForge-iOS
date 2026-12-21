#!/usr/bin/env python3
"""Build a multilingual Whisper translation benchmark using installed macOS voices."""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
OUTPUT = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT.parent.parent / "output"
OUTPUT.mkdir(parents=True, exist_ok=True)
ALL_DATA = json.loads((ROOT / "multilingual-reference.json").read_text(encoding="utf-8"))
requested_languages = {
    code.strip().lower()
    for code in __import__("os").environ.get("WHISPER_EVAL_LANGUAGES", "").split(",")
    if code.strip()
}
DATA = [
    item for item in ALL_DATA
    if not requested_languages or item["code"].lower() in requested_languages
]
unknown_languages = requested_languages - {item["code"].lower() for item in ALL_DATA}
if unknown_languages:
    raise SystemExit(f"Unknown language codes requested: {', '.join(sorted(unknown_languages))}")
if not DATA:
    raise SystemExit("No language references selected for the benchmark.")


def run(args: list[str]) -> str:
    result = subprocess.run(args, check=True, text=True, capture_output=True)
    return result.stdout.strip()


def duration(path: Path) -> float:
    return float(run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(path)
    ]))


voice_output = run(["say", "-v", "?"])
voices: dict[str, str] = {}
for line in voice_output.splitlines():
    parts = line.split()
    if len(parts) < 2:
        continue
    voice_name, locale = parts[0], parts[1]
    locale_match = re.match(r"^([a-z]{2,3})[_-]", locale.lower())
    if locale_match:
        voices.setdefault(locale_match.group(1), voice_name)

available = []
skipped = []
concat_entries = []
ranges = []
reference_blocks = []
cursor = 0.0
gap_seconds = 0.8

silence = OUTPUT / "silence.wav"
subprocess.run([
    "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
    "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
    "-t", str(gap_seconds), "-ac", "1", "-ar", "16000",
    "-c:a", "pcm_s16le", str(silence)
], check=True)

for item in DATA:
    code = item["code"]
    voice = voices.get(item["voicePrefix"])
    if not voice:
        skipped.append(f'{code} ({item["name"]}): no installed macOS speech voice')
        continue

    source_path = OUTPUT / f"source-{code}.txt"
    aiff_path = OUTPUT / f"source-{code}.aiff"
    wav_path = OUTPUT / f"source-{code}.wav"
    source_path.write_text(item["sourceText"], encoding="utf-8")

    try:
        subprocess.run([
            "say", "-v", voice, "-r", "145", "-f", str(source_path),
            "-o", str(aiff_path)
        ], check=True)
        subprocess.run([
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-i", str(aiff_path), "-ac", "1", "-ar", "16000",
            "-c:a", "pcm_s16le", str(wav_path)
        ], check=True)
        clip_duration = duration(wav_path)
        if not (5.0 <= clip_duration <= 120.0):
            raise RuntimeError(f"unexpected clip duration: {clip_duration:.2f}s")
    except Exception as error:
        skipped.append(f'{code} ({item["name"]}): generation failed: {error}')
        continue

    clip_video_path = OUTPUT / f"video-{code}.mp4"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x182334:s=1280x720:r=1",
        "-i", str(wav_path), "-t", f"{clip_duration:.4f}", "-shortest",
        "-c:v", "libx264", "-preset", "veryfast", "-tune", "stillimage",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
        "-movflags", "+faststart", str(clip_video_path)
    ], check=True)

    available.append(f'{code} ({item["name"]}) voice={voice}, duration={clip_duration:.2f}s')
    concat_entries.append(wav_path)
    ranges.append({
        "languageCode": code,
        "languageName": item["name"],
        "audioFile": wav_path.name,
        "videoFile": clip_video_path.name,
        "startSeconds": round(cursor, 4),
        "endSeconds": round(cursor + clip_duration, 4),
        "sourceText": item["sourceText"],
        "referenceEnglish": item["englishReference"]
    })
    reference_blocks.append(item["englishReference"])
    cursor += clip_duration + gap_seconds

if len(available) < 2:
    raise SystemExit(
        "Multilingual benchmark requires at least two installed non-English voices. "
        f"Found {len(available)}. Details: {available}; skipped: {skipped}"
    )

concat_file = OUTPUT / "multilingual-concat.txt"
with concat_file.open("w", encoding="utf-8") as handle:
    for index, wav_path in enumerate(concat_entries):
        escaped = str(wav_path.resolve()).replace("'", "'\\''")
        handle.write(f"file '{escaped}'\n")
        if index < len(concat_entries) - 1:
            escaped_silence = str(silence.resolve()).replace("'", "'\\''")
            handle.write(f"file '{escaped_silence}'\n")

combined = OUTPUT / "multilingual-combined.wav"
subprocess.run([
    "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
    "-f", "concat", "-safe", "0", "-i", str(concat_file),
    "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(combined)
], check=True)

reference_file = OUTPUT / "multilingual-reference-english.txt"
reference_file.write_text("\n\n".join(reference_blocks) + "\n", encoding="utf-8")
ranges_file = OUTPUT / "language-ranges.json"
ranges_file.write_text(json.dumps(ranges, ensure_ascii=False, indent=2), encoding="utf-8")

audio_duration = duration(combined)
video = OUTPUT / "Whisper-Multilingual-Test.mp4"
subprocess.run([
    "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
    "-f", "lavfi", "-i", "color=c=0x182334:s=1280x720:r=1",
    "-i", str(combined), "-t", f"{audio_duration:.4f}", "-shortest",
    "-c:v", "libx264", "-preset", "veryfast", "-tune", "stillimage",
    "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
    "-movflags", "+faststart", str(video)
], check=True)

details = [
    f"Audio duration: {audio_duration:.2f} seconds",
    f"Languages tested: {len(available)}",
    "",
    "TESTED:",
    *available,
    "",
    "SKIPPED:",
    *(skipped or ["None"]),
]
(OUTPUT / "multilingual-test-details.txt").write_text("\n".join(details) + "\n", encoding="utf-8")
print("\n".join(details))
print(f"MANIFEST: {ranges_file}")
print(f"VIDEO: {video}")
