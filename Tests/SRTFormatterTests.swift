import XCTest
import WhisperKit

final class SRTFormatterTests: XCTestCase {
    func testTimestampFormatting() {
        XCTAssertEqual(SRTFormatter.timestamp(3661.234), "01:01:01,234")
    }

    func testWhisperControlTokensAreRemoved() {
        XCTAssertEqual(SRTFormatter.cleanText("<|startoftranscript|><|en|><|translate|> Hello there. <|endoftext|>"), "Hello there.")
    }

    func testBlankAudioIsRemoved() {
        XCTAssertEqual(SRTFormatter.cleanText("[BLANK_AUDIO]"), "")
    }

    func testSpeechFilterRejectsLowConfidenceSilence() {
        let segment = TranscriptionSegment(
            text: "invented words",
            avgLogprob: -1.4,
            compressionRatio: 1.2,
            noSpeechProb: 0.85
        )
        XCTAssertEqual(SRTFormatter.segmentRejectionReason(segment), "noSpeech")
    }

    func testSpeechFilterRejectsRepetitiveDecoderLoops() {
        let segment = TranscriptionSegment(
            text: "recording recording recording recording recording recording recording recording recording recording",
            avgLogprob: -0.3,
            compressionRatio: 13.9,
            noSpeechProb: 0.01
        )
        XCTAssertEqual(SRTFormatter.segmentRejectionReason(segment), "repetition")
    }

    func testSpeechFilterKeepsFluentTextEvenWhenCompressionRatioIsHigh() {
        let segment = TranscriptionSegment(
            text: "A visitor who has never entered the building should understand where to go without asking for help.",
            avgLogprob: -0.69,
            compressionRatio: 4.99,
            noSpeechProb: 0.01
        )
        XCTAssertNil(SRTFormatter.segmentRejectionReason(segment))
    }

    func testSpeechFilterRejectsPunctuationOnlyLoops() {
        let segment = TranscriptionSegment(
            text: "\"\" \"\" \"\" \"\" \"\" \"\" \"\" \"\" \"\" \"\" !!!",
            avgLogprob: -0.6,
            compressionRatio: 5.2,
            noSpeechProb: 0.01
        )
        XCTAssertEqual(SRTFormatter.segmentRejectionReason(segment), "repetition")
    }

    func testSpeechFilterKeepsQuietSpeechWhenTextConfidenceIsStrong() {
        let segment = TranscriptionSegment(
            text: "Please move the microphone closer.",
            avgLogprob: -0.45,
            compressionRatio: 1.1,
            noSpeechProb: 0.82
        )
        XCTAssertNil(SRTFormatter.segmentRejectionReason(segment))
    }

    func testProfanityIsNotCensoredOrRejected() {
        let spokenWords = "This is fucked up. What the hell?"
        let segment = TranscriptionSegment(
            text: spokenWords,
            avgLogprob: -0.2,
            compressionRatio: 1.1,
            noSpeechProb: 0.01
        )

        XCTAssertEqual(SRTFormatter.cleanText(spokenWords), spokenWords)
        XCTAssertNil(SRTFormatter.segmentRejectionReason(segment))

        let srt = SRTFormatter.make(entries: [
            SubtitleCue(start: 0, end: 2, text: spokenWords)
        ])
        XCTAssertTrue(srt.contains(spokenWords))
    }

    func testWhitespaceIsNormalized() {
        XCTAssertEqual(SRTFormatter.cleanText("  Hello   there. \n"), "Hello there.")
    }
    func testMultilingualSubtitleTextPreservesUnicodeScriptsAndAccents() {
        let text = "مرحبًا بك. Bonjour, déjà vu. こんにちは。 नमस्ते।"
        let output = SRTFormatter.make(entries: [
            SubtitleCue(start: 0, end: 3, text: text)
        ])

        XCTAssertEqual(SRTFormatter.cleanText(text), text)
        XCTAssertTrue(output.contains(text))
    }

    func testNormalizationSortsClampsAndPreventsOverlap() {
        let cues = [
            SubtitleCue(start: 3, end: 5, text: "Second"),
            SubtitleCue(start: -2, end: 2, text: "First"),
            SubtitleCue(start: 6, end: 9, text: "Beyond")
        ]
        let result = SRTFormatter.normalize(cues, duration: 7)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0].start, 0)
        XCTAssertEqual(result[0].end, 2)
        XCTAssertEqual(result[1].start, 3)
        XCTAssertEqual(result[1].end, 5)
        XCTAssertEqual(result[2].end, 7)
    }

    func testAdjacentDuplicateCuesAreMerged() {
        let result = SRTFormatter.normalize([
            SubtitleCue(start: 1, end: 2, text: "Hello."),
            SubtitleCue(start: 2.1, end: 3, text: " hello. ")
        ], duration: 4)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].text, "Hello.")
    }

    func testWordAlignedCuesUseWordBoundariesAndSplitSentences() {
        let segment = TranscriptionSegment(
            start: 0,
            end: 5,
            text: "Hello world. How are you?",
            words: [
                WordTiming(word: " Hello", tokens: [], start: 0.2, end: 0.55, probability: 0.99),
                WordTiming(word: " world.", tokens: [], start: 0.6, end: 1.2, probability: 0.99),
                WordTiming(word: " How", tokens: [], start: 1.5, end: 1.8, probability: 0.99),
                WordTiming(word: " are", tokens: [], start: 1.9, end: 2.1, probability: 0.99),
                WordTiming(word: " you?", tokens: [], start: 2.2, end: 2.7, probability: 0.99)
            ]
        )

        let cues = SRTFormatter.cues(from: segment)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 0.2)
        XCTAssertEqual(cues[0].end, 1.2)
        XCTAssertEqual(cues[0].text, "Hello world.")
        XCTAssertEqual(cues[1].start, 1.5)
        XCTAssertEqual(cues[1].end, 2.7)
        XCTAssertEqual(cues[1].text, "How are you?")
    }

    func testWordCueGroupingFallsBackWhenWordAlignmentIsMissing() {
        let segment = TranscriptionSegment(start: 1, end: 3, text: "A complete phrase.")
        let cues = SRTFormatter.cues(from: segment)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].start, 1)
        XCTAssertEqual(cues[0].end, 3)
        XCTAssertEqual(cues[0].text, "A complete phrase.")
    }

    func testSRTCueNumberingAndTiming() {
        let result = SRTFormatter.make(entries: [
            SubtitleCue(start: 1.25, end: 2.5, text: "Hello there."),
            SubtitleCue(start: 3, end: 4.75, text: "How are you?")
        ])
        XCTAssertEqual(result, "1\n00:00:01,250 --> 00:00:02,500\nHello there.\n\n2\n00:00:03,000 --> 00:00:04,750\nHow are you?\n")
    }

    func testEmptyResultsProduceEmptyFile() {
        XCTAssertEqual(SRTFormatter.make(entries: []), "")
    }

    func testThirtyMinuteTimelineKeepsEveryCueOrderedAndBounded() {
        var source: [SubtitleCue] = []
        for index in 0..<1200 {
            let start = Float(index) * 1.5
            source.append(SubtitleCue(
                start: start,
                end: start + 1.1,
                text: "Line number \(index + 1)."
            ))
        }

        let result = SRTFormatter.normalize(source, duration: 1800)
        XCTAssertEqual(result.count, 1200)
        XCTAssertEqual(result.first?.start, 0)
        XCTAssertEqual(Double(result.last?.end ?? 0), 1799.6, accuracy: 0.001)
        XCTAssertTrue(result.allSatisfy { $0.start >= 0 && $0.end <= 1800 && $0.end > $0.start })
        for index in 1..<result.count {
            XCTAssertGreaterThanOrEqual(result[index].start, result[index - 1].end)
        }
        XCTAssertEqual(SRTFormatter.timestamp(1800), "00:30:00,000")
    }
}
