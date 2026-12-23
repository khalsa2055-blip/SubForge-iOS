import AVFoundation
import Darwin
import Foundation
import WhisperKit

func diagnostic(_ message: String) {
    fputs(message + "\n", stdout)
    fflush(stdout)
}

struct ModeMetrics: Codable {
    let mode: String
    let model: String
    let task: String
    let loadingMode: String
    let resultCount: Int
    let segmentCount: Int
    let acceptedSegmentCount: Int
    let lastSegmentEndSeconds: Double
    let subtitleCoveragePercent: Double
    let detectedLanguages: [String]
    let referenceWords: Int
    let recognizedWords: Int
    let rawRecognizedWords: Int
    let rawSubstitutions: Int
    let rawDeletions: Int
    let rawInsertions: Int
    let rawWordErrorRatePercent: Double
    let rawWordMatchPercent: Double
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let wordErrorRatePercent: Double
    let wordMatchPercent: Double
    let transcriptionSeconds: Double
    let realTimeFactor: Double
    let rejectedNoSpeechSegments: Int
    let rejectedRepetitionSegments: Int
    let rejectedEmptySegments: Int
}

struct SegmentDiagnostic: Codable {
    let start: Double
    let end: Double
    let noSpeechProbability: Double
    let averageLogProbability: Double
    let compressionRatio: Double
    let text: String
    let accepted: Bool
    let rejectionReason: String?
}

struct EditCounts {
    var substitutions = 0
    var deletions = 0
    var insertions = 0
}

// Keep this filter aligned with Sources/SRTDocument.swift so benchmark and app score the same text.
func segmentRejectionReason(_ segment: TranscriptionSegment) -> String? {
    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "empty" }
    let words = text.lowercased().split { character in
        !(character.isLetter || character.isNumber || character == "'")
    }.map(String.init)

    // Classify punctuation-only loops before empty text, matching the app filter.
    let nonWhitespaceCount = text.filter { !$0.isWhitespace }.count
    let wordCharacterCount = words.reduce(0) { $0 + $1.count }
    if nonWhitespaceCount >= 20,
       Double(wordCharacterCount) / Double(nonWhitespaceCount) < 0.45 {
        return "repetition"
    }
    guard !words.isEmpty else { return "empty" }

    if words.count >= 10 {
        let frequencies = words.reduce(into: [String: Int]()) { counts, word in
            counts[word, default: 0] += 1
        }
        let uniqueRatio = Double(frequencies.count) / Double(words.count)
        let mostRepeatedRatio = Double(frequencies.values.max() ?? 0) / Double(words.count)
        if uniqueRatio < 0.45 || mostRepeatedRatio >= 0.40 {
            return "repetition"
        }
    }

    if segment.noSpeechProb > 0.6 && segment.avgLogprob < -1.0 {
        return "noSpeech"
    }
    return nil
}

func normalizeTokens(_ text: String) -> [String] {
    let folded = text.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX")
    )
    let regex = try! NSRegularExpression(pattern: "[^a-z0-9']+")
    let range = NSRange(folded.startIndex..<folded.endIndex, in: folded)
    let normalized = regex.stringByReplacingMatches(in: folded, range: range, withTemplate: " ")
    return normalized.split(whereSeparator: \.isWhitespace).map(String.init)
}

func extractAppCompatibleAudio(from videoURL: URL, into outputDirectory: URL) async throws -> URL {
    let asset = AVURLAsset(url: videoURL)
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
        throw NSError(domain: "WhisperEval", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Could not create the same M4A export session used by SubForge."
        ])
    }

    let outputURL = outputDirectory.appendingPathComponent("app-compatible-extracted-audio.m4a")
    session.outputURL = outputURL
    session.outputFileType = .m4a
    await withCheckedContinuation { continuation in
        session.exportAsynchronously {
            continuation.resume()
        }
    }
    guard session.status == .completed else {
        throw session.error ?? NSError(domain: "WhisperEval", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "AVFoundation could not extract audio from the test video."
        ])
    }
    return outputURL
}

func editCounts(reference: [String], hypothesis: [String]) -> EditCounts {
    let rowCount = reference.count + 1
    let columnCount = hypothesis.count + 1
    var distance = Array(repeating: Array(repeating: 0, count: columnCount), count: rowCount)
    var operation = Array(repeating: Array(repeating: UInt8(0), count: columnCount), count: rowCount)

    for i in 1..<rowCount { distance[i][0] = i; operation[i][0] = 2 }
    for j in 1..<columnCount { distance[0][j] = j; operation[0][j] = 3 }

    if !reference.isEmpty && !hypothesis.isEmpty {
        for i in 1..<rowCount {
            for j in 1..<columnCount {
                if reference[i - 1] == hypothesis[j - 1] {
                    distance[i][j] = distance[i - 1][j - 1]
                } else {
                    let substitution = distance[i - 1][j - 1] + 1
                    let deletion = distance[i - 1][j] + 1
                    let insertion = distance[i][j - 1] + 1
                    let best = min(substitution, deletion, insertion)
                    distance[i][j] = best
                    operation[i][j] = best == substitution ? 1 : (best == deletion ? 2 : 3)
                }
            }
        }
    }

    var counts = EditCounts()
    var i = reference.count
    var j = hypothesis.count
    while i > 0 || j > 0 {
        switch operation[i][j] {
        case 0: i -= 1; j -= 1
        case 1: counts.substitutions += 1; i -= 1; j -= 1
        case 2: counts.deletions += 1; i -= 1
        case 3: counts.insertions += 1; j -= 1
        default:
            if i > 0 { counts.deletions += 1; i -= 1 }
            else if j > 0 { counts.insertions += 1; j -= 1 }
        }
    }
    return counts
}


struct MultilingualFixtureManifest: Decodable {
    struct Language: Decodable {
        let code: String
        let name: String
    }
    struct Clip: Decodable {
        let language: String
        let language_name: String
        let audio_file: String
        let english_reference: String
    }
    let languages: [Language]
    let segments: [Clip]
}

struct LanguageSmokeMetric: Codable {
    let mode: String
    let sourceLanguage: String
    let languageName: String
    let detectedLanguages: [String]
    let detectedSourceLanguage: Bool
    let audioDurationSeconds: Double
    let lastSegmentEndSeconds: Double
    let rawLastSegmentEndSeconds: Double
    let timestampOutOfRangeSegments: Int
    let subtitleCoveragePercent: Double
    let referenceWords: Int
    let recognizedWords: Int
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let wordErrorRatePercent: Double
    let wordMatchPercent: Double
    let segmentCount: Int
    let acceptedSegmentCount: Int
    let modelLoadSeconds: Double
    let transcriptionSeconds: Double
    let totalProcessingSeconds: Double
    let realTimeFactor: Double
}

struct MultilingualOverallMetric: Codable {
    let referenceWords: Int
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let wordErrorRatePercent: Double
    let wordMatchPercent: Double
}

struct MultilingualSmokeReport: Codable {
    let model: String
    let task: String
    let languageCount: Int
    let evaluationPasses: Int
    let totalAudioDurationSeconds: Double
    let totalModelLoadSeconds: Double
    let autoTranscriptionSeconds: Double
    let pinnedTranscriptionSeconds: Double
    let totalTranscriptionSeconds: Double
    let totalProcessingSeconds: Double
    let aggregateRealTimeFactor: Double
    let overall: MultilingualOverallMetric
    let pinnedOverall: MultilingualOverallMetric
    let languages: [LanguageSmokeMetric]
}

func overallMetric(for rows: [LanguageSmokeMetric]) -> MultilingualOverallMetric {
    let referenceWords = rows.reduce(0) { $0 + $1.referenceWords }
    let substitutions = rows.reduce(0) { $0 + $1.substitutions }
    let deletions = rows.reduce(0) { $0 + $1.deletions }
    let insertions = rows.reduce(0) { $0 + $1.insertions }
    let errors = substitutions + deletions + insertions
    let wordErrorRate = 100.0 * Double(errors) / Double(max(1, referenceWords))
    return MultilingualOverallMetric(
        referenceWords: referenceWords,
        substitutions: substitutions,
        deletions: deletions,
        insertions: insertions,
        wordErrorRatePercent: wordErrorRate,
        wordMatchPercent: max(0.0, 100.0 - wordErrorRate)
    )
}

func runMultilingualAuto(
    manifestURL: URL,
    outputDirectory: URL,
    modelCacheDirectory: URL,
    computeOptions: ModelComputeOptions,
    requestedModel: String
) async throws {
    let manifestData = try Data(contentsOf: manifestURL)
    let manifest = try JSONDecoder().decode(MultilingualFixtureManifest.self, from: manifestData)
    let environment = ProcessInfo.processInfo.environment
    let requestedLanguages = Set((environment["SUBFORGE_EVAL_LANGUAGES"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .filter { !$0.isEmpty })
    let selectedClips = manifest.segments.filter {
        requestedLanguages.isEmpty || requestedLanguages.contains($0.language.lowercased())
    }
    let selectedModes = (environment["SUBFORGE_EVAL_MODES"] ?? "auto,pinned")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .filter { $0 == "auto" || $0 == "pinned" }
    let fallbackCount = min(5, max(0, Int(environment["SUBFORGE_EVAL_TEMPERATURE_FALLBACK_COUNT"] ?? "") ?? 5))
    guard !selectedClips.isEmpty, !selectedModes.isEmpty else {
        throw NSError(domain: "WhisperEval", code: 11, userInfo: [
            NSLocalizedDescriptionKey: "No selected language clips or evaluation modes were provided."
        ])
    }

    diagnostic("EVALUATION LANGUAGES: " + selectedClips.map(\.language).joined(separator: ", "))
    diagnostic("EVALUATION MODES: " + selectedModes.joined(separator: ", "))
    diagnostic("TEMPERATURE FALLBACK COUNT: \(fallbackCount)")

    var languageMetrics: [LanguageSmokeMetric] = []
    var totalAudioDuration = 0.0
    var totalModelLoad = 0.0
    var autoTranscription = 0.0
    var pinnedTranscription = 0.0
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    #if arch(arm64)
    diagnostic("BENCHMARK ARCHITECTURE: arm64")
    #elseif arch(x86_64)
    diagnostic("BENCHMARK ARCHITECTURE: x86_64")
    #else
    diagnostic("BENCHMARK ARCHITECTURE: unknown")
    #endif
    diagnostic("MODEL CACHE DIRECTORY: \(modelCacheDirectory.path)")
    diagnostic("MODEL CACHE EXISTS: \(FileManager.default.fileExists(atPath: modelCacheDirectory.path))")

    for clip in selectedClips {
        // Keep one loaded engine for the two A/B passes on this clip, then release it
        // before moving to the next independent source language.
        diagnostic("MODEL INIT START: \(clip.language)")
        let modelLoadStartedAt = Date()
        let clipWhisper = try await WhisperKit(
            model: requestedModel,
            downloadBase: modelCacheDirectory,
            tokenizerFolder: modelCacheDirectory,
            computeOptions: computeOptions
        )
        diagnostic("MODEL INIT COMPLETE: \(clip.language)")
        diagnostic("MODEL LOAD START: \(clip.language)")
        try await clipWhisper.loadModels()
        diagnostic("MODEL LOAD COMPLETE: \(clip.language)")
        let modelLoadSeconds = Date().timeIntervalSince(modelLoadStartedAt)
        totalModelLoad += modelLoadSeconds

        let usesLargeModel = clipWhisper.modelVariant == .largev3
        if usesLargeModel {
            clipWhisper.voiceActivityDetector = EnergyVAD(energyThreshold: 0.005)
        }

        let audioURL = manifestURL.deletingLastPathComponent().appendingPathComponent(clip.audio_file)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw NSError(domain: "WhisperEval", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "Missing audio fixture for \(clip.language): \(clip.audio_file)"
            ])
        }

        let asset = AVURLAsset(url: audioURL)
        let audioDuration = try await asset.load(.duration).seconds
        guard audioDuration.isFinite, audioDuration > 0 else {
            throw NSError(domain: "WhisperEval", code: 13, userInfo: [
                NSLocalizedDescriptionKey: "Invalid audio duration for \(clip.language)."
            ])
        }
        totalAudioDuration += audioDuration
        let expectedCode = clip.language == "jp" ? "ja" : clip.language

        for mode in selectedModes {
            let isPinned = mode == "pinned"
            let modeLabel = isPinned ? "PINNED" : "AUTO"
            diagnostic("TRANSCRIPTION START \(modeLabel): \(clip.language)")
            var options = DecodingOptions(
                task: .translate,
                language: isPinned ? expectedCode : nil,
                temperatureFallbackCount: fallbackCount,
                detectLanguage: !isPinned,
                skipSpecialTokens: true,
                suppressBlank: true,
                compressionRatioThreshold: 2.4,
                logProbThreshold: -1.0,
                noSpeechThreshold: 0.6
            )
            options.wordTimestamps = true
            if usesLargeModel {
                options.chunkingStrategy = .vad
            }

            let startedAt = Date()
            let results = try await clipWhisper.transcribe(
                audioPath: audioURL.path,
                audioInputOptions: AudioInputOptions(audioLoadingMode: .fullFile),
                decodeOptions: options
            )
            let elapsed = Date().timeIntervalSince(startedAt)
            if isPinned {
                pinnedTranscription += elapsed
            } else {
                autoTranscription += elapsed
            }
            diagnostic("TRANSCRIPTION COMPLETE \(modeLabel): \(clip.language) in \(String(format: "%.2f", elapsed)) seconds")

            let orderedSegments = results.flatMap { $0.segments }.sorted { $0.start < $1.start }
            let segmentDiagnostics = orderedSegments.map { segment -> SegmentDiagnostic in
                let reason = segmentRejectionReason(segment)
                return SegmentDiagnostic(
                    start: Double(segment.start),
                    end: Double(segment.end),
                    noSpeechProbability: Double(segment.noSpeechProb),
                    averageLogProbability: Double(segment.avgLogprob),
                    compressionRatio: Double(segment.compressionRatio),
                    text: segment.text,
                    accepted: reason == nil,
                    rejectionReason: reason
                )
            }
            let acceptedSegments = orderedSegments.filter { segmentRejectionReason($0) == nil }
            let hypothesis = acceptedSegments.map(\.text).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let referenceWords = normalizeTokens(clip.english_reference)
            let hypothesisWords = normalizeTokens(hypothesis)
            let counts = editCounts(reference: referenceWords, hypothesis: hypothesisWords)
            let errors = counts.substitutions + counts.deletions + counts.insertions
            let wordErrorRate = 100.0 * Double(errors) / Double(max(1, referenceWords.count))
            let totalProcessingSeconds = modelLoadSeconds + elapsed
            let rawLastEnd = orderedSegments.map { Double($0.end) }.max() ?? 0
            let inRangeSegments = orderedSegments.filter {
                Double($0.start) >= -0.25 &&
                Double($0.start) < audioDuration + 0.25 &&
                Double($0.end) <= audioDuration + 0.25
            }
            let outOfRangeSegmentCount = orderedSegments.count - inRangeSegments.count
            let lastEnd = inRangeSegments.map { min(Double($0.end), audioDuration) }.max() ?? 0
            let coverage = min(100.0, max(0.0, lastEnd / audioDuration * 100.0))
            let detected = Array(Set(results.map(\.language))).sorted()
            let detectedSource = detected.contains(expectedCode)

            let metric = LanguageSmokeMetric(
                mode: mode,
                sourceLanguage: clip.language,
                languageName: clip.language_name,
                detectedLanguages: detected,
                detectedSourceLanguage: detectedSource,
                audioDurationSeconds: audioDuration,
                lastSegmentEndSeconds: lastEnd,
                rawLastSegmentEndSeconds: rawLastEnd,
                timestampOutOfRangeSegments: outOfRangeSegmentCount,
                subtitleCoveragePercent: coverage,
                referenceWords: referenceWords.count,
                recognizedWords: hypothesisWords.count,
                substitutions: counts.substitutions,
                deletions: counts.deletions,
                insertions: counts.insertions,
                wordErrorRatePercent: wordErrorRate,
                wordMatchPercent: max(0.0, 100.0 - wordErrorRate),
                segmentCount: orderedSegments.count,
                acceptedSegmentCount: acceptedSegments.count,
                modelLoadSeconds: modelLoadSeconds,
                transcriptionSeconds: elapsed,
                totalProcessingSeconds: totalProcessingSeconds,
                realTimeFactor: totalProcessingSeconds / max(audioDuration, 0.001)
            )
            languageMetrics.append(metric)

            let safeCode = clip.language.filter { $0.isLetter || $0.isNumber }
            try hypothesis.write(
                to: outputDirectory.appendingPathComponent("\(mode)-\(safeCode)-hypothesis.txt"),
                atomically: true,
                encoding: .utf8
            )
            try encoder.encode(segmentDiagnostics).write(
                to: outputDirectory.appendingPathComponent("\(mode)-\(safeCode)-segments.json"),
                options: .atomic
            )

            diagnostic("DETECTED \(modeLabel) \(clip.language): \(detected.joined(separator: ", "))")
            diagnostic("DETECTED SOURCE LANGUAGE \(modeLabel) \(clip.language): \(detectedSource ? "yes" : "no")")
            diagnostic("OUT-OF-RANGE TIMESTAMP SEGMENTS \(modeLabel) \(clip.language): \(outOfRangeSegmentCount)")
            diagnostic(String(format: "RAW LAST SEGMENT END \(modeLabel) \(clip.language): %.2f seconds", rawLastEnd))
            diagnostic(String(format: "COVERAGE \(modeLabel) \(clip.language): %.2f%%", coverage))
            diagnostic(String(format: "WORD MATCH \(modeLabel) \(clip.language): %.2f%%", metric.wordMatchPercent))
            diagnostic(String(format: "TRANSCRIPTION TIME \(modeLabel) \(clip.language): %.2f seconds", elapsed))
        }

        // Release Core ML components before loading the next unrelated language.
        await clipWhisper.unloadModels()
        diagnostic("MODEL UNLOAD COMPLETE: \(clip.language)")
    }

    let autoMetrics = languageMetrics.filter { $0.mode == "auto" }
    let pinnedMetrics = languageMetrics.filter { $0.mode == "pinned" }
    let autoOverall = overallMetric(for: autoMetrics)
    let pinnedOverall = overallMetric(for: pinnedMetrics)
    let totalTranscription = autoTranscription + pinnedTranscription
    let totalProcessing = totalModelLoad + totalTranscription
    let report = MultilingualSmokeReport(
        model: requestedModel,
        task: "translate",
        languageCount: selectedClips.count,
        evaluationPasses: selectedModes.count,
        totalAudioDurationSeconds: totalAudioDuration,
        totalModelLoadSeconds: totalModelLoad,
        autoTranscriptionSeconds: autoTranscription,
        pinnedTranscriptionSeconds: pinnedTranscription,
        totalTranscriptionSeconds: totalTranscription,
        totalProcessingSeconds: totalProcessing,
        aggregateRealTimeFactor: totalProcessing / max(totalAudioDuration * Double(selectedModes.count), 0.001),
        overall: autoOverall,
        pinnedOverall: pinnedOverall,
        languages: languageMetrics
    )
    try encoder.encode(report).write(
        to: outputDirectory.appendingPathComponent("per-language-metrics.json"),
        options: .atomic
    )
    diagnostic("MULTILINGUAL AUTO VS PINNED COMPLETE")
    diagnostic("LANGUAGE CLIPS: \(selectedClips.count)")
    diagnostic(String(format: "AUTO OVERALL WORD MATCH: %.2f%%", autoOverall.wordMatchPercent))
    diagnostic(String(format: "PINNED OVERALL WORD MATCH: %.2f%%", pinnedOverall.wordMatchPercent))
    diagnostic(String(format: "TOTAL MODEL LOAD: %.2f seconds", report.totalModelLoadSeconds))
    diagnostic(String(format: "AUTO TRANSCRIPTION TIME: %.2f seconds", autoTranscription))
    diagnostic(String(format: "PINNED TRANSCRIPTION TIME: %.2f seconds", pinnedTranscription))
    diagnostic(String(format: "TOTAL END-TO-END TIME: %.2f seconds", report.totalProcessingSeconds))
    diagnostic(String(format: "AGGREGATE REAL-TIME FACTOR: %.2fx", report.aggregateRealTimeFactor))
}
struct TestMode {
    let name: String
    let task: DecodingTask
    let language: String?
    let detectLanguage: Bool
    let chunkDurationSeconds: Double?
    let maxBufferedChunks: Int

    var incremental: Bool { chunkDurationSeconds != nil }
}

@main
struct WhisperEval {
    static func main() async throws {
        guard (4...7).contains(CommandLine.arguments.count) else {
            throw NSError(domain: "WhisperEval", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Usage: WhisperEval video.mp4 reference.txt output-directory [mode|calibration|fixed_language|fixed_english|all] [model] [source-language]"
            ])
        }

        let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let referencePath = CommandLine.arguments[2]
        let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let audioURL: URL
        if ["mp4", "mov", "m4v", "qt"].contains(inputURL.pathExtension.lowercased()) {
            audioURL = try await extractAppCompatibleAudio(from: inputURL, into: outputDirectory)
        } else {
            audioURL = inputURL
        }
        let requestedMode = CommandLine.arguments.count >= 5 ? CommandLine.arguments[4] : "all"
        let requestedModel = CommandLine.arguments.count >= 6 ? CommandLine.arguments[5] : "small"
        let requestedSourceLanguage = CommandLine.arguments.count == 7 ? CommandLine.arguments[6] : nil

        let referenceText = try String(contentsOfFile: referencePath, encoding: .utf8)
        let referenceWords = normalizeTokens(referenceText)
        guard !referenceWords.isEmpty else {
            throw NSError(domain: "WhisperEval", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reference transcript is empty."])
        }

        let cache = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(" .cache".trimmingCharacters(in: .whitespaces) + "/whisperkit-\(requestedModel)", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        print("Loading WhisperKit model \(requestedModel) with hardware-aware compute defaults…")
        let computeOptions = ModelComputeOptions()

        if requestedMode == "multilingual_auto" {
            try await runMultilingualAuto(
                manifestURL: inputURL,
                outputDirectory: outputDirectory,
                modelCacheDirectory: cache,
                computeOptions: computeOptions,
                requestedModel: requestedModel
            )
            return
        }

        let whisper = try await WhisperKit(
            model: requestedModel,
            downloadBase: cache,
            tokenizerFolder: cache,
            computeOptions: computeOptions
        )
        try await whisper.loadModels()

        // Match the app's Large-v3 VAD configuration before evaluating its pipeline.
        if whisper.modelVariant == .largev3 {
            whisper.voiceActivityDetector = EnergyVAD(energyThreshold: 0.005)
        }

        guard let tokenizer = whisper.tokenizer else {
            throw NSError(domain: "WhisperEval", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "WhisperKit did not load its tokenizer."
            ])
        }
        let translateTokenID = tokenizer.convertTokenToId("<|translate|>")
        let transcribeTokenID = tokenizer.convertTokenToId("<|transcribe|>")
        let sourceLanguageTokenID = tokenizer.convertTokenToId("<|es|>")
        print("TOKEN_TRANSLATE_ID: \(translateTokenID.map(String.init) ?? "missing")")
        print("TOKEN_TRANSCRIBE_ID: \(transcribeTokenID.map(String.init) ?? "missing")")
        print("TOKEN_SPANISH_ID: \(sourceLanguageTokenID.map(String.init) ?? "missing")")
        print("SPECIAL_TRANSLATE_ID: \(tokenizer.specialTokens.translateToken)")
        print("SPECIAL_TRANSCRIBE_ID: \(tokenizer.specialTokens.transcribeToken)")
        guard let translateTokenID, let transcribeTokenID, let sourceLanguageTokenID,
              translateTokenID == 50359,
              transcribeTokenID == 50360,
              sourceLanguageTokenID == 50262,
              translateTokenID == tokenizer.specialTokens.translateToken,
              transcribeTokenID == tokenizer.specialTokens.transcribeToken else {
            throw NSError(domain: "WhisperEval", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "The model tokenizer is missing or mis-mapping the <|translate|> special token; WhisperKit may fall back to transcription."
            ])
        }

        let modes = [
            TestMode(name: "incremental_translate_auto", task: .translate, language: nil, detectLanguage: true, chunkDurationSeconds: 30, maxBufferedChunks: 4),
            TestMode(name: "incremental_translate_auto_60s", task: .translate, language: nil, detectLanguage: true, chunkDurationSeconds: 60, maxBufferedChunks: 2),
            TestMode(name: "fullfile_translate_auto", task: .translate, language: nil, detectLanguage: true, chunkDurationSeconds: nil, maxBufferedChunks: 0),
            TestMode(name: "incremental_translate_english", task: .translate, language: "en", detectLanguage: false, chunkDurationSeconds: 30, maxBufferedChunks: 4),
            TestMode(name: "incremental_transcribe_english", task: .transcribe, language: "en", detectLanguage: false, chunkDurationSeconds: 30, maxBufferedChunks: 4),
            TestMode(name: "fullfile_transcribe_english", task: .transcribe, language: "en", detectLanguage: false, chunkDurationSeconds: nil, maxBufferedChunks: 0)
        ]

        let asset = AVURLAsset(url: audioURL)
        let audioDuration = try await asset.load(.duration).seconds
        guard audioDuration.isFinite && audioDuration > 0 else {
            throw NSError(domain: "WhisperEval", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid audio duration."])
        }

        // Run the same 30-second incremental path used for long videos, but with
        // the larger multilingual model selected by the workflow.
        let calibrationModes: Set<String> = ["incremental_translate_auto"]
        if requestedMode == "fixed_language" && requestedSourceLanguage == nil {
            throw NSError(domain: "WhisperEval", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "fixed_language mode requires a source-language code such as es, fr, ar, or hi."
            ])
        }
        // Mirror the app's audio loading policy: full-file for clips up to five minutes,
        // bounded incremental loading for longer sources.
        let fixedLanguageMode = TestMode(
            name: "fixed_language_translate",
            task: .translate,
            language: requestedSourceLanguage,
            detectLanguage: false,
            chunkDurationSeconds: audioDuration <= 300 ? nil : 30,
            maxBufferedChunks: audioDuration <= 300 ? 0 : 4
        )
        let fixedEnglishMode = TestMode(
            name: "fixed_english_transcribe",
            task: .transcribe,
            language: "en",
            detectLanguage: false,
            chunkDurationSeconds: audioDuration <= 300 ? nil : 30,
            maxBufferedChunks: audioDuration <= 300 ? 0 : 4
        )
        let selectedModes = requestedMode == "fixed_language"
            ? [fixedLanguageMode]
            : requestedMode == "fixed_english"
                ? [fixedEnglishMode]
                : modes.filter {
                requestedMode == "all" ||
                (requestedMode == "calibration" && calibrationModes.contains($0.name)) ||
                $0.name == requestedMode
            }
        guard !selectedModes.isEmpty else {
            throw NSError(domain: "WhisperEval", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Unknown mode '\(requestedMode)'. Choose one of: \(modes.map(\.name).joined(separator: ", ")), or all."
            ])
        }

        var allMetrics: [ModeMetrics] = []
        for mode in selectedModes {
            print("")
            print("=== MODE: \(mode.name) ===")
            var options = DecodingOptions(
                task: mode.task,
                language: mode.language,
                temperatureFallbackCount: mode.task == .transcribe ? 1 : 5,
                detectLanguage: mode.detectLanguage,
                skipSpecialTokens: true,
                suppressBlank: true,
                suppressTokens: [],
                compressionRatioThreshold: 2.4,
                logProbThreshold: -1.0,
                noSpeechThreshold: 0.6
            )
            options.wordTimestamps = true
            if whisper.modelVariant == .largev3 {
                options.chunkingStrategy = .vad
            }

            // Reproduce the same decoder prefill WhisperKit will use for this mode.
            let promptInputs = try whisper.textDecoder.prepareDecoderInputs(
                withPrompt: [tokenizer.specialTokens.startOfTranscriptToken]
            )
            let prefilledInputs = try await whisper.textDecoder.prefillDecoderInputs(
                promptInputs,
                withOptions: options
            )
            print("PREFILL_PROMPT_IDS: \(prefilledInputs.initialPrompt)")
            print("PREFILL_PROMPT_TOKENS: \(prefilledInputs.initialPrompt.map { tokenizer.convertIdToToken($0) ?? "unknown" })")

            let inputOptions = AudioInputOptions(
                audioLoadingMode: mode.incremental
                    ? .incremental(
                        chunkDurationSeconds: mode.chunkDurationSeconds ?? 30,
                        maxBufferedChunks: mode.maxBufferedChunks
                    )
                    : .fullFile
            )

            let start = Date()
            let results = try await whisper.transcribe(
                audioPath: audioURL.path,
                audioInputOptions: inputOptions,
                decodeOptions: options
            )
            let elapsed = Date().timeIntervalSince(start)

            let orderedSegments = results.flatMap { $0.segments }.sorted { $0.start < $1.start }
            var rejectedNoSpeechSegments = 0
            var rejectedRepetitionSegments = 0
            var rejectedEmptySegments = 0
            let diagnostics = orderedSegments.map { segment -> SegmentDiagnostic in
                let reason = segmentRejectionReason(segment)
                switch reason {
                case "noSpeech": rejectedNoSpeechSegments += 1
                case "repetition": rejectedRepetitionSegments += 1
                case "empty": rejectedEmptySegments += 1
                default: break
                }
                return SegmentDiagnostic(
                    start: Double(segment.start),
                    end: Double(segment.end),
                    noSpeechProbability: Double(segment.noSpeechProb),
                    averageLogProbability: Double(segment.avgLogprob),
                    compressionRatio: Double(segment.compressionRatio),
                    text: segment.text,
                    accepted: reason == nil,
                    rejectionReason: reason
                )
            }
            let acceptedSegments = orderedSegments.filter { segmentRejectionReason($0) == nil }
            let segmentText = acceptedSegments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            // Never fall back to unfiltered result text: that would reintroduce rejected hallucinations.
            let hypothesis = segmentText
            let hypothesisWords = normalizeTokens(hypothesis)
            let rawHypothesis = orderedSegments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawHypothesisWords = normalizeTokens(rawHypothesis)
            let rawCounts = editCounts(reference: referenceWords, hypothesis: rawHypothesisWords)
            let rawErrors = rawCounts.substitutions + rawCounts.deletions + rawCounts.insertions
            let rawWer = Double(rawErrors) / Double(referenceWords.count)
            let rawWordMatch = max(0.0, 1.0 - rawWer) * 100.0
            let counts = editCounts(reference: referenceWords, hypothesis: hypothesisWords)
            let errors = counts.substitutions + counts.deletions + counts.insertions
            let wer = Double(errors) / Double(referenceWords.count)
            let wordMatch = max(0.0, 1.0 - wer) * 100.0
            let lastEnd = orderedSegments.map { Double($0.end) }.max() ?? 0
            let subtitleCoveragePercent = min(100.0, max(0.0, lastEnd / audioDuration * 100.0))
            let languages = Array(Set(results.map(\.language))).sorted()

            let metrics = ModeMetrics(
                mode: mode.name,
                model: requestedModel,
                task: mode.task == .translate ? "translate" : "transcribe",
                loadingMode: mode.incremental
                    ? "incremental \(Int(mode.chunkDurationSeconds ?? 30))s / maxBufferedChunks \(mode.maxBufferedChunks)"
                    : "fullFile",
                resultCount: results.count,
                segmentCount: orderedSegments.count,
                acceptedSegmentCount: acceptedSegments.count,
                lastSegmentEndSeconds: lastEnd,
                subtitleCoveragePercent: subtitleCoveragePercent,
                detectedLanguages: languages,
                referenceWords: referenceWords.count,
                recognizedWords: hypothesisWords.count,
                rawRecognizedWords: rawHypothesisWords.count,
                rawSubstitutions: rawCounts.substitutions,
                rawDeletions: rawCounts.deletions,
                rawInsertions: rawCounts.insertions,
                rawWordErrorRatePercent: rawWer * 100.0,
                rawWordMatchPercent: rawWordMatch,
                substitutions: counts.substitutions,
                deletions: counts.deletions,
                insertions: counts.insertions,
                wordErrorRatePercent: wer * 100,
                wordMatchPercent: wordMatch,
                transcriptionSeconds: elapsed,
                realTimeFactor: elapsed / max(audioDuration, 0.001),
                rejectedNoSpeechSegments: rejectedNoSpeechSegments,
                rejectedRepetitionSegments: rejectedRepetitionSegments,
                rejectedEmptySegments: rejectedEmptySegments
            )
            allMetrics.append(metrics)

            try hypothesis.write(
                to: outputDirectory.appendingPathComponent("\(mode.name)-hypothesis.txt"),
                atomically: true,
                encoding: .utf8
            )
            try rawHypothesis.write(
                to: outputDirectory.appendingPathComponent("\(mode.name)-raw-hypothesis.txt"),
                atomically: true,
                encoding: .utf8
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(metrics).write(
                to: outputDirectory.appendingPathComponent("\(mode.name)-metrics.json"),
                options: .atomic
            )
            try encoder.encode(diagnostics).write(
                to: outputDirectory.appendingPathComponent("\(mode.name)-segment-diagnostics.json"),
                options: .atomic
            )

            print("MODEL: \(requestedModel)")
            print("RESULTS: \(results.count)")
            print("SEGMENTS: \(orderedSegments.count)")
            print("ACCEPTED SEGMENTS: \(acceptedSegments.count)")
            print("REJECTED LOW-CONFIDENCE SILENCE: \(rejectedNoSpeechSegments)")
            print("REJECTED REPETITION LOOPS: \(rejectedRepetitionSegments)")
            print("REJECTED EMPTY SEGMENTS: \(rejectedEmptySegments)")
            print(String(format: "LAST SEGMENT END: %.2f / %.2f seconds", lastEnd, audioDuration))
            print(String(format: "SUBTITLE COVERAGE: %.2f%%", subtitleCoveragePercent))
            print("LANGUAGES: \(languages.joined(separator: ", "))")
            print("REFERENCE WORDS: \(referenceWords.count)")
            print("RAW WORD MATCH: \(String(format: "%.2f", rawWordMatch))%")
            print("RAW RECOGNIZED WORDS: \(rawHypothesisWords.count)")
            print("RECOGNIZED WORDS: \(hypothesisWords.count)")
            print("SUBSTITUTIONS: \(counts.substitutions)")
            print("DELETIONS: \(counts.deletions)")
            print("INSERTIONS: \(counts.insertions)")
            print(String(format: "WORD ERROR RATE: %.2f%%", wer * 100))
            print(String(format: "WORD MATCH: %.2f%%", wordMatch))
            print(String(format: "TRANSCRIPTION TIME: %.2f seconds", elapsed))
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(allMetrics).write(
            to: outputDirectory.appendingPathComponent("comparison.json"),
            options: .atomic
        )
        print("")
        print("A/B DIAGNOSTIC COMPLETE")
    }
}
