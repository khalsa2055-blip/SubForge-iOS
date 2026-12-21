#!/usr/bin/env python3
"""Apply the WhisperKit issue #525 EOT-prefill guard to the local SwiftPM checkout."""
from pathlib import Path
import sys

root = Path(".build/checkouts")
matches = list(root.glob("**/Sources/WhisperKit/Core/TextDecoder.swift"))
if len(matches) != 1:
    raise SystemExit(
        f"Expected one WhisperKit TextDecoder.swift under {root}, found {len(matches)}."
    )

path = matches[0]
# SwiftPM checks out package sources read-only; make only this diagnostic file writable.
path.chmod(path.stat().st_mode | 0o200)
source = path.read_text(encoding="utf-8")
old = """let isSegmentCompleted =
                (sampleResult.completed && !isPrefill) ||"""
new = """let ignoresSampledPrediction = tokenIndex < initialPromptIndex
            let isSegmentCompleted =
                (sampleResult.completed && !ignoresSampledPrediction) ||"""

if new in source:
    print(f"Already patched: {path}")
    raise SystemExit(0)
if old not in source:
    raise SystemExit(
        "Expected WhisperKit v1.2.0 completion guard was not found. "
        "Refusing to patch an unexpected source version."
    )

source = source.replace(old, new, 1)
path.write_text(source, encoding="utf-8")
print(f"Applied forced-prefix EOT guard to {path}")
