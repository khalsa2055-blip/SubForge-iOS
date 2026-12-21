import Foundation

enum WhisperModelCache {
    static func preferredVariant(
        supportedModels: [String],
        preferredModelID: String,
        preferredVariant: String,
        fallbackVariant: String
    ) -> String {
        supportedModels.contains(preferredModelID) ? preferredVariant : fallbackVariant
    }

    static func path(matching path: String?, variant: String) -> String? {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let expectedFolder = "openai_whisper-" + variant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actualFolder = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return actualFolder == expectedFolder ? path : nil
    }
}
