import XCTest

final class WhisperModelCacheTests: XCTestCase {
    func testPrefersEnglishDistilLargeV3WhenTheDeviceSupportsIt() {
        let modelID = "distil-whisper_distil-large-v3_594MB"
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone16,1",
                supportedModels: ["openai_whisper-base", modelID],
                preferredModelID: modelID,
                preferredVariant: "distil-whisper_distil-large-v3_594MB",
                fallbackVariant: "unsupported"
            ),
            "distil-whisper_distil-large-v3_594MB"
        )
    }

    func testRejectsEnglishDistilLargeV3OnUnsupportedDevices() {
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone13,2",
                supportedModels: ["openai_whisper-tiny", "openai_whisper-base", "openai_whisper-small"],
                preferredModelID: "distil-whisper_distil-large-v3_594MB",
                preferredVariant: "distil-whisper_distil-large-v3_594MB",
                fallbackVariant: "unsupported"
            ),
            "unsupported"
        )
    }

    func testRejectsEnglishDistilLargeV3OnUnknownDevices() {
        let modelID = "distil-whisper_distil-large-v3_594MB"
        XCTAssertEqual(
            WhisperModelCache.preferredVariant(
                deviceIdentifier: "iPhone20,1",
                supportedModels: [modelID, "openai_whisper-base"],
                preferredModelID: modelID,
                preferredVariant: "distil-whisper_distil-large-v3_594MB",
                fallbackVariant: "unsupported"
            ),
            "unsupported"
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


    func testRejectsOldLargeV3CachedPathWhenEnglishDistilIsRequired() {
        XCTAssertNil(
            WhisperModelCache.path(
                matching: "/Applications/SubForge.app/Models/openai_whisper-large-v3_947MB",
                variant: "distil-whisper_distil-large-v3_594MB"
            )
        )
    }

    func testMatchesExactOfflineDistilLargeV3Folder() {
        let path = "/Applications/SubForge.app/Models/distil-whisper_distil-large-v3_594MB"
        XCTAssertEqual(
            WhisperModelCache.path(matching: path, variant: "distil-whisper_distil-large-v3_594MB"),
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
