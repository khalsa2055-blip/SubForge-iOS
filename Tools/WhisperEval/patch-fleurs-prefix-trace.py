#!/usr/bin/env python3
"""Instrument WhisperKit's forced-prefix decision without changing its behavior."""
from pathlib import Path

candidates = list(Path(".build/checkouts").glob("**/Sources/WhisperKit/Core/TextDecoder.swift"))
if len(candidates) != 1:
    raise SystemExit(f"Expected one TextDecoder.swift, found {len(candidates)}.")
path = candidates[0]
path.chmod(path.stat().st_mode | 0o200)
source = path.read_text(encoding="utf-8")

anchor = """            let isSegmentCompleted =
                (sampleResult.completed && !isPrefill) ||"""
trace = """            if tokenIndex <= 5 {
                print("[FLEURS_PREFIX_TRACE] index=\\(tokenIndex) initialPrompt=\\(initialPromptIndex) prefill=\\(isPrefill) lastPrefill=\\(isLastPrefillToken) firstToken=\\(isFirstToken) sampleCompleted=\\(sampleResult.completed) predicted=\\(nextToken) eot=\\(tokenizer.specialTokens.endToken) noSpeech=\\(noSpeechProb) firstTokenLogProb=\\(nextTokenLogProb) tokens=\\(currentTokens.count)")
            }

            let isSegmentCompleted =
                (sampleResult.completed && !isPrefill) ||"""
if "[FLEURS_PREFIX_TRACE]" in source:
    print(f"Trace already present in {path}")
elif anchor in source:
    source = source.replace(anchor, trace, 1)
else:
    raise SystemExit("The expected WhisperKit v1.2.0 completion guard was not found.")
path.write_text(source, encoding="utf-8")
print(f"Instrumented forced-prefix decision in {path}; behavior unchanged.")
