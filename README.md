# SubForge-iOS

SubForge is an offline-first iPhone app that creates English SRT subtitles from video files.

## What it does

1. Select a video using the iOS Files picker.
2. Extract its audio locally with AVFoundation.
3. Load a multilingual WhisperKit model bundled inside the offline IPA.
4. Detect the spoken language and translate speech into English on-device.
5. Export timestamped subtitle segments as an SRT file.

No video or audio is uploaded. The device-specific offline IPA bundles the non-Turbo multilingual Large-v3 model only. It is intended for iPhone families for which WhisperKit lists this model as supported (including the iPhone16 family); the Base fallback is intentionally omitted to reduce the install size. Model loading and transcription stay on the iPhone and need no first-launch download. Unsupported or unrecognized devices cannot use this build.

## Long videos

Audio is read incrementally in bounded-memory chunks to reduce peak memory use on long videos. This package requires an iPhone whose WhisperKit support table includes the bundled Large-v3 model. Processing time and the practical maximum duration depend on the iPhone model, free storage, and available memory.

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
