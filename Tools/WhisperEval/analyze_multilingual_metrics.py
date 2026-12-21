#!/usr/bin/env python3
"""Calculate per-language English-translation WER from WhisperKit segment diagnostics."""
from __future__ import annotations

import argparse
import json
import re
import unicodedata
from pathlib import Path

def tokens(text: str) -> list[str]:
    folded = unicodedata.normalize("NFKD", text.casefold())
    ascii_text = folded.encode("ascii", "ignore").decode("ascii")
    return re.findall(r"[a-z0-9']+", ascii_text)

def edit_counts(reference: list[str], hypothesis: list[str]) -> tuple[int, int, int]:
    rows = len(reference) + 1
    columns = len(hypothesis) + 1
    distance = [[0] * columns for _ in range(rows)]
    for i in range(rows):
        distance[i][0] = i
    for j in range(columns):
        distance[0][j] = j

    for i in range(1, rows):
        for j in range(1, columns):
            if reference[i - 1] == hypothesis[j - 1]:
                distance[i][j] = distance[i - 1][j - 1]
            else:
                distance[i][j] = min(
                    distance[i - 1][j - 1] + 1,
                    distance[i - 1][j] + 1,
                    distance[i][j - 1] + 1,
                )

    substitutions = deletions = insertions = 0
    i, j = len(reference), len(hypothesis)
    while i > 0 or j > 0:
        if i > 0 and j > 0 and reference[i - 1] == hypothesis[j - 1]:
            i -= 1
            j -= 1
        elif i > 0 and j > 0 and distance[i][j] == distance[i - 1][j - 1] + 1:
            substitutions += 1
            i -= 1
            j -= 1
        elif i > 0 and distance[i][j] == distance[i - 1][j] + 1:
            deletions += 1
            i -= 1
        else:
            insertions += 1
            j -= 1
    return substitutions, deletions, insertions

def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--segments", type=Path, required=True)
    parser.add_argument("--model-metrics", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    segments = json.loads(args.segments.read_text(encoding="utf-8"))
    model_metrics = json.loads(args.model_metrics.read_text(encoding="utf-8"))

    by_language: dict[str, dict[str, object]] = {}
    for item in manifest["languages"]:
        by_language[item["code"]] = {
            "name": item["name"],
            "reference": [],
            "hypothesis": [],
            "clip_count": 0,
        }

    accepted = [segment for segment in segments if segment.get("accepted")]
    for clip in manifest["segments"]:
        language = clip["language"]
        start = float(clip["start_seconds"])
        end = float(clip["end_seconds"])
        hypothesis_parts = []
        for segment in accepted:
            midpoint = (float(segment["start"]) + float(segment["end"])) / 2.0
            if start <= midpoint < end:
                hypothesis_parts.append(str(segment["text"]))
        record = by_language[language]
        record["reference"].extend(tokens(str(clip["english_reference"])))
        record["hypothesis"].extend(tokens(" ".join(hypothesis_parts)))
        record["clip_count"] = int(record["clip_count"]) + 1

    language_results = {}
    total_sub = total_del = total_ins = total_words = 0
    for code, record in by_language.items():
        reference = record["reference"]
        hypothesis = record["hypothesis"]
        sub, delete, insert = edit_counts(reference, hypothesis)
        errors = sub + delete + insert
        wer = 100.0 * errors / max(1, len(reference))
        language_results[code] = {
            "language": record["name"],
            "clips": record["clip_count"],
            "reference_words": len(reference),
            "recognized_words": len(hypothesis),
            "substitutions": sub,
            "deletions": delete,
            "insertions": insert,
            "word_error_rate_percent": round(wer, 2),
            "word_match_percent": round(max(0.0, 100.0 - wer), 2),
        }
        total_sub += sub
        total_del += delete
        total_ins += insert
        total_words += len(reference)

    total_errors = total_sub + total_del + total_ins
    overall_wer = 100.0 * total_errors / max(1, total_words)
    detected = model_metrics.get("detectedLanguages", [])
    missing_detected = [
        item["code"] for item in manifest["languages"]
        if item["code"] not in detected and not (item["code"] == "jp" and "ja" in detected)
    ]
    report = {
        "model": model_metrics.get("model"),
        "task": model_metrics.get("task"),
        "audio_duration_seconds": model_metrics.get("lastSegmentEndSeconds"),
        "subtitle_coverage_percent": model_metrics.get("subtitleCoveragePercent"),
        "detected_languages": detected,
        "source_languages_not_listed_by_model": missing_detected,
        "overall": {
            "reference_words": total_words,
            "substitutions": total_sub,
            "deletions": total_del,
            "insertions": total_ins,
            "word_error_rate_percent": round(overall_wer, 2),
            "word_match_percent": round(max(0.0, 100.0 - overall_wer), 2),
        },
        "per_language": language_results,
        "warning": (
            "This is a synthetic eSpeak NG benchmark. Translation wording can vary, "
            "so WER is a controlled comparison and not a universal real-world accuracy score."
        ),
    }
    args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    print(f"MODEL: {report['model']}")
    print(f"SUBTITLE COVERAGE: {report['subtitle_coverage_percent']}%")
    print(f"DETECTED LANGUAGES: {', '.join(detected)}")
    print(f"OVERALL WORD MATCH: {report['overall']['word_match_percent']}%")
    for code, result in language_results.items():
        print(
            f"{result['language']} ({code}): {result['word_match_percent']}% word match "
            f"from {result['reference_words']} reference words"
        )

    coverage = float(report["subtitle_coverage_percent"] or 0.0)
    if coverage < 90.0:
        raise SystemExit(
            f"Long-audio coverage is below 90% ({coverage:.2f}%). Check for dropped tail segments."
        )

if __name__ == "__main__":
    main()
