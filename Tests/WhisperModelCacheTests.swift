import XCTest

final class WhisperModelCacheTests: XCTestCase {
    func testPrefersQuantizedLargeV3WhenTheDeviceSupportsIt() {
        let modelID = "openai_whisper-large-v3-v20240930_626MB"
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone16,1",
                supportedModels: ["openai_whisper-base", modelID],
                preferredModelID: modelID,
                preferredVariant: "large-v3-v20240930_626MB",
                fallbackVariant: "base"
            ),
            "large-v3-v20240930_626MB"
        )
    }

    func testUsesBaseOnDevicesThatDoNotSupportQuantizedLargeV3() {
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone13,2",
                supportedModels: ["openai_whisper-tiny", "openai_whisper-base", "openai_whisper-small"],
                preferredModelID: "openai_whisper-large-v3-v20240930_626MB",
                preferredVariant: "large-v3-v20240930_626MB",
                fallbackVariant: "base"
            ),
            "base"
        )
    }

    func testUsesBaseForUnknownDeviceEvenWhenFallbackListContainsLargeModels() {
        let modelID = "openai_whisper-large-v3-v20240930_626MB"
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone20,1",
                supportedModels: [modelID, "openai_whisper-base"],
                preferredModelID: modelID,
                preferredVariant: "large-v3-v20240930_626MB",
                fallbackVariant: "base"
            ),
            "base"
        )
    }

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


    func testMatchesExactOfflineLargeV3Folder() {
        let path = "/Applications/SubForge.app/Models/openai_whisper-large-v3-v20240930_626MB"
        XCTAssertEqual(
            WhisperModelCache.path(matching: path, variant: "large-v3-v20240930_626MB"),
            path
        )
    }

    func testMatchesExactMultilingualBaseFallbackFolder() {
        let path = "/Applications/SubForge.app/Models/openai_whisper-base"
        XCTAssertEqual(WhisperModelCache.path(matching: path, variant: "base"), path)
    }

    func testRejectsNilOrEmptyPath() {
        XCTAssertNil(WhisperModelCache.path(matching: nil, variant: "medium"))
        XCTAssertNil(WhisperModelCache.path(matching: "  ", variant: "medium"))
    }
}
