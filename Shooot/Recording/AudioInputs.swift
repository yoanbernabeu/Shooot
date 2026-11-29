import AVFoundation

/// Microphones available for a recording. The choice is stored by `uniqueID` in
/// Preferences (`nil` = the system default) and falls back to the default when the
/// device is gone.
enum AudioInputs {
    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// Connected microphones, the system default first.
    static func devices() -> [Device] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        return session.devices
            .map { Device(id: $0.uniqueID, name: $0.localizedName) }
            .sorted { ($0.id == defaultID ? 0 : 1, $0.name) < ($1.id == defaultID ? 0 : 1, $1.name) }
    }

    /// Device to record: the chosen one if still connected, otherwise the system default.
    static func resolvedID(preferred: String?) -> String? {
        RecordingMath.microphoneID(
            preferred: preferred,
            available: devices().map(\.id),
            systemDefault: AVCaptureDevice.default(for: .audio)?.uniqueID
        )
    }

    /// Name of the microphone that will be used (tooltips, Settings).
    static func name(preferred: String?) -> String? {
        let id = resolvedID(preferred: preferred)
        return devices().first { $0.id == id }?.name
    }
}
