import AVFoundation
import Foundation
import WhisperKit

struct Metrics: Codable {
    let model: String
    let referenceWords: Int
    let recognizedWords: Int
    let substitutions: Int
    let deletions: Int
    let insertions: Int
    let wordErrorRatePercent: Double
    let wordMatchPercent: Double
    let audioDurationSeconds: Double
    let transcriptionSeconds: Double
    let realTimeFactor: Double
}
struct Counts { var substitutions = 0; var deletions = 0; var insertions = 0 }

func tokens(_ text: String) -> [String] {
    let s = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    let rx = try! NSRegularExpression(pattern: "[^a-z0-9']+")
    let r = NSRange(s.startIndex..<s.endIndex, in: s)
    return rx.stringByReplacingMatches(in: s, range: r, withTemplate: " ")
        .split(whereSeparator: \.isWhitespace).map(String.init)
}

func score(_ ref: [String], _ hyp: [String]) -> Counts {
    let n = ref.count + 1, m = hyp.count + 1
    var d = Array(repeating: Array(repeating: 0, count: m), count: n)
    var op = Array(repeating: Array(repeating: UInt8(0), count: m), count: n)
    for i in 1..<n { d[i][0] = i; op[i][0] = 2 }
    for j in 1..<m { d[0][j] = j; op[0][j] = 3 }
    if !ref.isEmpty && !hyp.isEmpty {
        for i in 1..<n { for j in 1..<m {
            if ref[i - 1] == hyp[j - 1] { d[i][j] = d[i - 1][j - 1] }
            else {
                let s = d[i - 1][j - 1] + 1, del = d[i - 1][j] + 1, ins = d[i][j - 1] + 1
                d[i][j] = min(s, del, ins)
                op[i][j] = d[i][j] == s ? 1 : (d[i][j] == del ? 2 : 3)
            }
        }}
    }
    var c = Counts(), i = ref.count, j = hyp.count
    while i > 0 || j > 0 {
        switch op[i][j] {
        case 0: i -= 1; j -= 1
        case 1: c.substitutions += 1; i -= 1; j -= 1
        case 2: c.deletions += 1; i -= 1
        case 3: c.insertions += 1; j -= 1
        default:
            if i > 0 { c.deletions += 1; i -= 1 }
            else if j > 0 { c.insertions += 1; j -= 1 }
        }
    }
    return c
}

@main struct WhisperEval {
    static func main() async throws {
        guard CommandLine.arguments.count == 4 else {
            throw NSError(domain: "WhisperEval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Usage: WhisperEval audio.wav reference.txt output-directory"])
        }
        let audio = CommandLine.arguments[1], referencePath = CommandLine.arguments[2]
        let output = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let reference = try String(contentsOfFile: referencePath, encoding: .utf8)
        let referenceWords = tokens(reference)
        guard !referenceWords.isEmpty else { throw NSError(domain: "WhisperEval", code: 2, userInfo: [NSLocalizedDescriptionKey: "Empty reference transcript"]) }

        let cache = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".cache/whisperkit-small", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        print("Loading WhisperKit small…")
        let kit = try await WhisperKit(model: "small", downloadBase: cache, tokenizerFolder: cache)

        // Same decode options and incremental audio mode as SubForge.
        var options = DecodingOptions(task: .translate, detectLanguage: true, skipSpecialTokens: true)
        options.wordTimestamps = true
        let input = AudioInputOptions(audioLoadingMode: .incremental(chunkDurationSeconds: 30, maxBufferedChunks: 4))

        print("Transcribing full audio…")
        let start = Date()
        let result = try await kit.transcribe(audioPath: audio, audioInputOptions: input, decodeOptions: options)
        let elapsed = Date().timeIntervalSince(start)
        let segments = result.flatMap { $0.segments }
        let recognized = segments.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        print("RETURNED SEGMENTS: \(segments.count)")
        guard !recognized.isEmpty else { throw NSError(domain: "WhisperEval", code: 3, userInfo: [NSLocalizedDescriptionKey: "No recognized text"]) }
        let hypWords = tokens(recognized), c = score(referenceWords, hypWords)
        let errorCount = c.substitutions + c.deletions + c.insertions
        let wer = Double(errorCount) / Double(referenceWords.count)
        let match = max(0, 1 - wer) * 100
        let asset = AVURLAsset(url: URL(fileURLWithPath: audio))
        let duration = try await asset.load(.duration).seconds
        let metrics = Metrics(
            model: "WhisperKit small; SubForge decoding settings",
            referenceWords: referenceWords.count,
            recognizedWords: hypWords.count,
            substitutions: c.substitutions,
            deletions: c.deletions,
            insertions: c.insertions,
            wordErrorRatePercent: wer * 100,
            wordMatchPercent: match,
            audioDurationSeconds: duration,
            transcriptionSeconds: elapsed,
            realTimeFactor: elapsed / max(duration, 0.001)
        )
        try recognized.write(to: output.appendingPathComponent("hypothesis.txt"), atomically: true, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metrics).write(to: output.appendingPathComponent("metrics.json"), options: .atomic)
        print("REFERENCE WORDS: \(referenceWords.count)")
        print("RECOGNIZED WORDS: \(hypWords.count)")
        print("SUBSTITUTIONS: \(c.substitutions)")
        print("DELETIONS: \(c.deletions)")
        print("INSERTIONS: \(c.insertions)")
        print(String(format: "WORD ERROR RATE: %.2f%%", wer * 100))
        print(String(format: "WORD MATCH: %.2f%%", match))
        print(String(format: "AUDIO DURATION: %.2f seconds", duration))
        print(String(format: "TRANSCRIPTION TIME: %.2f seconds", elapsed))
    }
}
