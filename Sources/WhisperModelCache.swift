import Foundation

enum WhisperModelCache {
    static func preferredVariant(
        deviceIdentifier: String,
        supportedModels: [String],
        preferredModelID: String,
        preferredVariant: String,
        fallbackVariant: String
    ) -> String {
        // WhisperKit returns every known model for an unrecognized device.
        // Require a recognized iPhone family before selecting a large model.
        let knownIPhonePrefixes = [
            "iPhone11", "iPhone12", "iPhone13", "iPhone14",
            "iPhone15", "iPhone16", "iPhone17", "iPhone18", "iPhone19"
        ]
        let isKnownIPhone = knownIPhonePrefixes.contains { deviceIdentifier.hasPrefix($0) }
        guard isKnownIPhone, supportedModels.contains(preferredModelID) else {
            return fallbackVariant
        }
        return preferredVariant
    }

    static func path(matching path: String?, variant: String) -> String? {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let normalizedVariant = variant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let expectedFolder = (normalizedVariant.hasPrefix("openai_whisper-") ||
                              normalizedVariant.hasPrefix("distil-whisper_"))
            ? normalizedVariant
            : "openai_whisper-" + normalizedVariant
        let actualFolder = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return actualFolder == expectedFolder ? path : nil
    }
}
