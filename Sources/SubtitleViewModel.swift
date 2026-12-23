import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WhisperKit

@MainActor
final class SubtitleViewModel: ObservableObject {
    @Published var videoName: String?
    @Published var status = ""
    @Published var progress: Double = 0
    @Published var isWorking = false
    @Published var srtText = ""
    @Published var liveTranscriptText = ""
    @Published var livePartialText = ""
    @Published var reachedAudioSeconds: Float = 0
    @Published var totalAudioSeconds: Float = 0
    @Published var estimatedRemainingSeconds: Double?
    @Published var errorMessage: String?

    private var liveCues: [SubtitleCue] = []
    private var transcriptionStartedAt: Date?
    private var task: Task<Void, Never>?
    // Prevent a cancelled, older task from changing the state of a newer import.
    private var processingGeneration = UUID()

    var canExport: Bool { !srtText.isEmpty && !isWorking }
    var outputFilename: String {
        (videoName.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "SubForge") + "-English"
    }

    func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else {
                status = "No video selected."
                return
            }
            videoName = url.lastPathComponent
            srtText = ""
            // Copy while the Files picker security scope is still active.
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let localVideo = try copyToTemporaryDirectory(url)
                beginProcessing(localVideo)
            } catch {
                errorMessage = "Could not import the selected video: \(error.localizedDescription)"
                status = "Import failed."
            }
        }
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !isWorking, let provider = providers.first else { return false }

        let candidates = provider.registeredTypeIdentifiers.filter { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .movie) || type.conforms(to: .video)
        }
        guard let typeIdentifier = candidates.first else {
            errorMessage = "This item is not a supported video. Try an MP4 or MOV file."
            return false
        }

        status = "Importing dropped video…"
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] url, error in
            guard let self else { return }
            guard let url else {
                Task { @MainActor in
                    self.errorMessage = error?.localizedDescription ?? "Could not read the dropped video."
                    self.status = "Import failed."
                }
                return
            }

            // The provider's temporary URL is valid only during this callback.
            // Copy it immediately before handing it to the asynchronous processor.
            do {
                let localVideo = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(url.pathExtension.isEmpty ? "mp4" : url.pathExtension)
                try FileManager.default.copyItem(at: url, to: localVideo)
                let droppedName = url.lastPathComponent
                Task { @MainActor in
                    self.videoName = droppedName
                    self.srtText = ""
                    self.beginProcessing(localVideo)
                }
            } catch {
                Task { @MainActor in
                    self.errorMessage = "Could not import the dropped video: \(error.localizedDescription)"
                    self.status = "Import failed."
                }
            }
        }
        return true
    }

    func cancel() {
        processingGeneration = UUID()
        task?.cancel()
        task = nil
        isWorking = false
        estimatedRemainingSeconds = nil
        transcriptionStartedAt = nil
        livePartialText = ""
        status = "Cancelled."
    }

    private func beginProcessing(_ localVideo: URL) {
        task?.cancel()
        let generation = UUID()
        processingGeneration = generation
        task = Task {
            isWorking = true
            progress = 0
            errorMessage = nil
            liveTranscriptText = ""
            livePartialText = ""
            reachedAudioSeconds = 0
            totalAudioSeconds = 0
            estimatedRemainingSeconds = nil
            transcriptionStartedAt = nil
            liveCues = []
            defer {
                try? FileManager.default.removeItem(at: localVideo)
                if processingGeneration == generation {
                    isWorking = false
                    task = nil
                }
            }

            do {
                status = "Preparing video…"
                try await validateVideoFile(at: localVideo)
                let sourceVideoAsset = AVURLAsset(url: localVideo)
                let sourceVideoDuration = try await sourceVideoAsset.load(.duration).seconds
                guard sourceVideoDuration.isFinite, sourceVideoDuration > 0 else {
                    throw NSError(domain: "SubForge", code: 8, userInfo: [NSLocalizedDescriptionKey: "The selected video has an invalid duration."])
                }
                try Task.checkCancellation()
                let audioURL = try await extractAudio(from: localVideo)
                defer { try? FileManager.default.removeItem(at: audioURL) }
                try Task.checkCancellation()

                status = "Preparing offline speech model…"
                progress = 0.08

                let modelDirectory = try modelStorageDirectory()
                let cachedModelPath = UserDefaults.standard.string(forKey: "SubForge.cachedWhisperModelPath")

                // Select from WhisperKit's device-specific offline support table before
                // loading weights. Older iPhones go straight to multilingual base instead
                // of trying to allocate a large Core ML model that they cannot support.
                let translationLargeModelID = "openai_whisper-large-v3_947MB"
                let deviceIdentifier = WhisperKit.deviceName()
                let supportedModels = WhisperKit.recommendedModels().supported
                let selectedVariant = WhisperModelCache.preferredVariant(
                    deviceIdentifier: deviceIdentifier,
                    supportedModels: supportedModels,
                    preferredModelID: translationLargeModelID,
                    preferredVariant: "large-v3_947MB",
                    fallbackVariant: "base"
                )
                let primaryModelFolder = offlineModelDirectory(
                    variant: selectedVariant,
                    cachedModelPath: cachedModelPath
                )
                let fallbackModelFolder = selectedVariant == "base"
                    ? nil
                    : offlineModelDirectory(variant: "base", cachedModelPath: cachedModelPath)
                guard let primaryModelFolder else {
                    throw NSError(
                        domain: "SubForge",
                        code: 10,
                        userInfo: [NSLocalizedDescriptionKey: "This offline build includes Large-v3 only. This iPhone is not listed as supporting that model, so it cannot run this device-specific IPA."]
                    )
                }

                // Use 4-bit multilingual large-v3 where the device support table allows it;
                // otherwise use the bundled multilingual base model. Never query a model hub.
                let computeOptions = ModelComputeOptions(
                    melCompute: .all,
                    audioEncoderCompute: .all,
                    textDecoderCompute: .all
                )
                let whisper: WhisperKit
                do {
                    whisper = try await WhisperKit(
                        downloadBase: modelDirectory,
                        modelFolder: primaryModelFolder.path,
                        tokenizerFolder: primaryModelFolder,
                        computeOptions: computeOptions,
                        download: false
                    )
                } catch {
                    if Task.isCancelled {
                        throw CancellationError()
                    }
                    guard let fallbackModelFolder else {
                        throw error
                    }
                    status = "Using compact offline model on this device…"
                    whisper = try await WhisperKit(
                        downloadBase: modelDirectory,
                        modelFolder: fallbackModelFolder.path,
                        tokenizerFolder: fallbackModelFolder,
                        computeOptions: computeOptions,
                        download: false
                    )
                }
                try Task.checkCancellation()

                // Preserve quieter speech boundaries without applying a second,
                // aggressive no-speech cutoff to valid low-volume speech.
                let usesLargeModel = whisper.modelVariant == .largev3
                if usesLargeModel {
                    whisper.voiceActivityDetector = EnergyVAD(energyThreshold: 0.005)
                }

                status = "Listening and writing the transcript…"
                progress = 0.15
                var options = DecodingOptions(
                    task: .translate,
                    temperatureFallbackCount: 5,
                    detectLanguage: true,
                    skipSpecialTokens: true,
                    suppressBlank: true,
                    compressionRatioThreshold: 2.4,
                    logProbThreshold: -1.0,
                    noSpeechThreshold: 0.6
                )
                if usesLargeModel {
                    options.chunkingStrategy = .vad
                }
                let audioAsset = AVURLAsset(url: audioURL)
                let audioDuration = try await audioAsset.load(.duration).seconds
                try Task.checkCancellation()
                guard audioDuration.isFinite, audioDuration > 0 else {
                    throw NSError(domain: "SubForge", code: 7, userInfo: [NSLocalizedDescriptionKey: "The extracted audio has an invalid duration."])
                }
                totalAudioSeconds = Float(audioDuration)
                // Base the 5-minute cutoff on the source video's duration, not
                // the extracted AAC duration: container padding can add a fraction
                // of a second and incorrectly route a 5-minute video to incremental mode.
                let inputOptions = AudioInputOptions(
                    audioLoadingMode: sourceVideoDuration <= 300
                        ? .fullFile
                        : .incremental(chunkDurationSeconds: 30, maxBufferedChunks: 4)
                )
                options.wordTimestamps = true

                // WhisperKit publishes completed, absolutely timed segments as each
                // decoding window finishes. Use those for a trustworthy audio position
                // and keep the latest confirmed lines visible during processing.
                whisper.segmentDiscoveryCallback = { [weak self] segments in
                    let discoveredCues = segments
                        .filter { SRTFormatter.segmentRejectionReason($0) == nil }
                        .flatMap { SRTFormatter.cues(from: $0) }

                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isWorking,
                              self.processingGeneration == generation else { return }
                        let newCues = SRTFormatter.normalize(
                            discoveredCues,
                            duration: Float(audioDuration)
                        )
                        self.liveCues.append(contentsOf: newCues)
                        self.liveCues.sort { $0.start < $1.start }
                        if self.liveCues.count > 18 {
                            self.liveCues.removeFirst(self.liveCues.count - 18)
                        }

                        let latestTime = newCues.map { $0.end }.max() ?? 0
                        self.reachedAudioSeconds = max(self.reachedAudioSeconds, latestTime)
                        self.liveTranscriptText = self.liveCues.map {
                            "\(SRTFormatter.timestamp($0.start))  \($0.text)"
                        }.joined(separator: "\n")
                        self.livePartialText = ""

                        let fraction = min(1.0, max(0.0, Double(self.reachedAudioSeconds) / audioDuration))
                        self.progress = max(self.progress, min(0.95, 0.15 + fraction * 0.80))

                        // Estimate remaining time from confirmed audio coverage. Keep it
                        // hidden until enough progress exists to avoid misleading early ETAs.
                        if let startedAt = self.transcriptionStartedAt {
                            let elapsed = Date().timeIntervalSince(startedAt)
                            let audioPosition = Double(self.reachedAudioSeconds)
                            if elapsed >= 10, audioPosition >= 10 {
                                let audioRate = audioPosition / elapsed
                                let remainingAudio = max(0, audioDuration - audioPosition)
                                if audioRate.isFinite, audioRate > 0.005 {
                                    let estimate = remainingAudio / audioRate
                                    if estimate.isFinite, estimate >= 0 {
                                        if let previous = self.estimatedRemainingSeconds {
                                            self.estimatedRemainingSeconds = previous * 0.65 + estimate * 0.35
                                        } else {
                                            self.estimatedRemainingSeconds = estimate
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                // Start the ETA clock after model loading and audio preparation so the
                // estimate reflects transcription speed rather than setup time.
                transcriptionStartedAt = Date()
                let results = try await whisper.transcribe(
                    audioPath: audioURL.path,
                    audioInputOptions: inputOptions,
                    decodeOptions: options,
                    callback: { [weak self] update in
                        // Stop WhisperKit's decode loop as soon as this task is cancelled.
                        guard !Task.isCancelled, self != nil else { return false }

                        // WhisperKit updates this text token by token. Replace the
                        // current draft instead of appending it, so revised tokens
                        // never leave an older word stuck on screen.
                        let partialText = SRTFormatter.cleanText(update.text)
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.isWorking,
                                  self.processingGeneration == generation else { return }
                            self.livePartialText = partialText
                            self.status = "Listening and writing…"
                        }
                        return true
                    }
                )

                try Task.checkCancellation()
                // Persist the resolved local model folder only after a still-current task used it.
                if let modelFolder = whisper.modelFolder {
                    UserDefaults.standard.set(modelFolder.path, forKey: "SubForge.cachedWhisperModelPath")
                }

                // Keep quiet but valid speech: WhisperKit already applies its decoding/VAD
                // decisions. A second aggressive 0.80 no-speech cutoff can discard real
                // low-volume speech and make a long transcript appear to stop early.
                var rawCues: [SubtitleCue] = []
                var rejectedAsNoSpeech = 0
                var rejectedAsRepetition = 0
                var rejectedAsEmpty = 0
                var returnedSegmentCount = 0
                for result in results {
                    for segment in result.segments {
                        returnedSegmentCount += 1
                        if let reason = SRTFormatter.segmentRejectionReason(segment) {
                            switch reason {
                            case "noSpeech": rejectedAsNoSpeech += 1
                            case "repetition": rejectedAsRepetition += 1
                            default: rejectedAsEmpty += 1
                            }
                            continue
                        }
                        rawCues.append(contentsOf: SRTFormatter.cues(from: segment))
                    }
                }
                let cues = SRTFormatter.normalize(rawCues, duration: Float(audioDuration))

                guard !cues.isEmpty else {
                    throw NSError(domain: "SubForge", code: 2, userInfo: [NSLocalizedDescriptionKey: "No speech was detected in this video."])
                }

                srtText = SRTFormatter.make(entries: cues)
                liveCues = Array(cues.suffix(18))
                let lastSubtitleTime = cues.map(\.end).max() ?? 0
                // This label represents the last confirmed subtitle, not file completion.
                // Do not move it to the end of the audio when Whisper left a gap.
                reachedAudioSeconds = lastSubtitleTime
                liveTranscriptText = cues.suffix(18).map {
                    "\(SRTFormatter.timestamp($0.start))  \($0.text)"
                }.joined(separator: "\n")
                livePartialText = ""
                estimatedRemainingSeconds = nil
                transcriptionStartedAt = nil
                let subtitleCoverage = SRTFormatter.timestamp(lastSubtitleTime)
                let audioLength = SRTFormatter.timestamp(Float(audioDuration))
                let videoLength = SRTFormatter.timestamp(Float(sourceVideoDuration))
                progress = 1
                let rejectedTotal = rejectedAsNoSpeech + rejectedAsRepetition + rejectedAsEmpty
                status = "Ready — \(cues.count) timed subtitle lines; subtitles reach \(subtitleCoverage). Audio: \(audioLength); video: \(videoLength). (\(returnedSegmentCount) model segments; \(rejectedTotal) filtered: \(rejectedAsNoSpeech) low-confidence silence, \(rejectedAsRepetition) repetitive, \(rejectedAsEmpty) empty.)"
            } catch is CancellationError {
                guard processingGeneration == generation else { return }
                estimatedRemainingSeconds = nil
                transcriptionStartedAt = nil
                livePartialText = ""
                status = "Cancelled."
            } catch {
                guard processingGeneration == generation else { return }
                estimatedRemainingSeconds = nil
                transcriptionStartedAt = nil
                errorMessage = error.localizedDescription
                status = "Processing failed."
            }
        }
    }

    private func offlineModelDirectory(variant: String, cachedModelPath: String?) -> URL? {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("openai_whisper-" + variant, isDirectory: true)
        if FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }

        guard let cachedPath = WhisperModelCache.path(matching: cachedModelPath, variant: variant) else {
            return nil
        }
        let cached = URL(fileURLWithPath: cachedPath, isDirectory: true)
        return FileManager.default.fileExists(atPath: cached.path) ? cached : nil
    }

    private func modelStorageDirectory() throws -> URL {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = applicationSupport.appendingPathComponent("SubForge/WhisperKit", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func validateVideoFile(at url: URL) async throws {
        let asset = AVURLAsset(url: url)
        do {
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else {
                throw NSError(
                    domain: "SubForge",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "The selected file does not contain a video track. Choose an MP4 or MOV video."]
                )
            }
        } catch let error as NSError where error.domain == "SubForge" {
            throw error
        } catch {
            throw NSError(
                domain: "SubForge",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "This video format could not be opened. Try an MP4 or MOV file. Details: \(error.localizedDescription)"]
            )
        }
    }

    private func copyToTemporaryDirectory(_ source: URL) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension.isEmpty ? "mp4" : source.pathExtension)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func extractAudio(from videoURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "SubForge", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create audio export session."])
        }
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        var keepOutput = false
        defer {
            if !keepOutput {
                try? FileManager.default.removeItem(at: output)
            }
        }

        session.outputURL = output
        session.outputFileType = .m4a
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        if session.status != .completed {
            throw session.error ?? NSError(domain: "SubForge", code: 4, userInfo: [NSLocalizedDescriptionKey: "Audio extraction failed."])
        }
        keepOutput = true
        return output
    }
}
