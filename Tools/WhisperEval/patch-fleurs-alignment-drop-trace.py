#!/usr/bin/env python3
"""Log when WhisperKit removes decoded text via its alignment-based silence check."""
from pathlib import Path

candidates = list(Path(".build/checkouts").glob("**/Sources/WhisperKit/Core/TextDecoder.swift"))
if len(candidates) != 1:
    raise SystemExit(f"Expected one WhisperKit TextDecoder.swift, found {len(candidates)}.")
path = candidates[0]
path.chmod(path.stat().st_mode | 0o200)
source = path.read_text(encoding="utf-8")
anchor = 'Logging.debug("Dropping hallucinated text: \\(tokenizer.decode(tokens: textIndices.map { currentTokens[$0] }))")'
trace = '''print("[FLEURS_ALIGNMENT_DROP] noSpeechProb=\\(noSpeechProb) firstTextLogProb=\\(logProbs[firstTextIndex]) text=\\(tokenizer.decode(tokens: textIndices.map { currentTokens[$0] }))")
                Logging.debug("Dropping hallucinated text: \\(tokenizer.decode(tokens: textIndices.map { currentTokens[$0] }))")'''
if "[FLEURS_ALIGNMENT_DROP]" in source:
    print(f"Alignment-drop trace already present: {path}")
elif anchor in source:
    source = source.replace(anchor, trace, 1)
else:
    raise SystemExit("Expected WhisperKit alignment text deletion point not found.")
path.write_text(source, encoding="utf-8")
print(f"Instrumented alignment-based text deletion in {path}")
