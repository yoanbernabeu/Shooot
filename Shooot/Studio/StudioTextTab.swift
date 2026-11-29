import SwiftUI

/// Inspector › Text: on-device captions (generate, edit, style) and the keystroke overlay.
struct StudioTextTab: View {
    let document: StudioDocument
    private var bind: EditBinding { EditBinding(document: document) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            CaptionsSection(document: document)
            StudioDivider()
            keystrokes
        }
        .task { await document.captionGenerator.loadLocales() }
    }

    // MARK: - Keystrokes

    @ViewBuilder
    private var keystrokes: some View {
        if document.hasKeystrokes {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: bind.toggle(\.keystrokes.visible, String(localized: "Show Keystrokes"))) { StudioSectionTitle(title: "Keystrokes") }
                    .toggleStyle(StudioSwitchStyle())
                Group {
                    StudioRow(label: "Size") {
                        OverlaySizePicker(selection: bind.choice(\.keystrokes.size, String(localized: "Change Keystroke Size")))
                    }
                    StudioRow(label: "Position") {
                        OverlayPositionPicker(selection: bind.choice(\.keystrokes.position, String(localized: "Move Keystrokes")))
                    }
                    Toggle(isOn: bind.toggle(\.keystrokes.showTyping, String(localized: "Change Typing Badge"))) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show typing").font(.system(size: 12))
                            Text("A discreet “typing…” badge while you type. What you typed was never recorded.")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(StudioSwitchStyle())
                    if case let .keystroke(index) = document.selection, document.events.keys.indices.contains(index) {
                        selectedKeystroke(index)
                    }
                    if !document.edit.keystrokes.hidden.isEmpty {
                        Button("Show All Keystrokes (\(document.edit.keystrokes.hidden.count) hidden)") { document.showAllKeystrokes() }
                            .buttonStyle(StudioOutlineButtonStyle())
                    }
                }
                .disabled(!document.edit.keystrokes.visible)
                .opacity(document.edit.keystrokes.visible ? 1 : 0.4)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                StudioSectionTitle(title: "Keystrokes")
                Text("No keystrokes in this recording. Turn on Show keystrokes in the recording bar to show your shortcuts, never what you type.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func selectedKeystroke(_ index: Int) -> some View {
        let key = document.events.keys[index]
        return HStack(spacing: 8) {
            Text(verbatim: key.kind == .typing ? String(localized: "typing…") : key.label)
                .font(Theme.readout(12, .semibold))
                .foregroundStyle(Theme.signal)
            Text(verbatim: StudioTimecode.precise(document.timeline.nearestOutputTime(forSource: key.t)))
                .font(Theme.readout(11, .regular))
                .foregroundStyle(.white.opacity(0.5))
            Spacer()
            Button("Hide") { document.hideKeystroke(index) }
                .buttonStyle(StudioOutlineButtonStyle(height: 22))
        }
    }
}

// MARK: - Captions

private struct CaptionsSection: View {
    let document: StudioDocument
    private var bind: EditBinding { EditBinding(document: document) }
    private var generator: CaptionGenerator { document.captionGenerator }

    var body: some View {
        let captions = document.edit.captions
        VStack(alignment: .leading, spacing: 12) {
            if captions.segments.isEmpty {
                StudioSectionTitle(title: "Captions")
                Text("Transcribed on this Mac: the sound never leaves it. Nothing is transcribed until you ask.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle(isOn: bind.toggle(\.captions.visible, String(localized: "Show Captions"))) { StudioSectionTitle(title: "Captions") }
                    .toggleStyle(StudioSwitchStyle())
            }
            if !generator.isAvailable {
                note("On-device transcription isn't available on this Mac.")
            } else if !document.hasAudio {
                note("This recording has no sound to transcribe.")
            } else if generator.isRunning {
                progress
            } else {
                generate(again: !captions.segments.isEmpty)
            }
            if !captions.segments.isEmpty {
                Group {
                    StudioRow(label: "Size") {
                        OverlaySizePicker(selection: bind.choice(\.captions.size, String(localized: "Change Caption Size")))
                    }
                    StudioRow(label: "Position") {
                        OverlayPositionPicker(selection: bind.choice(\.captions.position, String(localized: "Move Captions")))
                    }
                    CaptionList(document: document)
                }
                .disabled(!captions.visible)
                .opacity(captions.visible ? 1 : 0.4)
            }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func generate(again: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            StudioRow(label: "Language") {
                Menu {
                    ForEach(generator.locales, id: \.self) { locale in
                        Button(CaptionTranscriber.displayName(locale)) { generator.localeID = locale.identifier(.bcp47) }
                    }
                } label: {
                    Text(verbatim: generator.locale.map(CaptionTranscriber.displayName) ?? "—")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.86))
                }
                .menuStyle(.button)
                .menuIndicator(.visible)
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(generator.locales.isEmpty)
            }
            Button(again ? "Generate Again" : "Generate Captions") { document.generateCaptions() }
                .buttonStyle(StudioOutlineButtonStyle(fill: true))
                .disabled(generator.locale == nil)
                .help(again ? Text("Replaces the captions with a new transcription") : Text("Transcribes the recording's sound on this Mac"))
        }
    }

    private var progress: some View {
        let (label, value): (Text, Double?) = switch generator.state {
        case .idle, .preparing: (Text("Preparing…"), nil)
        case let .downloading(value): (Text("Downloading the language model…"), value)
        case let .transcribing(value): (Text("Transcribing…"), value)
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                label.font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                Spacer()
                if let value {
                    Text(verbatim: "\(Int((value * 100).rounded())) %").font(Theme.readout(11)).foregroundStyle(.white.opacity(0.86))
                }
            }
            HStack(spacing: 8) {
                ProgressView(value: value ?? 0)
                    .progressViewStyle(.linear)
                    .tint(.white.opacity(0.8))
                Button("Cancel") { generator.cancel() }
                    .buttonStyle(StudioOutlineButtonStyle(height: 22))
            }
        }
    }
}

/// The captions, editable in place: text, start and end nudges, delete.
private struct CaptionList: View {
    let document: StudioDocument

    var body: some View {
        ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(document.edit.captions.segments) { caption in
                    CaptionRow(document: document, caption: caption, selected: document.selection == .caption(caption.id))
                        .id(caption.id)
                }
            }
            .onChange(of: document.selection) { _, selection in
                guard case let .caption(id) = selection else { return }
                withAnimation(Motion.reduced ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

private struct CaptionRow: View {
    let document: StudioDocument
    let caption: StudioEdit.Caption
    let selected: Bool

    @State private var draft = ""
    @FocusState private var focused: Bool

    private static let nudge = 0.1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                edge(leading: true)
                Text(verbatim: "→").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
                edge(leading: false)
                Spacer(minLength: 4)
                Button { document.deleteCaption(caption.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Delete this caption"))
                .accessibilityLabel(Text("Delete Caption"))
            }
            TextField("Caption", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(1...3)
                .focused($focused)
                .onSubmit(commit)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(selected ? 0.08 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? Theme.signal : .white.opacity(0.08), lineWidth: selected ? 1.5 : 1))
        .contentShape(Rectangle())
        .onTapGesture {
            document.selectCaption(caption.id)
            document.seek(source: caption.start)
        }
        .onAppear { draft = caption.text }
        .onChange(of: caption.text) { _, text in if !focused { draft = text } }
        .onChange(of: focused) { _, isFocused in
            if isFocused { document.selectCaption(caption.id) } else { commit() }
        }
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != caption.text else { return }
        if text.isEmpty {
            draft = caption.text
        } else {
            document.setCaptionText(caption.id, text)
        }
    }

    /// A timecode (output time) with buttons moving it by a tenth of a second.
    private func edge(leading: Bool) -> some View {
        let time = leading ? caption.start : caption.end
        return HStack(spacing: 0) {
            nudgeButton(symbol: "chevron.left", label: leading ? "Start earlier" : "End earlier") {
                document.nudgeCaption(caption.id, leading: leading, by: -Self.nudge)
            }
            Text(verbatim: StudioTimecode.precise(document.timeline.nearestOutputTime(forSource: time)))
                .font(Theme.readout(11, .regular))
                .foregroundStyle(.white.opacity(selected ? 0.86 : 0.55))
            nudgeButton(symbol: "chevron.right", label: leading ? "Start later" : "End later") {
                document.nudgeCaption(caption.id, leading: leading, by: Self.nudge)
            }
        }
    }

    private func nudgeButton(symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 14, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Pickers

private struct OverlaySizePicker: View {
    @Binding var selection: StudioEdit.OverlaySize

    var body: some View {
        StudioSegmented(options: [
            (StudioEdit.OverlaySize.small, Text(verbatim: "S")),
            (.medium, Text(verbatim: "M")),
            (.large, Text(verbatim: "L")),
        ], selection: $selection, readout: true)
    }
}

private struct OverlayPositionPicker: View {
    @Binding var selection: StudioEdit.OverlayPosition

    var body: some View {
        StudioSegmented(options: [
            (StudioEdit.OverlayPosition.bottom, Text("Bottom")),
            (.top, Text("Top")),
        ], selection: $selection)
    }
}
