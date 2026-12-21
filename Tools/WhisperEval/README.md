# 30-minute multilingual Whisper benchmark

This benchmark uses eSpeak NG to generate a deterministic 30-minute speech video with every language voice present on the macOS runner from the supported fixture set: English, Spanish, French, German, Italian, Hindi, Arabic, and Japanese. At least five languages must be available, including English. The generator records the actual installed voices and exact clip boundaries in multilingual-manifest.json.

The same multilingual translation task, language detection, word timestamps, and 30-second incremental audio loading used by SubForge are benchmarked with the quantized large-v3-v20240930_626MB model that is bundled for supported iPhones. This is deliberately different from the earlier five-minute medium research run: the old 97.15% medium result is not the accuracy of the shipped iOS model.

The report includes overall WER and a separate English-translation WER for every source language. It also checks that subtitle coverage reaches at least 90% of the full 30-minute audio, so a truncated tail cannot appear as a successful benchmark.

The voices are synthetic and somewhat robotic. Translation choices can differ while preserving meaning, so WER is a deterministic engineering comparison rather than a universal real-world accuracy score. A physical iPhone test with natural speakers, accents, overlapping speech, quiet audio, no internet, and long videos is still required.

To run locally on macOS with the dependencies installed:

\`\`\`sh
brew install ffmpeg espeak-ng
python3 generate_multilingual_fixture.py --output output --duration 1800
swift run -c release WhisperEval output/SubForge-30-Minute-Multilingual-Test.mp4 output/reference.txt output/evaluation calibration large-v3-v20240930_626MB
python3 analyze_multilingual_metrics.py --manifest output/multilingual-manifest.json --segments output/evaluation/incremental_translate_auto-segment-diagnostics.json --model-metrics output/evaluation/incremental_translate_auto-metrics.json --output output/evaluation/per-language-metrics.json
\`\`\`
