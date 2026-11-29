import AVFoundation
import SwiftUI

/// Settings › Recording: video and GIF options.
struct RecordingSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var microphoneDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied

    var body: some View {
        Form {
            Section {
                Toggle("Count down before recording", isOn: $preferences.recordCountdown)
                Toggle("Show the pointer", isOn: $preferences.recordShowCursor)
                Toggle("Highlight clicks", isOn: $preferences.recordShowClicks)
            } footer: {
                Text("Press the recording shortcut again, or click the timer in the menu bar, to stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Video") {
                Picker("Frame rate", selection: $preferences.recordFrameRate) {
                    Text(verbatim: "30 fps").tag(30)
                    Text(verbatim: "60 fps").tag(60)
                }
                Picker("Codec", selection: $preferences.recordCodec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }
            }

            Section {
                Picker("Maximum width", selection: $preferences.gifSize) {
                    ForEach(GIFSize.allCases) { Text(verbatim: "\($0.rawValue) px").tag($0) }
                }
            } header: {
                Text("GIF")
            } footer: {
                Text("GIFs play at 15 frames per second, without sound.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Record system audio", isOn: $preferences.recordSystemAudio)
                Toggle("Record microphone", isOn: microphone)
                if microphoneDenied {
                    LabeledContent {
                        Button("Open System Settings…", action: openMicrophoneSettings)
                    } label: {
                        Label("Shooot isn't allowed to use the microphone.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Sound")
            } footer: {
                Text("Sound is recorded in videos only. Everything stays on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // The permission can change in System Settings while this window stays open.
        .onAppear(perform: refreshMicrophoneStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMicrophoneStatus()
        }
    }

    private func refreshMicrophoneStatus() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneDenied = status == .denied || status == .restricted
    }

    /// The microphone permission is only requested when the option is turned on.
    private var microphone: Binding<Bool> {
        Binding {
            preferences.recordMicrophone
        } set: { enabled in
            guard enabled else { return preferences.recordMicrophone = false }
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                preferences.recordMicrophone = true
            case .notDetermined:
                Task {
                    let granted = await AVCaptureDevice.requestAccess(for: .audio)
                    Preferences.shared.recordMicrophone = granted
                    microphoneDenied = !granted
                }
            default:
                microphoneDenied = true
            }
        }
    }

    private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension VideoCodec {
    var label: LocalizedStringKey {
        switch self {
        case .h264: "H.264 (most compatible)"
        case .hevc: "HEVC (smaller files)"
        }
    }
}
