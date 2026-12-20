import XCTest
@testable import SubForge

final class SRTFormatterTests: XCTestCase {
    func testTimestampFormatting() {
        XCTAssertEqual(SRTFormatter.timestamp(3661.234), "01:01:01,234")
    }

    func testSRTCueNumberingAndTiming() {
        let cues = [
            SubtitleCue(start: 1.25, end: 2.5, text: "Hello there."),
            SubtitleCue(start: 3, end: 4.75, text: "How are you?")
        ]
        let result = SRTFormatter.make(entries: cues)
        XCTAssertEqual(result, "1\n00:00:01,250 --> 00:00:02,500\nHello there.\n\n2\n00:00:03,000 --> 00:00:04,750\nHow are you?\n")
    }

    func testEmptyResultsProduceEmptyFile() {
        XCTAssertEqual(SRTFormatter.make(entries: []), "")
    }
}
