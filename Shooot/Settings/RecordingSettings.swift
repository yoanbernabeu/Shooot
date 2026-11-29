import AVFoundation
import SwiftUI

/// Settings › Recording: video and GIF options.
struct RecordingSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var microphoneDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
    @State private var microphones: [AudioInputs.Device] = []
    @State private var keystrokesDenied = false
    @AppStorage(StudioController.openAfterRecordingKey) private var openStudioAfterRecording = false

    var body: some View {
        Form {
            Section {
                Toggle("Count down before recording", isOn: $preferences.recordCountdown)
                Toggle("Show the pointer", isOn: $preferences.recordShowCursor)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Show clicks", isOn: $preferences.recordShowClicks)
                    Text("Draws a ring where you click, in the video.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Prepare recordings for the Video studio", isOn: $preferences.recordStudioData)
                    Text("Keeps a second, clean copy of each video, with the pointer and the camera on their own tracks, so you can edit it in the studio. Uses more disk space.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Show keystrokes", isOn: showKeys)
                    Text("Records the shortcuts and special keys you press, never what you type, so the studio can show them. Needs Input Monitoring.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .disabled(!preferences.recordStudioData)
                if keystrokesDenied, preferences.recordShowKeys, preferences.recordStudioData {
                    LabeledContent {
                        Button("Open System Settings…", action: KeystrokeRecorder.openSettings)
                    } label: {
                        Label("Shooot isn't allowed to monitor the keyboard.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                Toggle("Open the Video studio after each recording", isOn: $openStudioAfterRecording)
            } header: {
                Text("Video studio")
            } footer: {
                Text("Add a background, zooms that follow your clicks and a smoother cursor. You can always open a recording in the studio from its thumbnail or the History.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                if preferences.recordMicrophone {
                    Picker("Microphone", selection: microphoneDevice) {
                        Text("System Default").tag(String?.none)
                        ForEach(microphones) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                    }
                }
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
        microphones = AudioInputs.devices()
        keystrokesDenied = !KeystrokeRecorder.isAllowed
    }

    /// Input Monitoring is requested when the option is turned on.
    private var showKeys: Binding<Bool> {
        Binding {
            preferences.recordShowKeys
        } set: { enabled in
            preferences.recordShowKeys = enabled
            if enabled { keystrokesDenied = !KeystrokeRecorder.requestAccess() }
        }
    }

    /// A chosen microphone that is unplugged shows as the system default (and is used as such).
    private var microphoneDevice: Binding<String?> {
        Binding {
            preferences.recordMicrophoneID.flatMap { id in microphones.contains { $0.id == id } ? id : nil }
        } set: {
            preferences.recordMicrophoneID = $0
        }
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
