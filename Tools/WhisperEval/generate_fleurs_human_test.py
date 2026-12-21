#!/usr/bin/env python3
"""Create a small, matched human-speech benchmark from Google's FLEURS test split.

FLEURS audio and transcripts are licensed CC-BY-4.0. The same sentence IDs are
parallel across en_us, fr_fr and ar_eg. We use human French and Arabic speech,
with the corresponding human-checked English reference sentence.
"""
from __future__ import annotations

import csv
import json
import subprocess
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
OUT = Path("output")
DATA = OUT / "fleurs"
SELECTED_IDS = ["1679", "1707", "1829"]
LANGUAGES = [
    ("fr_fr", "fr", "French"),
    ("ar_eg", "ar", "Arabic"),
]

def run(args: list[str]) -> str:
    p = subprocess.run(args, check=True, capture_output=True, text=True)
    return p.stdout.strip()

def read_rows(path: Path) -> dict[str, list[dict[str, str]]]:
    rows: dict[str, list[dict[str, str]]] = {}
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        for row in csv.reader(f, delimiter="\t"):
            if len(row) < 7:
                continue
            sentence_id = row[0].strip()
            if not sentence_id.isdigit():
                continue
            rows.setdefault(sentence_id, []).append({
                "filename": row[1].strip(),
                "text": row[2].strip(),
                "samples": row[5].strip(),
                "gender": row[6].strip(),
            })
    return rows

def choose_row(rows: dict[str, list[dict[str, str]]], sentence_id: str) -> dict[str, str]:
    candidates = rows.get(sentence_id, [])
    if not candidates:
        raise RuntimeError(f"FLEURS sentence ID {sentence_id} is missing.")
    # Prefer natural-length samples between 4 and 20 seconds; retain original
    # speaker metadata so test results can be repeated.
    valid = []
    for item in candidates:
        try:
            seconds = int(item["samples"]) / 16000.0
        except ValueError:
            continue
        if 4.0 <= seconds <= 20.0:
            valid.append(item)
    if not valid:
        raise RuntimeError(f"No 4–20 second audio sample for sentence ID {sentence_id}.")
    return valid[0]

def extract_member(archive_path: Path, filename: str, destination: Path) -> None:
    matches = []
    with tarfile.open(archive_path, "r:gz") as archive:
        for member in archive:
            if member.isfile() and Path(member.name).name == filename:
                matches.append(member)
                break
        if not matches:
            raise RuntimeError(f"{filename} was not found inside {archive_path}.")
        source = archive.extractfile(matches[0])
        if source is None:
            raise RuntimeError(f"Cannot read {filename} inside {archive_path}.")
        destination.write_bytes(source.read())

def convert_audio(source: Path, destination: Path) -> float:
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-i", str(source), "-ac", "1", "-ar", "16000",
        "-c:a", "pcm_s16le", str(destination)
    ], check=True)
    return float(run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(destination)
    ]))

def make_video(wav: Path, video: Path, duration: float) -> None:
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "color=c=0x182334:s=1280x720:r=1",
        "-i", str(wav), "-t", f"{duration:.4f}", "-shortest",
        "-c:v", "libx264", "-preset", "veryfast", "-tune", "stillimage",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
        "-movflags", "+faststart", str(video)
    ], check=True)

def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    DATA.mkdir(parents=True, exist_ok=True)

    english_rows = read_rows(DATA / "en_us-test.tsv")
    language_rows = {
        locale: read_rows(DATA / f"{locale}-test.tsv")
        for locale, _, _ in LANGUAGES
    }

    common = set(english_rows)
    for rows in language_rows.values():
        common &= set(rows)
    selected = [sid for sid in SELECTED_IDS if sid in common]
    if len(selected) != len(SELECTED_IDS):
        missing = sorted(set(SELECTED_IDS) - set(selected))
        raise RuntimeError(f"Selected parallel FLEURS IDs missing across languages: {missing}")

    # Archives are downloaded by the workflow and contain the test-set WAVs.
    archives = {
        locale: DATA / locale / "audio" / "test.tar.gz"
        for locale, _, _ in LANGUAGES
    }
    ranges = []
    all_reference = []
    combined_audio_entries = []
    details = [
        "Dataset: Google FLEURS test split (CC-BY-4.0)",
        "Human-recorded French and Egyptian Arabic speech; English reference text.",
        "Sentence IDs: " + ", ".join(selected),
        "Each WAV is converted to mono 16 kHz PCM, then muxed into a silent-video MP4.",
    ]
    cursor = 0.0
    for locale, code, name in LANGUAGES:
        for sid in selected:
            src_row = choose_row(language_rows[locale], sid)
            en_row = choose_row(english_rows, sid)
            raw_audio = OUT / f"fleurs-{code}-{sid}-original.wav"
            wav = OUT / f"fleurs-{code}-{sid}.wav"
            video = OUT / f"fleurs-{code}-{sid}.mp4"
            extract_member(archives[locale], src_row["filename"], raw_audio)
            duration = convert_audio(raw_audio, wav)
            if not 4.0 <= duration <= 20.0:
                raise RuntimeError(f"Unexpected duration for {code}/{sid}: {duration:.2f}s")
            make_video(wav, video, duration)
            ranges.append({
                "languageCode": code,
                "languageName": name,
                "sampleID": sid,
                "audioFile": wav.name,
                "videoFile": video.name,
                "startSeconds": round(cursor, 4),
                "endSeconds": round(cursor + duration, 4),
                "sourceText": src_row["text"],
                "referenceEnglish": en_row["text"],
            })
            combined_audio_entries.append(wav)
            all_reference.append(en_row["text"])
            details.append(
                f"{code}/{sid}: {src_row['filename']} ({src_row['gender']}), "
                f"{duration:.2f}s; ref={en_row['filename']}"
            )
            cursor += duration + 0.6

    concat = OUT / "fleurs-concat.txt"
    with concat.open("w", encoding="utf-8") as f:
        for wav in combined_audio_entries:
            escaped = str(wav.resolve()).replace("'", "'\\''")
            f.write(f"file '{escaped}'\n")
            silence = DATA / "silence.wav"
            if not silence.exists():
                subprocess.run([
                    "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                    "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
                    "-t", "0.6", "-ac", "1", "-ar", "16000",
                    "-c:a", "pcm_s16le", str(silence)
                ], check=True)
            f.write(f"file '{silence.resolve()}'\n")

    combined = OUT / "fleurs-combined.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "concat", "-safe", "0", "-i", str(concat),
        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(combined)
    ], check=True)
    combined_duration = float(run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(combined)
    ]))
    combined_video = OUT / "Whisper-FLEURS-Human-Test.mp4"
    make_video(combined, combined_video, combined_duration)

    (OUT / "fleurs-english-reference.txt").write_text(
        "\n\n".join(all_reference) + "\n", encoding="utf-8"
    )
    (OUT / "fleurs-language-ranges.json").write_text(
        json.dumps(ranges, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (OUT / "fleurs-test-details.txt").write_text(
        "\n".join(details) + f"\nCombined duration: {combined_duration:.2f}s\n",
        encoding="utf-8"
    )
    print((OUT / "fleurs-test-details.txt").read_text(encoding="utf-8"))
    print(f"VIDEO: {combined_video}")
    print(f"MANIFEST: {OUT / 'fleurs-language-ranges.json'}")

if __name__ == "__main__":
    main()
