#!/usr/bin/env python3
"""Prepare parallel human-speech FLEURS batches longer than one Whisper window."""
from __future__ import annotations

import csv
import json
import subprocess
import tarfile
from pathlib import Path

OUT = Path("output")
DATA = OUT / "fleurs"
PREFERRED_IDS = ["1679", "1829", "1661"]
MAX_SAMPLES = 4
MIN_SECONDS = 4.0
MAX_SECONDS = 20.0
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
            # FLEURS TSV: id, file_name, raw_transcription, transcription,
            # graphemes, num_samples, gender.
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
        if MIN_SECONDS <= seconds <= MAX_SECONDS and item["filename"].endswith(".wav"):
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

def make_concat_audio(wavs: list[Path], output: Path, silence: Path) -> float:
    concat = output.with_suffix(".concat.txt")
    with concat.open("w", encoding="utf-8") as f:
        for wav in wavs:
            f.write(f"file '{wav.resolve()}'\n")
            f.write(f"file '{silence.resolve()}'\n")
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "concat", "-safe", "0", "-i", str(concat),
        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(output)
    ], check=True)
    return float(run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(output)
    ]))

def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    DATA.mkdir(parents=True, exist_ok=True)
    en_rows = read_rows(DATA / "en_us-test.tsv")
    lang_rows = {
        locale: read_rows(DATA / f"{locale}-test.tsv")
        for locale, _, _ in LANGUAGES
    }

    common = set(en_rows)
    for rows in lang_rows.values():
        common &= set(rows)

    selected: list[str] = []
    for sid in PREFERRED_IDS:
        if sid in common and usable_row(en_rows, sid) is not None and all(
            usable_row(rows, sid) is not None for rows in lang_rows.values()
        ):
            selected.append(sid)
    for sid in sorted(common, key=lambda value: int(value)):
        if len(selected) >= MAX_SAMPLES:
            break
        if sid in selected or usable_row(en_rows, sid) is None:
            continue
        if all(usable_row(rows, sid) is not None for rows in lang_rows.values()):
            selected.append(sid)

    if len(selected) < 3:
        raise RuntimeError(f"Only {len(selected)} common parallel sentence IDs are usable.")

    silence = DATA / "silence.wav"
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono",
        "-t", "0.5", "-ac", "1", "-ar", "16000",
        "-c:a", "pcm_s16le", str(silence)
    ], check=True)

    ranges = []
    details = [
        "Dataset: Google FLEURS test split (CC-BY-4.0)",
        "Real human speech, parallel French/Egyptian Arabic with English reference.",
        "Parallel sentence IDs: " + ", ".join(selected),
        "Each language is concatenated into one >30s clip with short silence gaps.",
        "Compared fullFile and 30s incremental loading on the same audio.",
    ]
    all_english = []

    for locale, code, name in LANGUAGES:
        archive_path = DATA / locale / "audio" / "test.tar.gz"
        plan = []
        wanted: dict[str, Path] = {}
        for sid in selected:
            source = usable_row(lang_rows[locale], sid)
            english = usable_row(en_rows, sid)
            assert source is not None and english is not None
            raw = OUT / f"fleurs-{code}-{sid}-original.wav"
            if source["filename"] in wanted:
                raise RuntimeError(f"Duplicate archive file name: {source['filename']}")
            wanted[source["filename"]] = raw
            plan.append((sid, source, english, raw))
        extract_members(archive_path, wanted)

        wave_files = []
        source_sentences = []
        english_sentences = []
        duration_records = []
        for sid, source_row, english_row, raw in plan:
            wav = OUT / f"fleurs-{code}-{sid}.wav"
            video = OUT / f"fleurs-{code}-{sid}.mp4"
            seconds = convert_audio(raw, wav)
            if not MIN_SECONDS <= seconds <= MAX_SECONDS:
                raise RuntimeError(f"Unexpected duration for {code}/{sid}: {seconds:.2f}s")
            make_video(wav, video, seconds)
            wave_files.append(wav)
            source_sentences.append(source_row["text"])
            english_sentences.append(english_row["text"])
            all_english.append(english_row["text"])
            duration_records.append(
                f"{code}/{sid} {source_row['filename']} {source_row['gender']} {seconds:.2f}s"
            )

        batch_wav = OUT / f"fleurs-{code}-batch.wav"
        batch_seconds = make_concat_audio(wave_files, batch_wav, silence)
        if batch_seconds <= 30.0:
            raise RuntimeError(f"{code} batch is only {batch_seconds:.2f}s; need >30s.")
        batch_video = OUT / f"fleurs-{code}-batch.mp4"
        make_video(batch_wav, batch_video, batch_seconds)
        ranges.append({
            "languageCode": code,
            "languageName": name,
            "sampleID": "batch-30s",
            "audioFile": batch_wav.name,
            "videoFile": batch_video.name,
            "startSeconds": 0.0,
            "endSeconds": round(batch_seconds, 4),
            "sourceText": " ".join(source_sentences),
            "referenceEnglish": " ".join(english_sentences),
        })
        details.extend(duration_records)
        details.append(f"{code} batch duration: {batch_seconds:.2f}s")

    all_video = OUT / "Whisper-FLEURS-Human-Test.mp4"
    first_batch = OUT / "fleurs-fr-batch.mp4"
    first_duration = float(run([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(first_batch)
    ]))
    make_video(OUT / "fleurs-fr-batch.wav", all_video, first_duration)

    (OUT / "fleurs-english-reference.txt").write_text(
        "\n\n".join(all_english) + "\n", encoding="utf-8"
    )
    (OUT / "fleurs-language-ranges.json").write_text(
        json.dumps(ranges, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (OUT / "fleurs-test-details.txt").write_text("\n".join(details) + "\n", encoding="utf-8")
    print((OUT / "fleurs-test-details.txt").read_text(encoding="utf-8"))
    print(f"MANIFEST: {OUT / 'fleurs-language-ranges.json'}")

if __name__ == "__main__":
    main()
