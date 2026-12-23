# SubForge-iOS

SubForge is an offline-first iPhone app that creates English SRT subtitles from English-language videos.

## What it does

1. Select a video using the iOS Files picker.
2. Extract its audio locally with AVFoundation.
3. Load the English-only Distil-Large-v3 WhisperKit model bundled inside the offline IPA.
4. Transcribe English speech directly on-device (no language detection or translation pass).
5. Export timestamped subtitle segments as an SRT file.

No video or audio is uploaded. The device-specific offline IPA bundles only `distil-whisper_distil-large-v3_594MB`, an English-only model intended for iPhone families listed as supporting it (including the iPhone16 family). It needs no first-launch download. This build is for English speech only; other spoken languages are out of scope.

## Long videos

Audio is read incrementally in bounded-memory chunks to reduce peak memory use on long videos. This package requires an iPhone whose WhisperKit support table includes the bundled Distil-Large-v3 model. Processing time and the practical maximum duration depend on the iPhone model, free storage, and available memory.

## Build

The project is generated with XcodeGen and uses Swift Package Manager.

    brew install xcodegen
    xcodegen generate
    xcodebuild -resolvePackageDependencies -project SubForge.xcodeproj -scheme SubForge
    xcodebuild -project SubForge.xcodeproj -scheme SubForge -sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO build

GitHub Actions builds the iOS app, runs the SRT formatter tests, and packages an unsigned IPA artifact. The IPA still needs signing through a sideloading workflow before installation.

## Dependencies and licenses

- WhisperKit — MIT (https://github.com/argmaxinc/argmax-oss-swift)
- SubForge — MIT


## Verbatim English words
The app does not maintain a profanity or blocked-word list. It does not suppress ordinary vocabulary tokens; the formatter only removes Whisper control tokens, empty output, and likely silence/repetition artifacts. The underlying speech model can still mishear or omit words, so transcription should be checked against the audio.
