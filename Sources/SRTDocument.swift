import SwiftUI
import UniformTypeIdentifiers
import WhisperKit

struct SRTDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

enum SRTFormatter {
    /// Reject likely silence hallucinations and repetitive decoder loops while
    /// preserving quiet speech when the text likelihood remains strong.
    static func segmentRejectionReason(_ segment: TranscriptionSegment) -> String? {
        let text = cleanText(segment.text)
        guard !text.isEmpty else { return "empty" }

        let words = text.lowercased().split { character in
            !(character.isLetter || character.isNumber || character == "'")
        }.map(String.init)
        // Ignore punctuation-only decoder loops (for example, repeated quotation marks)
        // before classifying text with no lexical words as simply empty.
        let nonWhitespaceCount = text.filter { !$0.isWhitespace }.count
        let wordCharacterCount = words.reduce(0) { $0 + $1.count }
        if nonWhitespaceCount >= 20,
           Double(wordCharacterCount) / Double(nonWhitespaceCount) < 0.45 {
            return "repetition"
        }

        guard !words.isEmpty else { return "empty" }

        // Use the actual emitted words, not Whisper's compression ratio alone:
        // some perfectly fluent segments can have a high compression ratio.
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

        // Reject likely hallucinations only when both silence probability and text
        // uncertainty are high. A quiet but confidently recognized sentence stays.
        if segment.noSpeechProb > 0.6 && segment.avgLogprob < -1.0 {
            return "noSpeech"
        }
        return nil
    }

    static func timestamp(_ seconds: Float) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        let milliseconds = Int((Double(safe) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d",
                      milliseconds / 3_600_000,
                      (milliseconds % 3_600_000) / 60_000,
                      (milliseconds % 60_000) / 1000,
                      milliseconds % 1000)
    }

    static func cleanText(_ raw: String) -> String {
        var text = raw
        if let regex = try? NSRegularExpression(pattern: "<\\|[^>]*\\|>") {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        text = text.replacingOccurrences(of: "\u{FFFD}", with: "")
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.caseInsensitiveCompare("[BLANK_AUDIO]") == .orderedSame { return "" }
        return text
    }

    static func cues(from segment: TranscriptionSegment) -> [SubtitleCue] {
        let words = (segment.words ?? []).filter { word in
            word.start.isFinite &&
            word.end.isFinite &&
            word.end > word.start &&
            !cleanText(word.word).isEmpty
        }

        // If word alignment is unavailable or too sparse, retain WhisperKit's
        // original segment timing rather than inventing word boundaries.
        guard words.count >= 2 else {
            return [SubtitleCue(start: segment.start, end: segment.end, text: segment.text)]
        }

        var output: [SubtitleCue] = []
        var currentWords: [WordTiming] = []
        var currentText = ""

        func flushCurrentGroup() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let text = cleanText(currentText)
            if !text.isEmpty, first.start.isFinite, last.end.isFinite, last.end > first.start {
                output.append(SubtitleCue(start: first.start, end: last.end, text: text))
            }
            currentWords.removeAll(keepingCapacity: true)
            currentText = ""
        }

        for word in words {
            let wordText = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wordText.isEmpty else { continue }

            if let previousWord = currentWords.last,
               word.start - previousWord.end > 0.55 {
                flushCurrentGroup()
            }

            if currentText.isEmpty {
                currentText = wordText
            } else {
                let startsWithPunctuation = wordText.unicodeScalars.first.map {
                    CharacterSet.punctuationCharacters.contains($0)
                } ?? false
                currentText += (startsWithPunctuation ? "" : " ") + wordText
            }
            currentWords.append(word)

            let groupDuration = (currentWords.last?.end ?? 0) - (currentWords.first?.start ?? 0)
            let endsSentence = currentText.hasSuffix(".") ||
                currentText.hasSuffix("?") ||
                currentText.hasSuffix("!")
            if endsSentence || currentWords.count >= 6 || currentText.count >= 42 || groupDuration >= 3.2 {
                flushCurrentGroup()
            }
        }

        flushCurrentGroup()
        return output.isEmpty
            ? [SubtitleCue(start: segment.start, end: segment.end, text: segment.text)]
            : output
    }

    static func normalize(_ entries: [SubtitleCue], duration: Float) -> [SubtitleCue] {
        let limit: Float
        if duration.isFinite {
            limit = max(0, duration)
        } else {
            limit = Float.greatestFiniteMagnitude
        }

        // Keep each transformation separate to avoid Swift's type-checker timeout
        // on the previous chained map/filter/sort expression.
        var cleaned: [SubtitleCue] = []
        cleaned.reserveCapacity(entries.count)

        for entry in entries {
            let cleanedText = cleanText(entry.text)
            guard entry.start.isFinite, entry.end.isFinite, !cleanedText.isEmpty else {
                continue
            }
            let cue = SubtitleCue(start: entry.start, end: entry.end, text: cleanedText)
            cleaned.append(cue)
        }

        cleaned.sort { left, right in
            if left.start == right.start {
                return left.end < right.end
            }
            return left.start < right.start
        }

        var output: [SubtitleCue] = []
        output.reserveCapacity(cleaned.count)

        for index in cleaned.indices {
            let cue = cleaned[index]
            let start = min(limit, max(0, cue.start))
            var end = min(limit, max(start, cue.end))

            let nextIndex = index + 1
            if nextIndex < cleaned.count {
                let nextCue = cleaned[nextIndex]
                let nextStart = min(limit, max(0, nextCue.start))
                if end > nextStart {
                    end = max(start, nextStart)
                }
            }

            guard end > start else { continue }

            if let previous = output.last,
               previous.text.caseInsensitiveCompare(cue.text) == .orderedSame,
               start <= previous.end + 0.15 {
                let mergedEnd = max(previous.end, end)
                let mergedCue = SubtitleCue(
                    start: previous.start,
                    end: mergedEnd,
                    text: previous.text
                )
                output[output.count - 1] = mergedCue
            } else {
                let normalizedCue = SubtitleCue(start: start, end: end, text: cue.text)
                output.append(normalizedCue)
            }
        }

        return output
    }

    static func make(entries: [SubtitleCue]) -> String {
        let normalized = normalize(entries, duration: Float.greatestFiniteMagnitude)
        var blocks: [String] = []
        blocks.reserveCapacity(normalized.count)

        for (index, cue) in normalized.enumerated() {
            let number = String(index + 1)
            let startTime = timestamp(cue.start)
            let endTime = timestamp(cue.end)
            let timingLine = startTime + " --> " + endTime
            let block = number + "\n" + timingLine + "\n" + cue.text
            blocks.append(block)
        }

        guard !blocks.isEmpty else { return "" }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

struct SubtitleCue: Identifiable {
    let id = UUID()
    let start: Float
    let end: Float
    let text: String
}
