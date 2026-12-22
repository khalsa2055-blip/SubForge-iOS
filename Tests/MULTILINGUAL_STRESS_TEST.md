# Multilingual and long-audio stress test

The automated SRT formatter suite includes a 30-minute timeline case with 1,200 timed cues. It verifies that all entries remain inside the media duration, preserve order, and do not overlap after normalization.

The GitHub Actions workflow "Whisper 30-Minute Multilingual Accuracy Benchmark" generates a full 30-minute MP4 and ground-truth transcript. It uses the available eSpeak NG voices for English, Spanish, French, German, Italian, Hindi, Arabic, and Japanese (at least five languages, including English, are required). The manifest records the exact source-language intervals and reference translation for each interval.

The test cycles through normal, faster, slower, quieter, and band-limited synthetic speech. It benchmarks the same non-Turbo Large-v3 model included in the iOS IPA (the Turbo v20240930 model is excluded because it is not trained for translation), uses 30-second incremental audio loading, and reports:
- Overall English-translation word error rate and word match.
- A separate word match for each source language.
- Detected languages and the end time of the final recognized subtitle.
- Subtitle coverage across the complete 30-minute file.

The synthetic voices are not a substitute for natural human recordings. This test checks multilingual routing, long-file continuity, timestamps, and dropped-tail regressions; actual accuracy on a physical iPhone still needs a separate test.

The downloadable video, WAV, reference transcript, manifest, and evaluation output are uploaded as the subforge-30-minute-multilingual-benchmark workflow artifact.
