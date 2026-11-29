import AVFoundation
import SwiftUI

/// Cameras available for the bubble: built-in, an iPhone used as a webcam (Continuity
/// Camera) and USB cameras. The choice is stored by `uniqueID` in Preferences (`nil` =
/// the system's preferred camera) and falls back gracefully when the device is gone.
enum CameraDevices {
    enum Kind {
        case builtIn, continuity, external

        var label: LocalizedStringKey {
            switch self {
            case .builtIn: "built-in"
            case .continuity: "Continuity Camera"
            case .external: "external"
            }
        }
    }

    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
        let kind: Kind
    }

    /// Connected cameras: built-in first, then Continuity Camera, then external ones.
    static func devices() -> [Device] {
        discovered().map { Device(id: $0.uniqueID, name: $0.localizedName, kind: kind(of: $0)) }
            .sorted { (order($0.kind), $0.name) < (order($1.kind), $1.name) }
    }

    /// Camera to use: the chosen one if still connected, otherwise the system's choice.
    static func resolved(preferred: String?) -> AVCaptureDevice? {
        let devices = discovered()
        let systemDefault = AVCaptureDevice.systemPreferredCamera ?? AVCaptureDevice.default(for: .video)
        let id = CameraMath.deviceID(preferred: preferred, available: devices.map(\.uniqueID), systemDefault: systemDefault?.uniqueID)
        return devices.first { $0.uniqueID == id }
    }

    /// Camera access: asks the first time. `false` when denied or restricted.
    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    static var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    /// Explains where to allow the camera (it can't be asked twice).
    static func showDeniedHUD(recording: Bool) {
        HUD.shared.show(
            symbol: "video.slash", title: recording ? "Recording without camera" : "Shooot can't use the camera",
            detail: String(localized: "Allow Shooot in System Settings › Privacy & Security › Camera."), duration: 4
        )
    }

    private static func discovered() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .continuityCamera, .external],
            mediaType: .video, position: .unspecified
        ).devices
    }

    private static func kind(of device: AVCaptureDevice) -> Kind {
        switch device.deviceType {
        case .builtInWideAngleCamera: .builtIn
        case .continuityCamera: .continuity
        default: .external
        }
    }

    private static func order(_ kind: Kind) -> Int {
        switch kind {
        case .builtIn: 0
        case .continuity: 1
        case .external: 2
        }
    }
}
