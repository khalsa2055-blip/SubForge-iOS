import AVFoundation
import CoreML
import Foundation
import WhisperKit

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
    let temperature: Double
    let accepted: Bool
    let rejectionReason: String?
}

struct LanguageReferenceRange: Codable {
    let languageCode: String
    let languageName: String
    let sampleID: String?
    let audioFile: String
    let videoFile: String?
    let startSeconds: Double
    let endSeconds: Double
    let sourceText: String
    let referenceEnglish: String
}

struct LanguageCalibrationMetrics: Codable {
    let languageCode: String
    let languageName: String
    let audioFile: String
    let directDetectedLanguage: String
    let directLanguageProbabilities: [String: Double]
    let forcedLanguageCode: String
    let referenceWords: Int
    let rawRecognizedWords: Int
    let filteredRecognizedWords: Int
    let rawWordMatchPercent: Double
    let filteredWordMatchPercent: Double
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let transcriptionSeconds: Double
    let rawHypothesis: String
    let filteredHypothesis: String
}


struct ControlRunMetrics: Codable {
    let mode: String
    let task: String
    let configuredLanguage: String?
    let referenceType: String
    let wordTimestamps: Bool
    let withoutTimestamps: Bool
    let segmentCount: Int
    let acceptedSegmentCount: Int
    let rawWordMatchPercent: Double?
    let filteredWordMatchPercent: Double?
    let transcriptionSeconds: Double
    let temperatureFallbackCount: Int
    let decoderFallbacks: Double
    let decoderWindows: Double
    let decoderLoops: Double
    let noSpeechThreshold: Double?
    let hypothesis: String
    let segments: [SegmentDiagnostic]
}

struct LanguageControlMetrics: Codable {
    let languageCode: String
    let languageName: String
    let sampleID: String?
    let directDetectedLanguage: String
    let directLanguageProbabilities: [String: Double]
    let runs: [ControlRunMetrics]
}


struct ForceTokenAtPositionFilter: LogitsFiltering {
    let tokenPosition: Int
    let tokenID: Int

    func filterLogits(_ logits: MLMultiArray, withTokens tokens: [Int]) -> MLMultiArray {
        guard tokens.count == tokenPosition else { return logits }
        if tokenID > 0 {
            logits.fillLastDimension(indexes: 0..<tokenID, with: -.infinity)
        }
        if tokenID + 1 < logits.count {
            logits.fillLastDimension(indexes: (tokenID + 1)..<logits.count, with: -.infinity)
        }
        return logits
    }
}


struct SuppressBlankAfterTaskFilter: LogitsFiltering {
    let specialTokens: SpecialTokens

    func filterLogits(_ logits: MLMultiArray, withTokens tokens: [Int]) -> MLMultiArray {
        guard let taskIndex = tokens.firstIndex(where: {
            $0 == specialTokens.transcribeToken || $0 == specialTokens.translateToken
        }) else {
            return logits
        }

        let firstPredictionAfterTask = tokens.count == taskIndex + 1
        let firstTextAfterTimestamp = tokens.count == taskIndex + 2 &&
            (tokens.last ?? 0) >= specialTokens.timeTokenBegin
        guard firstPredictionAfterTask || firstTextAfterTimestamp else {
            return logits
        }

        logits.fill(
            indexes: [
                [0, 0, specialTokens.whitespaceToken],
                [0, 0, specialTokens.endToken]
            ],
            with: -FloatType.infinity
        )
        return logits
    }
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

func normalizeUnicodeTokens(_ text: String) -> [String] {
    let folded = text.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX")
    )
    return folded.split { character in
        !(character.isLetter || character.isNumber || character == "'")
    }.map(String.init)
}

func extractAppCompatibleAudio(
    from videoURL: URL,
    into outputDirectory: URL,
    filename: String = "app-compatible-extracted-audio.m4a"
) async throws -> URL {
    let asset = AVURLAsset(url: videoURL)
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
        throw NSError(domain: "WhisperEval", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Could not create the same M4A export session used by SubForge."
        ])
    }

    let outputURL = outputDirectory.appendingPathComponent(filename)
    if FileManager.default.fileExists(atPath: outputURL.path) {
        try FileManager.default.removeItem(at: outputURL)
    }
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
                NSLocalizedDescriptionKey: "Usage: WhisperEval video.mp4 reference.txt output-directory [mode|calibration|multilingual-calibration|all] [model] [language-ranges.json]"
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
        let languageManifestPath = CommandLine.arguments.count >= 7 ? CommandLine.arguments[6] : nil

        let referenceText = try String(contentsOfFile: referencePath, encoding: .utf8)
        let referenceWords = normalizeTokens(referenceText)
        guard !referenceWords.isEmpty else {
            throw NSError(domain: "WhisperEval", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reference transcript is empty."])
        }

        let cache = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(" .cache".trimmingCharacters(in: .whitespaces) + "/whisperkit-\(requestedModel)", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        print("Loading WhisperKit model \(requestedModel) with all available Core ML compute units…")
        let computeOptions = ModelComputeOptions(
            melCompute: .all,
            audioEncoderCompute: .all,
            textDecoderCompute: .all
        )
        let whisper = try await WhisperKit(
            model: requestedModel,
            downloadBase: cache,
            tokenizerFolder: cache,
            computeOptions: computeOptions
        )


        // Compare the original WAV source with the exact AVFoundation M4A
        // extraction path used by the iOS app. This isolates container/export
        // effects from WhisperKit model and decoding behavior.
        if requestedMode == "multilingual-controls" {
            guard let languageManifestPath else {
                throw NSError(domain: "WhisperEval", code: 9, userInfo: [
                    NSLocalizedDescriptionKey: "multilingual-controls requires a language-ranges.json manifest."
                ])
            }
            let manifestURL = URL(fileURLWithPath: languageManifestPath)
            let languageRanges = try JSONDecoder().decode(
                [LanguageReferenceRange].self,
                from: Data(contentsOf: manifestURL)
            )
            let modeNames = [
                "forced_transcribe_with_timestamps_wordts_on_fallback5",
                "forced_translate_with_timestamps_wordts_on_fallback5",
                "auto_translate_with_timestamps_wordts_on_fallback5"
            ]
            print("MODEL_DIAGNOSTIC: requested=\\(requestedModel) resolvedVariant=\\(whisper.modelVariant) multilingual=\\(whisper.textDecoder.isModelMultilingual) logitsSize=\\(whisper.textDecoder.logitsSize.map(String.init) ?? "nil") modelFolder=\\(whisper.modelFolder?.path ?? "nil")")
            var allMetrics: [LanguageControlMetrics] = []

            for languageRange in languageRanges {
                let clipURL = manifestURL.deletingLastPathComponent()
                    .appendingPathComponent(languageRange.audioFile)
                guard FileManager.default.fileExists(atPath: clipURL.path) else {
                    throw NSError(domain: "WhisperEval", code: 10, userInfo: [
                        NSLocalizedDescriptionKey: "Missing source audio clip: \(languageRange.audioFile)"
                    ])
                }
                guard let videoFile = languageRange.videoFile else {
                    throw NSError(domain: "WhisperEval", code: 12, userInfo: [
                        NSLocalizedDescriptionKey: "Missing per-language video file for \(languageRange.languageCode)."
                    ])
                }
                let clipVideoURL = manifestURL.deletingLastPathComponent().appendingPathComponent(videoFile)
                guard FileManager.default.fileExists(atPath: clipVideoURL.path) else {
                    throw NSError(domain: "WhisperEval", code: 13, userInfo: [
                        NSLocalizedDescriptionKey: "Missing video clip: \(videoFile)"
                    ])
                }

                let sampleKey = languageRange.sampleID ?? languageRange.languageCode
                let extractedM4A = try await extractAppCompatibleAudio(
                    from: clipVideoURL,
                    into: outputDirectory,
                    filename: "app-compatible-\(languageRange.languageCode)-\(sampleKey).m4a"
                )

                print("")
                print("=== HUMAN CLIP: \(languageRange.languageCode) sample \(sampleKey) (\(languageRange.languageName)) ===")
                print("WAV: \(clipURL.lastPathComponent) | AVFoundation M4A: \(extractedM4A.lastPathComponent)")
                let detection = try await whisper.detectLanguage(audioPath: clipURL.path)
                let probabilityMap = detection.langProbs.mapValues { Double($0) }
                var runMetrics: [ControlRunMetrics] = []

                for modeName in modeNames {
                    let isTranscribe = false
                    let isAuto = true
                    let usesNoTimestampTokens = modeName.contains("without_timestamps")
                    let usesWordTimestamps = modeName.contains("wordts_on")
                    let fallbackCount = modeName.contains("fallback1") ? 1 : 5
                    let disablesAlignmentSpeechFilter = modeName.hasSuffix("nospeechnil")
                    let task: DecodingTask = isTranscribe ? .transcribe : .translate
                    let inputURL = extractedM4A
                    whisper.textDecoder.logitsFilters = nil

                    var options = DecodingOptions(
                        task: task,
                        language: isAuto ? nil : languageRange.languageCode,
                        temperatureFallbackCount: fallbackCount,
                        detectLanguage: isAuto,
                        skipSpecialTokens: true,
                        suppressBlank: true,
                        compressionRatioThreshold: 2.4,
                        logProbThreshold: -1.0,
                        noSpeechThreshold: disablesAlignmentSpeechFilter ? nil : 0.6
                    )
                    options.withoutTimestamps = usesNoTimestampTokens
                    options.wordTimestamps = usesWordTimestamps

                    whisper.clearState()
                    let startedAt = Date()
                    let results = try await whisper.transcribe(
                        audioPath: inputURL.path,
                        audioInputOptions: AudioInputOptions(audioLoadingMode: .fullFile),
                        decodeOptions: options
                    )
                    let elapsed = Date().timeIntervalSince(startedAt)
                    let decoderTimings = whisper.currentTimings
                    let segments = results.flatMap { $0.segments }.sorted { $0.start < $1.start }
                    let acceptedSegments = segments.filter { segmentRejectionReason($0) == nil }
                    let hypothesis = segments.map(\.text).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let filteredHypothesis = acceptedSegments.map(\.text).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let referenceType = isTranscribe ? "source-language transcript" : "English translation"
                    let referenceText = isTranscribe ? languageRange.sourceText : languageRange.referenceEnglish
                    let referenceWords = normalizeUnicodeTokens(referenceText)
                    let rawWords = normalizeUnicodeTokens(hypothesis)
                    let filteredWords = normalizeUnicodeTokens(filteredHypothesis)
                    let rawCounts = editCounts(reference: referenceWords, hypothesis: rawWords)
                    let filteredCounts = editCounts(reference: referenceWords, hypothesis: filteredWords)
                    let rawErrors = rawCounts.substitutions + rawCounts.deletions + rawCounts.insertions
                    let filteredErrors = filteredCounts.substitutions + filteredCounts.deletions + filteredCounts.insertions
                    let rawScore = referenceWords.isEmpty
                        ? nil
                        : max(0.0, 1.0 - Double(rawErrors) / Double(referenceWords.count)) * 100.0
                    let filteredScore = referenceWords.isEmpty
                        ? nil
                        : max(0.0, 1.0 - Double(filteredErrors) / Double(referenceWords.count)) * 100.0

                    let segmentDiagnostics = segments.map { segment -> SegmentDiagnostic in
                        let rejection = segmentRejectionReason(segment)
                        return SegmentDiagnostic(
                            start: Double(segment.start),
                            end: Double(segment.end),
                            noSpeechProbability: Double(segment.noSpeechProb),
                            averageLogProbability: Double(segment.avgLogprob),
                            compressionRatio: Double(segment.compressionRatio),
                            text: segment.text,
                            temperature: Double(segment.temperature),
                            accepted: rejection == nil,
                            rejectionReason: rejection
                        )
                    }
                    let metric = ControlRunMetrics(
                        mode: modeName,
                        task: isTranscribe ? "transcribe" : "translate",
                        configuredLanguage: isAuto ? nil : languageRange.languageCode,
                        referenceType: referenceType,
                        wordTimestamps: usesWordTimestamps,
                        withoutTimestamps: usesNoTimestampTokens,
                        segmentCount: segments.count,
                        acceptedSegmentCount: acceptedSegments.count,
                        rawWordMatchPercent: rawScore,
                        filteredWordMatchPercent: filteredScore,
                        transcriptionSeconds: elapsed,
                        temperatureFallbackCount: fallbackCount,
                        decoderFallbacks: decoderTimings.totalDecodingFallbacks,
                        decoderWindows: decoderTimings.totalDecodingWindows,
                        decoderLoops: decoderTimings.totalDecodingLoops,
                        noSpeechThreshold: disablesAlignmentSpeechFilter ? nil : 0.6,
                        hypothesis: hypothesis,
                        segments: segmentDiagnostics
                    )
                    runMetrics.append(metric)
                    try hypothesis.write(
                        to: outputDirectory.appendingPathComponent(
                            "\(languageRange.languageCode)-\(sampleKey)-\(modeName)-hypothesis.txt"
                        ),
                        atomically: true,
                        encoding: .utf8
                    )
                    if let filteredScore {
                        print(String(
                            format: "%@ | %@ | %d segments (%d accepted) | raw %.2f%% filtered %.2f%% | %.1fs",
                            modeName,
                            inputURL.lastPathComponent,
                            segments.count,
                            acceptedSegments.count,
                            rawScore ?? 0,
                            filteredScore,
                            elapsed
                        ))
                    } else {
                        print(String(
                            format: "%@ | %@ | %d source segments | %.1fs",
                            modeName,
                            inputURL.lastPathComponent,
                            segments.count,
                            elapsed
                        ))
                    }
                }

                allMetrics.append(LanguageControlMetrics(
                    languageCode: languageRange.languageCode,
                    languageName: languageRange.languageName,
                    sampleID: languageRange.sampleID,
                    directDetectedLanguage: detection.language,
                    directLanguageProbabilities: probabilityMap,
                    runs: runMetrics
                ))
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(allMetrics).write(
                to: outputDirectory.appendingPathComponent("multilingual-control-metrics.json"),
                options: .atomic
            )
            print("AVFOUNDATION WAV VS M4A INPUT PATH DIAGNOSTIC COMPLETE")
            return
        }

        // Each clip is transcribed independently. This avoids letting the first
        // language in a combined file bias automatic detection for later clips.
        if requestedMode == "multilingual-calibration" {
            guard let languageManifestPath else {
                throw NSError(domain: "WhisperEval", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: "multilingual-calibration requires a language-ranges.json manifest."
                ])
            }
            let manifestURL = URL(fileURLWithPath: languageManifestPath)
            let languageRanges = try JSONDecoder().decode(
                [LanguageReferenceRange].self,
                from: Data(contentsOf: manifestURL)
            )
            var languageMetrics: [LanguageCalibrationMetrics] = []
            for languageRange in languageRanges {
                let clipURL = manifestURL.deletingLastPathComponent()
                    .appendingPathComponent(languageRange.audioFile)
                guard FileManager.default.fileExists(atPath: clipURL.path) else {
                    throw NSError(domain: "WhisperEval", code: 8, userInfo: [
                        NSLocalizedDescriptionKey: "Missing source audio clip: \(languageRange.audioFile)"
                    ])
                }

                print("")
                print("=== LANGUAGE CLIP: \(languageRange.languageCode) (\(languageRange.languageName)) ===")

                // First run WhisperKit's dedicated first-30-second language classifier.
                // This is independent from the language token returned by transcription.
                let detection = try await whisper.detectLanguage(audioPath: clipURL.path)
                let sortedProbabilities = detection.langProbs.sorted { $0.value > $1.value }
                let probabilityMap = detection.langProbs.mapValues { Double($0) }

                // Diagnostic only: force the known reference source language to determine
                // whether translation works when language classification is removed.
                var options = DecodingOptions(
                    task: .translate,
                    language: languageRange.languageCode,
                    temperatureFallbackCount: 5,
                    detectLanguage: false,
                    skipSpecialTokens: true,
                    suppressBlank: true,
                    compressionRatioThreshold: 2.4,
                    logProbThreshold: -1.0,
                    noSpeechThreshold: 0.6
                )
                options.wordTimestamps = true
                let transcriptionStart = Date()
                let clipResults = try await whisper.transcribe(
                    audioPath: clipURL.path,
                    audioInputOptions: AudioInputOptions(audioLoadingMode: .fullFile),
                    decodeOptions: options
                )
                let elapsed = Date().timeIntervalSince(transcriptionStart)

                let segments = clipResults.flatMap { $0.segments }.sorted { $0.start < $1.start }
                let acceptedSegments = segments.filter { segmentRejectionReason($0) == nil }
                let rawHypothesis = segments.map(\.text).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let filteredHypothesis = acceptedSegments.map(\.text).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let referenceWords = normalizeTokens(languageRange.referenceEnglish)
                let rawWords = normalizeTokens(rawHypothesis)
                let filteredWords = normalizeTokens(filteredHypothesis)
                let rawCounts = editCounts(reference: referenceWords, hypothesis: rawWords)
                let filteredCounts = editCounts(reference: referenceWords, hypothesis: filteredWords)
                let rawErrors = rawCounts.substitutions + rawCounts.deletions + rawCounts.insertions
                let filteredErrors = filteredCounts.substitutions + filteredCounts.deletions + filteredCounts.insertions
                let rawWER = referenceWords.isEmpty ? 1.0 : Double(rawErrors) / Double(referenceWords.count)
                let filteredWER = referenceWords.isEmpty ? 1.0 : Double(filteredErrors) / Double(referenceWords.count)

                let metrics = LanguageCalibrationMetrics(
                    languageCode: languageRange.languageCode,
                    languageName: languageRange.languageName,
                    audioFile: languageRange.audioFile,
                    directDetectedLanguage: detection.language,
                    directLanguageProbabilities: probabilityMap,
                    forcedLanguageCode: languageRange.languageCode,
                    referenceWords: referenceWords.count,
                    rawRecognizedWords: rawWords.count,
                    filteredRecognizedWords: filteredWords.count,
                    rawWordMatchPercent: max(0.0, 1.0 - rawWER) * 100.0,
                    filteredWordMatchPercent: max(0.0, 1.0 - filteredWER) * 100.0,
                    substitutions: filteredCounts.substitutions,
                    deletions: filteredCounts.deletions,
                    insertions: filteredCounts.insertions,
                    transcriptionSeconds: elapsed,
                    rawHypothesis: rawHypothesis,
                    filteredHypothesis: filteredHypothesis
                )
                languageMetrics.append(metrics)

                try rawHypothesis.write(
                    to: outputDirectory.appendingPathComponent(
                        "\(languageRange.languageCode)-forced-raw-hypothesis.txt"
                    ),
                    atomically: true,
                    encoding: .utf8
                )
                try filteredHypothesis.write(
                    to: outputDirectory.appendingPathComponent(
                        "\(languageRange.languageCode)-forced-filtered-hypothesis.txt"
                    ),
                    atomically: true,
                    encoding: .utf8
                )

                let topProbabilities = sortedProbabilities.prefix(3).map {
                    "\($0.key)=\(String(format: "%.3f", Double($0.value)))"
                }.joined(separator: ", ")
                print("DIRECT DETECTOR: \(detection.language) | \(topProbabilities)")
                print(String(
                    format: "FORCED %@ (%@): raw %.2f%% | filtered %.2f%% | %d/%d words | %.1fs",
                    languageRange.languageCode,
                    languageRange.languageName,
                    metrics.rawWordMatchPercent,
                    metrics.filteredWordMatchPercent,
                    metrics.filteredRecognizedWords,
                    metrics.referenceWords,
                    elapsed
                ))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(languageMetrics).write(
                to: outputDirectory.appendingPathComponent("multilingual-language-metrics-v2.json"),
                options: .atomic
            )
            print("MULTILINGUAL DETECTION VS FORCED-LANGUAGE CALIBRATION COMPLETE")
            return
        }

        let modes = [
            TestMode(name: "incremental_translate_auto", task: .translate, language: nil, detectLanguage: true, chunkDurationSeconds: 30, maxBufferedChunks: 4),
            TestMode(name: "incremental_translate_spanish", task: .translate, language: "es", detectLanguage: false, chunkDurationSeconds: 30, maxBufferedChunks: 4),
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
        let spanishCalibrationModes: Set<String> = [
            "incremental_translate_auto",
            "incremental_translate_spanish"
        ]
        let selectedModes = modes.filter {
            requestedMode == "all" ||
            (requestedMode == "calibration" && calibrationModes.contains($0.name)) ||
            (requestedMode == "multilingual-calibration" && calibrationModes.contains($0.name)) ||
            (requestedMode == "spanish-calibration" && spanishCalibrationModes.contains($0.name)) ||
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
                temperatureFallbackCount: 5,
                detectLanguage: mode.detectLanguage,
                skipSpecialTokens: true,
                suppressBlank: true,
                compressionRatioThreshold: 2.4,
                logProbThreshold: -1.0,
                noSpeechThreshold: 0.6
            )
            options.wordTimestamps = true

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
                    temperature: Double(segment.temperature),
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
