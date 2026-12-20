# Multilingual and long-audio stress test

The app's automated SRT formatter tests include a 30-minute timeline case with 1,200 timed cues. It checks that all entries remain inside the media duration, preserve order, and do not overlap after normalization.

A separate local test asset was generated for device-level recognition checks:

- Video: `SubForge-30min-Multilingual-Test.mp4`
- Audio: `SubForge-30min-Multilingual-Test.wav`
- Companion manifest: `SubForge-30min-Test-Manifest.txt`

The synthetic audio alternates English, Spanish, French, German, Italian, and Hindi. It includes clean, fast, slow, quiet, muffled, clipped, overlapping, and lightly noisy speech. Because the voices are synthetic, this is a deterministic pipeline and robustness test—not a substitute for evaluating natural human speech.

For device validation, import the MP4 into SubForge, let the full 30 minutes finish, then inspect:
- Whether the final subtitle timeline reaches the end of the audio.
- Whether language changes are recognized and translated to English.
- Whether progress and the approximate remaining-time estimate continue updating.
- Whether the blue draft remains visible without forcing rapid scrolling.
