import XCTest
@testable import SubForge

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

    func testWhitespaceIsNormalized() {
        XCTAssertEqual(SRTFormatter.cleanText("  Hello   there. \\n"), "Hello there.")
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

    func testSRTCueNumberingAndTiming() {
        let result = SRTFormatter.make(entries: [
            SubtitleCue(start: 1.25, end: 2.5, text: "Hello there."),
            SubtitleCue(start: 3, end: 4.75, text: "How are you?")
        ])
        XCTAssertEqual(result, "1\\n00:00:01,250 --> 00:00:02,500\\nHello there.\\n\\n2\\n00:00:03,000 --> 00:00:04,750\\nHow are you?\\n")
    }

    func testEmptyResultsProduceEmptyFile() {
        XCTAssertEqual(SRTFormatter.make(entries: []), "")
    }
}
