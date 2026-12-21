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

# Temporary trace: capture the first decoder positions around the forced prefix.
sample_anchor = """            nextToken = sampledToken

            Logging.debug("Predicted next tokenIndex:"""
sample_trace = """            nextToken = sampledToken

            if tokenIndex < 6 {
                let promptTrace = currentTokens.prefix(8).map { String($0) }.joined(separator: ",")
                print("[SUBFORGE_TRACE] sample index=\\(tokenIndex) promptCount=\\(initialPromptIndex) prefill=\\(isPrefill) lastPrefill=\\(isLastPrefillToken) firstToken=\\(isFirstToken) input=\\(decoderInputs.inputIds[0].intValue) predicted=\\(nextToken) end=\\(tokenizer.specialTokens.endToken) noSpeech=\\(noSpeechProb) logProb=\\(nextTokenLogProb) prompt=\\(promptTrace)")
            }

            Logging.debug("Predicted next tokenIndex:"""
if sample_anchor in source:
    source = source.replace(sample_anchor, sample_trace, 1)
else:
    raise SystemExit("Could not insert sample trace at expected TextDecoder anchor.")

completion_anchor = """                isFirstTokenLogProbTooLow

            // Found the next token, store it"""
completion_trace = """                isFirstTokenLogProbTooLow

            if tokenIndex < 6 {
                print("[SUBFORGE_TRACE] decision index=\\(tokenIndex) completed=\\(sampleResult.completed) segmentCompleted=\\(isSegmentCompleted) firstTokenTooLow=\\(isFirstTokenLogProbTooLow) prefill=\\(isPrefill) currentCount=\\(currentTokens.count)")
            }

            // Found the next token, store it"""
if completion_anchor in source:
    source = source.replace(completion_anchor, completion_trace, 1)
else:
    raise SystemExit("Could not insert completion trace at expected TextDecoder anchor.")

path.write_text(source, encoding="utf-8")
print(f"Applied forced-prefix EOT guard and decoder trace to {path}")
