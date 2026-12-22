# Multilingual Whisper benchmark (quick CI and optional long stress run)

The ultra-quick CI smoke profile uses eSpeak NG to generate one sentence for every available voice from the supported set: English, Spanish, French, German, Italian, Hindi, Arabic, and Japanese. Hindi punctuation is recognized when splitting the sample, so every language receives the same sentence count. At least five languages must be available, including English. It records actual installed voices and exact clip boundaries in multilingual-manifest.json. The generator also retains its optional 30-minute stress profile.

The same multilingual translation task, language detection, word timestamps, and 30-second incremental audio loading used by SubForge are benchmarked with the non-Turbo multilingual large-v3_947MB QLoRA model bundled for supported iPhones. This is a compressed full Large-v3 variant, not the v20240930 Turbo model. Turbo is faster but is not trained for translation, so it is unsuitable for this app's English-translation goal. The older 97.15% medium research result is not the accuracy of the shipped iOS model.

The report includes a per-language word-match signal for the very short smoke sample; because it uses one sentence per language, it is a translation/detection smoke check, not a stable accuracy benchmark. It checks that subtitle coverage reaches at least 90% of the entire generated test clip, including its final spoken passage, so an early cutoff is not scored as a pass.

The ultra-quick all-language smoke test runs when the app source, evaluator, or this workflow changes on the candidate branch and shares the cached non-Turbo model weights. The full 30-minute stress profile remains available manually. Run the 30-minute profile manually when a long-duration stress test is specifically needed; it is intentionally not part of every push because the Large-v3 inference pass is very expensive.

The voices are synthetic and somewhat robotic. Translation choices can differ while preserving meaning, so WER is a deterministic engineering comparison rather than a universal real-world accuracy score. A physical iPhone test with natural speakers, accents, overlapping speech, quiet audio, no internet, and long videos is still required.

To run locally on macOS with the dependencies installed:

\`\`\`sh
brew install ffmpeg espeak-ng
python3 generate_multilingual_fixture.py --output output --duration 1800  # optional full stress fixture
# For the shorter CI profile, use: --output output --quick
swift run -c release WhisperEval output/SubForge-30-Minute-Multilingual-Test.mp4 output/reference.txt output/evaluation calibration large-v3_947MB
python3 analyze_multilingual_metrics.py --manifest output/multilingual-manifest.json --segments output/evaluation/incremental_translate_auto-segment-diagnostics.json --model-metrics output/evaluation/incremental_translate_auto-metrics.json --output output/evaluation/per-language-metrics.json
\`\`\`


### Current independent-language smoke profile
The automatic multilingual smoke test uses two sentences per available language in separate WAV files. It creates a fresh WhisperKit instance for each file, mirrors the app's short-video full-file + Large-v3 VAD path, trims leading/trailing synthetic silence, validates subtitle timestamps against each clip duration, and reports model-load and transcription time separately. Its results are synthetic-voice diagnostics only; real speaker and on-device iPhone tests are still required.
