#!/usr/bin/env python3
"""Build a small parallel human-speech set from the official Google FLEURS test split."""
from __future__ import annotations

import csv
import json
import subprocess
import tarfile
from pathlib import Path

OUT = Path("output")
DATA = OUT / "fleurs"
PREFERRED_IDS = ["1829", "1661"]
MAX_SAMPLES = 2
LANGUAGES = [
    ("fr_fr", "fr", "French"),
    ("ar_eg", "ar", "Arabic"),
]

def run(args: list[str]) -> str:
    result = subprocess.run(args, check=True, capture_output=True, text=True)
    return result.stdout.strip()

def read_rows(path: Path) -> dict[str, list[dict[str, str]]]:
    rows: dict[str, list[dict[str, str]]] = {}
    with path.open("r", encoding="utf-8-sig", newline="") as f:
        for row in csv.reader(f, delimiter="\t"):
            if len(row) < 7:
                continue
            sid = row[0].strip()
            if not sid.isdigit():
                continue
            rows.setdefault(sid, []).append({
                "filename": row[1].strip(),
                "text": row[2].strip(),
                "samples": row[5].strip(),
                "gender": row[6].strip(),
            })
    return rows

def usable_row(rows: dict[str, list[dict[str, str]]], sid: str) -> dict[str, str] | None:
    for item in rows.get(sid, []):
        try:
            seconds = int(item["samples"]) / 16000.0
        except ValueError:
            continue
        if 4.0 <= seconds <= 20.0 and item["filename"].endswith(".wav"):
            return item
    return None

def extract_members(archive_path: Path, wanted: dict[str, Path]) -> None:
    remaining = set(wanted)
    with tarfile.open(archive_path, "r:gz") as archive:
        for member in archive:
            if not member.isfile():
                continue
            basename = Path(member.name).name
            if basename not in remaining:
                continue
            source = archive.extractfile(member)
            if source is None:
                raise RuntimeError(f"Cannot read {member.name} from {archive_path}.")
            wanted[basename].write_bytes(source.read())
            remaining.remove(basename)
            if not remaining:
                break
    if remaining:
        raise RuntimeError(
            f"Audio files missing from {archive_path}: {', '.join(sorted(remaining))}"
        )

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
    en_rows = read_rows(DATA / "en_us-test.tsv")
    language_rows = {
        locale: read_rows(DATA / f"{locale}-test.tsv")
        for locale, _, _ in LANGUAGES
    }

    common = set(en_rows)
    for rows in language_rows.values():
        common &= set(rows)

    selected: list[str] = []
    for sid in PREFERRED_IDS:
        if sid in common and usable_row(en_rows, sid) is not None and all(
            usable_row(rows, sid) is not None for rows in language_rows.values()
        ):
            selected.append(sid)
    for sid in sorted(common, key=lambda value: int(value)):
        if len(selected) >= MAX_SAMPLES:
            break
        if sid in selected:
            continue
        if usable_row(en_rows, sid) is None:
            continue
        if all(usable_row(rows, sid) is not None for rows in language_rows.values()):
            selected.append(sid)

    if len(selected) < 2:
        raise RuntimeError(
            f"Only {len(selected)} common 4–20 second sentence IDs were found "
            "across en_us, fr_fr and ar_eg."
        )

    details = [
        "Dataset: Google FLEURS test split (CC-BY-4.0)",
        "Human-recorded French and Egyptian Arabic speech, scored against "
        "parallel English reference sentences.",
        "Languages: en_us, fr_fr, ar_eg",
        "Selected sentence IDs: " + ", ".join(selected),
    ]
    ranges = []
    references = []
    concat_entries = []
    cursor = 0.0

    for locale, code, name in LANGUAGES:
        archive_path = DATA / locale / "audio" / "test.tar.gz"
        plan = []
        wanted: dict[str, Path] = {}
        for sid in selected:
            source_row = usable_row(language_rows[locale], sid)
            english_row = usable_row(en_rows, sid)
            assert source_row is not None and english_row is not None
            raw = OUT / f"fleurs-{code}-{sid}-original.wav"
            if source_row["filename"] in wanted:
                raise RuntimeError(f"Duplicate FLEURS audio name: {source_row['filename']}")
            wanted[source_row["filename"]] = raw
            plan.append((sid, source_row, english_row, raw))
        extract_members(archive_path, wanted)

        for sid, source_row, english_row, raw in plan:
            wav = OUT / f"fleurs-{code}-{sid}.wav"
            video = OUT / f"fleurs-{code}-{sid}.mp4"
            duration = convert_audio(raw, wav)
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
                "sourceText": source_row["text"],
                "referenceEnglish": english_row["text"],
            })
            references.append(english_row["text"])
            concat_entries.append(wav)
            details.append(
                f"{code}/{sid}: {source_row['filename']} ({source_row['gender']}), "
                f"{duration:.2f}s; English reference row={english_row['filename']}"
            )
            cursor += duration + 0.6

    silence = DATA / "silence.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
        "-t", "0.6", "-ac", "1", "-ar", "16000",
        "-c:a", "pcm_s16le", str(silence)
    ], check=True)

    concat = OUT / "fleurs-concat.txt"
    with concat.open("w", encoding="utf-8") as f:
        for wav in concat_entries:
            escaped = str(wav.resolve()).replace("'", "'\\''")
            f.write(f"file '{escaped}'\n")
            escaped_silence = str(silence.resolve()).replace("'", "'\\''")
            f.write(f"file '{escaped_silence}'\n")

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
        "\n\n".join(references) + "\n", encoding="utf-8"
    )
    (OUT / "fleurs-language-ranges.json").write_text(
        json.dumps(ranges, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    details.append(f"Combined duration: {combined_duration:.2f}s")
    (OUT / "fleurs-test-details.txt").write_text(
        "\n".join(details) + "\n", encoding="utf-8"
    )
    print((OUT / "fleurs-test-details.txt").read_text(encoding="utf-8"))
    print(f"VIDEO: {combined_video}")
    print(f"MANIFEST: {OUT / 'fleurs-language-ranges.json'}")

if __name__ == "__main__":
    main()
