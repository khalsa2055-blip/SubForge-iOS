import SwiftUI
import UniformTypeIdentifiers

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

    static func normalize(_ entries: [SubtitleCue], duration: Float) -> [SubtitleCue] {
        let limit = duration.isFinite ? max(0, duration) : Float.greatestFiniteMagnitude
        let sorted = entries.map {
            SubtitleCue(start: $0.start, end: $0.end, text: cleanText($0.text))
        }.filter {
            $0.start.isFinite && $0.end.isFinite && !$0.text.isEmpty
        }.sorted {
            $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start
        }

        var output: [SubtitleCue] = []
        for (index, cue) in sorted.enumerated() {
            let start = min(limit, max(0, cue.start))
            var end = min(limit, max(start, cue.end))
            if index + 1 < sorted.count {
                let nextStart = min(limit, max(0, sorted[index + 1].start))
                if end > nextStart { end = max(start, nextStart) }
            }
            guard end > start else { continue }
            if let previous = output.last,
               previous.text.caseInsensitiveCompare(cue.text) == .orderedSame,
               start <= previous.end + 0.15 {
                output[output.count - 1] = SubtitleCue(start: previous.start, end: max(previous.end, end), text: previous.text)
            } else {
                output.append(SubtitleCue(start: start, end: end, text: cue.text))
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
