# SubForge-iOS

SubForge is an offline-first iPhone app that creates English SRT subtitles from video files.

## What it does

1. Select a video using the iOS Files picker.
2. Extract its audio locally with AVFoundation.
3. Download a WhisperKit speech model on first use.
4. Detect the spoken language and translate speech into English on-device.
5. Export timestamped subtitle segments as an SRT file.

No video or audio is uploaded. The first model download needs internet access; after the model is stored locally, transcription can run offline.

## Long videos

Audio is read incrementally in bounded-memory chunks to reduce peak memory use on long videos. Processing time and the practical maximum duration depend on the iPhone model, free storage, and available memory.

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
