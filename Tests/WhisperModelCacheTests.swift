import XCTest

final class WhisperModelCacheTests: XCTestCase {
    func testMatchesExactMultilingualMediumFolder() {
        let path = "/Library/Caches/whisperkit/openai_whisper-medium"
        XCTAssertEqual(WhisperModelCache.path(matching: path, variant: "medium"), path)
    }

    func testRejectsEnglishOnlySmallModelForMultilingualSmall() {
        XCTAssertNil(
            WhisperModelCache.path(
                matching: "/Library/Caches/whisperkit/openai_whisper-small.en",
                variant: "small"
            )
        )
    }

    func testRejectsDifferentModelVariant() {
        XCTAssertNil(
            WhisperModelCache.path(
                matching: "/Library/Caches/whisperkit/openai_whisper-small",
                variant: "medium"
            )
        )
    }

    func testRejectsPathContainingModelNameAsSubstringOnly() {
        XCTAssertNil(
            WhisperModelCache.path(
                matching: "/Library/Caches/whisperkit/old-openai_whisper-medium-backup",
                variant: "medium"
            )
        )
    }

    func testRejectsNilOrEmptyPath() {
        XCTAssertNil(WhisperModelCache.path(matching: nil, variant: "medium"))
        XCTAssertNil(WhisperModelCache.path(matching: "  ", variant: "medium"))
    }
}
