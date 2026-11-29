import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ShortcutSettings()
                .tabItem { Label("Shortcuts", systemImage: "command") }
            RecordingSettings()
                .tabItem { Label("Recording", systemImage: "record.circle") }
            HistorySettings()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
        }
        // Fixed height: forms scroll instead of overflowing the screen.
        .frame(width: 540, height: 640)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle("Open Shooot at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if SMAppService.mainApp.status == .requiresApproval {
                    LabeledContent("Login item needs your approval") {
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Toggle("Play a sound", isOn: $preferences.playSound)
            }

            Section {
                Toggle("Annotate before sharing", isOn: $preferences.annotateBeforeSharing)
            } footer: {
                Text("Opens the editor right after each capture. Nothing is copied or saved until you click Done — useful when you hide personal information.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("After a capture") {
                Toggle("Copy to clipboard", isOn: $preferences.copyToClipboard)
                Toggle("Save to folder", isOn: $preferences.saveToFolder)
                if preferences.saveToFolder {
                    LabeledContent("Folder") {
                        HStack(spacing: 8) {
                            Text(verbatim: CaptureOutput.friendlyPath(preferences.saveFolder))
                                .foregroundStyle(.secondary)
                            Button("Choose…", action: chooseFolder)
                        }
                    }
                }
                Toggle("Show preview in the corner", isOn: $preferences.showOverlay)
                if preferences.showOverlay {
                    Picker("Position", selection: $preferences.overlayPosition) {
                        ForEach(OverlayPosition.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Close preview", selection: $preferences.overlayAutoClose) {
                        ForEach(AutoClose.allCases) { Text($0.label).tag($0) }
                    }
                }
            }

            Section("Capture") {
                Toggle("Show magnifier", isOn: $preferences.showMagnifier)
                Toggle("Keep window shadow", isOn: $preferences.windowShadow)
                Toggle("Hide desktop icons", isOn: $preferences.hideDesktopIcons)
                Toggle("Adjust the area before capturing", isOn: $preferences.confirmSelection)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fixed sizes in pixels (press F during a selection)")
                    TextEditor(text: $preferences.areaPresets)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 64)
                        .scrollContentBackground(.hidden)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            Section {
                Picker("Default format", selection: $preferences.colorFormat) {
                    ForEach(ColorFormat.allCases) { format in
                        Text(verbatim: Self.colorExample.formatted(format)).tag(format)
                    }
                }
            } header: {
                Text("Colour picker")
            } footer: {
                Text("Press Tab while picking to switch format, and the arrow keys to move by one pixel. Colours are copied in sRGB.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Format", selection: $preferences.exportFormat) {
                    ForEach(ExportFormat.allCases) { Text(verbatim: $0.label).tag($0) }
                }
                Picker("Size", selection: $preferences.exportScale) {
                    ForEach(ExportScale.allCases) { Text($0.label).tag($0) }
                }
                DisclosureGroup("Advanced") {
                LabeledContent("Maximum width") {
                    HStack(spacing: 6) {
                        TextField("", value: Binding<Int?>(
                            get: { preferences.exportWidth > 0 ? preferences.exportWidth : nil },
                            set: { preferences.exportWidth = max(0, $0 ?? 0) }
                        ), format: .number.grouping(.never), prompt: Text("Original"))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                        Text(verbatim: "px").foregroundStyle(.secondary)
                    }
                }
                TextField("File name", text: $preferences.fileNameTemplate, prompt: Text(verbatim: Preferences.defaultFileNameTemplate))
                }
            } header: {
                Text("Files")
            } footer: {
                Text("Use {date}, {time}, {n} (number of the day), {kind}, {app} and {window} in the file name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Editor") {
                Toggle("Show tool names", isOn: $preferences.showToolLabels)
            }
        }
        .formStyle(.grouped)
    }

    /// Signal yellow, to preview each colour format.
    private static let colorExample = SRGBColor(red: 1, green: 210.0 / 255, blue: 64.0 / 255)

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.saveFolder
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK, let url = panel.url {
            preferences.saveFolder = url
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutSettings: View {
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent {
                        ShortcutRecorder(
                            shortcut: Binding(
                                get: { preferences.shortcuts[action] },
                                set: { newValue in
                                    var shortcuts = preferences.shortcuts
                                    // A shortcut can only serve one action: remove it from the others.
                                    if let newValue {
                                        for (other, existing) in shortcuts where other != action && existing == newValue {
                                            shortcuts[other] = nil
                                        }
                                    }
                                    shortcuts[action] = newValue
                                    preferences.shortcuts = shortcuts
                                }
                            ),
                            isUnavailable: preferences.unavailableShortcuts.contains(action)
                        )
                    } label: {
                        Text(action.label)
                    }
                }
            } footer: {
                HStack {
                    Text("Click a shortcut, then press the new keys. Delete removes it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { preferences.shortcuts = ShortcutAction.defaults }
                        .controlSize(.small)
                }
            }

            Section("During a selection") {
                LabeledContent("Switch between area and window") { KeyHint(String(localized: "Space")) }
                LabeledContent("Square selection") { KeyHint("⇧") }
                LabeledContent("Move the selection") { KeyHint(String(localized: "Hold Space")) }
                LabeledContent("Cancel") { KeyHint(String(localized: "Esc")) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct KeyHint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(Theme.readout(13))
            .foregroundStyle(.secondary)
    }
}

/// Button that records the next key combination.
private struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    var isUnavailable = false
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button(action: toggle) {
            Group {
                if isRecording {
                    Text("Type shortcut…")
                        .foregroundStyle(.secondary)
                } else if let shortcut {
                    HStack(spacing: 6) {
                        Text(verbatim: shortcut.display)
                            .font(Theme.readout(13))
                        if isUnavailable {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                } else {
                    Text("None")
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(minWidth: 96)
        }
        .buttonStyle(.bordered)
        .help(isUnavailable ? Text("This shortcut is used by another app or reserved by macOS.") : Text(""))
        .tint(isRecording ? .accentColor : nil)
        .onDisappear(perform: stop)
    }

    private func toggle() {
        isRecording ? stop() : start()
    }

    private func start() {
        isRecording = true
        NotificationCenter.default.post(name: .shortcutRecordingDidChange, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                switch Int(event.keyCode) {
                case 53: // escape: cancels
                    stop()
                case 51, 117: // delete: removes the shortcut
                    shortcut = nil
                    stop()
                default:
                    if let recorded = Shortcut(event: event) {
                        shortcut = recorded
                        stop()
                    } else {
                        NSSound.beep()
                    }
                }
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let wasRecording = isRecording
        isRecording = false
        if wasRecording { NotificationCenter.default.post(name: .shortcutRecordingDidChange, object: false) }
    }
}

// MARK: - History

private struct HistorySettings: View {
    @Bindable private var preferences = Preferences.shared
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Picker("Keep captures", selection: $preferences.historyRetention) {
                    ForEach(Retention.allCases) { Text($0.label).tag($0) }
                }
                .onChange(of: preferences.historyRetention) { CaptureStore.shared.purgeExpired() }
                Toggle("Make text in captures searchable", isOn: $preferences.recognizeText)
                Toggle("Apply redactions permanently", isOn: $preferences.bakeRedactions)
                Toggle("Hide personal info automatically when annotating first", isOn: $preferences.autoRedact)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your own sensitive terms")
                    TextEditor(text: $preferences.customSensitiveTerms)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 64)
                        .scrollContentBackground(.hidden)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    Text("One per line, e.g. a customer ID or an internal host. Start with re: for a regular expression.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !preferences.bakeRedactions {
                    Label("The unredacted original stays in your history.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                LabeledContent("Captures") {
                    Text(verbatim: "\(CaptureStore.shared.items.count)")
                        .font(Theme.readout(13))
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Annotated captures are never removed automatically. Text recognition runs entirely on your Mac. With permanent redactions, hidden areas are also removed from the stored original and from search.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .disabled(CaptureStore.shared.items.isEmpty)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear the whole history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { CaptureStore.shared.deleteAll() }
        } message: {
            Text("Files saved in your captures folder are kept.")
        }
    }
}
