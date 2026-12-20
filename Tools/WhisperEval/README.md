# Ground-truth speech recognition test

This isolated macOS test generates an English speech recording from the checked-in reference transcript and runs the same WhisperKit small model, translate task, language detection, word timestamps, and incremental thirty-second audio loading used by SubForge.

The report computes word error rate from substitutions, deletions, and insertions after case and punctuation normalization. Word match is reported as max(0, 1 minus WER) times one hundred. The workflow uploads the MP4, WAV, exact reference text, recognized text, and metrics.

This is a reproducible synthetic-voice benchmark for the recognition engine and long-file pipeline. It does not replace testing the UI or measuring performance on a physical iPhone, and results should not be generalized to every accent or noisy human recording.
