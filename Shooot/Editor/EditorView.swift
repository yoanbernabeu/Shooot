import AppKit
import SwiftUI

/// Editor chrome: floating toolbar, contextual settings, final actions.
struct EditorView: View {
    @Bindable var document: AnnotationDocument
    let canvas: EditorCanvasView
    let onCopy: () -> Void
    let onSaveAs: () -> Void
    let onShare: () -> Void
    let onDone: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            CanvasHost(canvas: canvas)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                ZStack {
                    toolbar
                    HStack {
                        Spacer()
                        historyControls
                    }
                }
                inspector
                Spacer()
                actionBar
            }
            .padding(.top, 10)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 900, minHeight: 540)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 2) {
            ForEach(Array(Tool.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 0.5, height: 18)
                        .padding(.horizontal, 5)
                }
                ForEach(group) { tool in
                    ToolButton(
                        tool: tool,
                        symbol: tool == .redact ? document.redactionMode.symbol : tool.symbol,
                        isActive: document.tool == tool,
                        showsLabel: Preferences.shared.showToolLabels
                    ) {
                        document.tool = tool
                    }
                }
            }
        }
        .padding(4)
        .panelBackground()
    }

    private var historyControls: some View {
        HStack(spacing: 2) {
            if document.zoom != 1 {
                Button { document.zoom = 1; document.pan = .zero } label: {
                    Text(verbatim: "\(Int((document.displayedScale * 100).rounded())) %")
                        .font(Theme.readout(12, .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Fit to window (⌘0)"))
            }
            IconButton(symbol: "arrow.uturn.backward", label: "Undo", hint: document.undoActionName.map { "Undo \($0)" }) { document.undo() }
                .disabled(!document.canUndo)
            IconButton(symbol: "arrow.uturn.forward", label: "Redo", hint: document.redoActionName.map { "Redo \($0)" }) { document.redo() }
                .disabled(!document.canRedo)
        }
        .padding(4)
        .panelBackground()
    }

    // MARK: Contextual settings

    @ViewBuilder
    private var inspector: some View {
        Group {
            if document.showsStyleControls {
                styleControls
            } else if document.tool == .redact {
                redactionControls
            } else if document.tool == .erase {
                eraseControls
            } else if document.tool == .background {
                backgroundControls
            } else if document.tool == .crop {
                cropControls
            }
        }
        .animation(.easeOut(duration: 0.12), value: document.tool)
    }

    /// Crop: rotation, flip, reset.
    private var cropControls: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "rotate.left", label: "Rotate Left", hint: "Rotate Left (⇧⌘R)") { document.apply(.rotateCounterclockwise) }
            IconButton(symbol: "rotate.right", label: "Rotate Right", hint: "Rotate Right (⌘R)") { document.apply(.rotateClockwise) }
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18).padding(.horizontal, 5)
            IconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Flip Horizontal") {
                document.apply(.flipHorizontal)
            }
            IconButton(symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", label: "Flip Vertical") {
                document.apply(.flipVertical)
            }
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18).padding(.horizontal, 5)
            IconButton(symbol: "viewfinder", label: "Auto-balance", hint: "Auto-balance (⇧⌘B)") { document.performAutoBalance() }
            if document.cropRect != nil {
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18).padding(.horizontal, 5)
                Button("Reset Crop") { document.resetCrop() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8)
            }
        }
        .padding(4)
        .panelBackground()
    }

    private var styleControls: some View {
        let active = document.activeStyle
        return HStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(AnnotationColor.allCases) { color in
                    ColorSwatch(color: color, isSelected: active.customColor == nil && active.color == color) {
                        document.setColor(color)
                    }
                }
                CustomColorButton(color: active.customColor, owner: ObjectIdentifier(document), onOpen: {
                    if document.selected?.usesStyle == true { document.checkpoint() }
                }) { color in
                    let rgb = RGBColor(color)
                    document.updateStyle(recordUndo: false) { $0.customColor = rgb }
                }
            }
            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 0.5, height: 18)
            HStack(spacing: 2) {
                ForEach(StrokeWidth.allCases) { width in
                    WidthButton(width: width, isSelected: active.width == width) {
                        document.setWidth(width)
                    }
                }
            }
            if isTextContext {
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18)
                CompactSlider(symbol: "textformat.size", label: "Text size", value: Binding(
                    get: { AnnotationRenderer.fontSize(document.activeStyle) },
                    set: { value in document.updateStyle(recordUndo: false) { $0.textSize = value.rounded() } }
                ), range: 10...96, format: { "\(Int($0))" }, onEditingChanged: { editing in
                    if editing, document.selected?.usesStyle == true { document.checkpoint() }
                })
                ToggleChip(symbol: "capsule.fill", label: "Pill", isOn: active.textPill == true) {
                    document.updateStyle { $0.textPill = !($0.textPill ?? false) }
                }
            }
            if isCounterContext {
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18)
                ToggleChip(symbol: active.counterLetters == true ? "a.circle" : "1.circle", label: active.counterLetters == true ? "A B C" : "1 2 3", isOn: active.counterLetters == true) {
                    document.updateStyle { $0.counterLetters = !($0.counterLetters ?? false) }
                }
                Stepper(value: $document.counterStart, in: 1...999) {
                    Text(verbatim: "\(document.counterStart)").font(Theme.readout(12, .medium)).foregroundStyle(.white.opacity(0.8))
                }
                .controlSize(.mini)
                .help(Text("First number"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .panelBackground()
    }

    private var isTextContext: Bool {
        if document.tool == .text { return true }
        if case .text = document.selected?.kind { return true }
        return false
    }

    private var isCounterContext: Bool {
        if document.tool == .counter { return true }
        if case .counter = document.selected?.kind { return true }
        return false
    }

    private var redactionControls: some View {
        HStack(spacing: 2) {
            Button {
                Task {
                    let count = await document.redactSensitiveText()
                    HUD.shared.show(
                        symbol: "eye.slash",
                        title: count == 0 ? "No personal info found" : "\(count) areas hidden",
                        detail: count == 0 ? nil : String(localized: "Check the result before sharing.")
                    )
                }
            } label: {
                Label("Hide personal info", systemImage: "wand.and.sparkles.inverse")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.08)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Finds names, addresses, emails, phone, card, IBAN and ID numbers, IP addresses and tokens, and covers them with a black rectangle."))
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18).padding(.horizontal, 6)
            ForEach(RedactionMode.allCases) { mode in
                Button {
                    document.redactionMode = mode
                } label: {
                    Label(mode.label, systemImage: mode.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(document.redactionMode == mode ? Theme.signal : .white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white.opacity(document.redactionMode == mode ? 0.1 : 0))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .panelBackground()
    }

    /// Eraser: brush size, and the one-click background removal.
    private var eraseControls: some View {
        HStack(spacing: 2) {
            Button {
                Task { await Self.removeBackground(document) }
            } label: {
                Label("Remove background", systemImage: "person.and.background.dotted")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.08)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(document.retouchActivity != nil)
            .help(Text("Isolates the main subject (a person, a product, a logo) and makes the rest transparent, on your Mac.  ⇧E"))
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18).padding(.horizontal, 8)
            CompactSlider(symbol: "circle.dashed", label: "Brush size", value: Binding(
                get: { document.eraseBrushSize },
                set: { document.eraseBrushSize = $0.rounded() }
            ), range: AnnotationDocument.eraseBrushRange, format: { "\(Int($0))" }, onEditingChanged: { _ in })
            .help(Text("Brush size  [ ]"))
            .padding(.trailing, 6)
        }
        .padding(4)
        .panelBackground()
    }

    /// Runs “Remove background”; says so quietly when there is no subject.
    static func removeBackground(_ document: AnnotationDocument) async {
        let found = await document.removeBackground()
        if !found {
            HUD.shared.show(symbol: "person.and.background.dotted", title: "No subject found")
        }
    }

    private var backgroundControls: some View {
        let style = document.background ?? BackgroundStyle()
        func binding<Value>(_ keyPath: WritableKeyPath<BackgroundStyle, Value>) -> Binding<Value> {
            Binding(
                get: { (document.background ?? BackgroundStyle())[keyPath: keyPath] },
                set: { value in
                    var updated = document.background ?? BackgroundStyle()
                    updated[keyPath: keyPath] = value
                    document.setBackground(updated, recordUndo: false)
                }
            )
        }
        let beginEdit: (Bool) -> Void = { editing in if editing { document.checkpoint() } }

        return HStack(spacing: 12) {
            IconButton(symbol: "viewfinder", label: "Auto-balance", hint: "Auto-balance (⇧⌘B)") { document.performAutoBalance() }
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18)
            HStack(spacing: 5) {
                BackgroundSwatch(preset: nil, isSelected: document.background == nil) {
                    document.setBackground(nil)
                }
                ForEach(BackgroundPreset.allCases) { preset in
                    BackgroundSwatch(preset: preset, sampled: document.sampledEdgeColor,
                                     backdrop: preset == .blurred ? document.blurredBackdrop : nil, isSelected: document.background?.customColor == nil && document.background?.preset == preset) {
                        var updated = document.background ?? BackgroundStyle()
                        updated.preset = preset
                        updated.customColor = nil
                        document.setBackground(updated)
                    }
                }
                // Custom color: opens the macOS color panel (with its eyedropper).
                CustomColorButton(color: document.background?.customColor, owner: ObjectIdentifier(document), onOpen: { document.checkpoint() }) { color in
                    var updated = document.background ?? BackgroundStyle()
                    updated.customColor = RGBColor(color)
                    document.setBackground(updated, recordUndo: false)
                }
            }
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18)
            Group {
                CompactSlider(symbol: "square.dashed.inset.filled", label: "Padding", value: binding(\.padding), range: 0...160, format: { "\(Int($0))" }, onEditingChanged: beginEdit)
                Button {
                    var updated = document.background ?? BackgroundStyle()
                    updated.scalesPadding.toggle()
                    document.setBackground(updated)
                } label: {
                    Image(systemName: style.scalesPadding ? "arrow.up.left.and.arrow.down.right" : "lock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(style.scalesPadding ? .white.opacity(0.75) : Theme.signal)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(style.scalesPadding ? Text("Padding scales with the capture. Click to keep it fixed.") : Text("Fixed padding, identical on every capture. Click to scale it."))
                CompactSlider(symbol: "app", label: "Corner radius", value: binding(\.cornerRadius), range: 0...28, format: { "\(Int($0))" }, onEditingChanged: beginEdit)
                CompactSlider(symbol: "shadow", label: "Shadow", value: binding(\.shadow), range: 0...1, format: { "\(Int($0 * 100))%" }, onEditingChanged: beginEdit)
            }
            .disabled(document.background == nil)
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 18)
            Menu {
                Section("Exact size") {
                    ForEach(ExactSize.all, id: \.name) { preset in
                        Button {
                            var updated = document.background ?? BackgroundStyle()
                            updated.exportPixelSize = preset.size
                            document.setBackground(updated)
                        } label: {
                            Text(verbatim: "\(preset.name)  \(Int(preset.size.width))×\(Int(preset.size.height))")
                        }
                    }
                }
                Divider()
                ForEach(AspectRatio.allCases) { aspect in
                    Button {
                        var updated = document.background ?? BackgroundStyle()
                        updated.aspect = aspect
                        updated.exportPixelSize = nil
                        document.setBackground(updated)
                    } label: {
                        if style.aspect == aspect {
                            Label(aspect.title, systemImage: "checkmark")
                        } else {
                            Text(verbatim: aspect.title)
                        }
                    }
                }
            } label: {
                Text(verbatim: style.exportPixelSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? style.aspect.title)
                    .font(Theme.readout(13))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help(Text("Aspect ratio"))
            .disabled(document.background == nil)

            stylesMenu
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .panelBackground()
    }

    /// Does the document exactly match the saved style (background and annotations)?
    static func matches(_ named: NamedStyle, _ document: AnnotationDocument) -> Bool {
        document.background == named.style && (named.annotation == nil || named.annotation == document.style)
    }

    /// Saved styles: one submenu per style, then the general actions.
    private var stylesMenu: some View {
        let preferences = Preferences.shared
        return Menu {
            if let applied = preferences.savedStyles.first(where: { $0.id == document.appliedStyleID }) {
                Button("Update “\(applied.name)”") {
                    guard let style = document.background,
                          let index = preferences.savedStyles.firstIndex(where: { $0.id == applied.id }) else { return }
                    preferences.savedStyles[index].style = style
                    preferences.savedStyles[index].annotation = document.style
                    HUD.shared.show(symbol: "square.stack", title: "Style updated", detail: applied.name)
                }
                .disabled(document.background == nil || Self.matches(applied, document))
                Divider()
            }
            ForEach(preferences.savedStyles) { named in
                Menu {
                    Button("Apply") {
                        document.checkpoint()
                        document.setBackground(named.style, recordUndo: false)
                        document.appliedStyleID = named.id
                        if let annotation = named.annotation {
                            document.style = annotation
                            Preferences.shared.lastAnnotationStyle = annotation
                        }
                    }
                    Button("Update with Current Settings") {
                        guard let style = document.background,
                              let index = preferences.savedStyles.firstIndex(where: { $0.id == named.id }) else { return }
                        preferences.savedStyles[index].style = style
                        preferences.savedStyles[index].annotation = document.style
                        document.appliedStyleID = named.id
                        HUD.shared.show(symbol: "square.stack", title: "Style updated", detail: named.name)
                    }
                    .disabled(document.background == nil)
                    Button(preferences.defaultStyleID == named.id ? "Remove as Default" : "Set as Default") {
                        preferences.defaultStyleID = preferences.defaultStyleID == named.id ? nil : named.id
                    }
                    Button("Rename…") {
                        if let name = StyleDialogs.askName(default: named.name),
                           let index = preferences.savedStyles.firstIndex(where: { $0.id == named.id }) {
                            preferences.savedStyles[index].name = name
                        }
                    }
                    Divider()
                    Button("Delete", role: .destructive) { preferences.savedStyles.removeAll { $0.id == named.id } }
                } label: {
                    // ✓: style applied; “•”: applied then tweaked (needs updating).
                    let applied = document.appliedStyleID == named.id
                    let marks = (preferences.defaultStyleID == named.id ? " ★" : "")
                        + (applied ? (Self.matches(named, document) ? " ✓" : " •") : "")
                    Text(verbatim: named.name + marks)
                }
            }
            if !preferences.savedStyles.isEmpty { Divider() }
            Button("Save Current Style…") {
                guard let style = document.background,
                      let name = StyleDialogs.askName(default: String(localized: "Style \(preferences.savedStyles.count + 1)"))
                else { return }
                let named = NamedStyle(name: name, style: style, annotation: document.style)
                preferences.savedStyles.append(named)
                document.checkpoint()
                document.appliedStyleID = named.id
                HUD.shared.show(symbol: "square.stack", title: "Style saved", detail: name)
            }
            .disabled(document.background == nil)
            Toggle("Apply Default Style to New Captures", isOn: Binding(
                get: { preferences.applyDefaultStyle },
                set: { preferences.applyDefaultStyle = $0 }
            ))
            .disabled(preferences.defaultStyleID == nil)
            Divider()
            Button("Export Styles…") { StyleDialogs.exportStyles() }
                .disabled(preferences.savedStyles.isEmpty)
            Button("Import Styles…") { StyleDialogs.importStyles() }
        } label: {
            Image(systemName: "square.stack")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("Styles"))
    }

    // MARK: Final actions

    private var actionBar: some View {
        HStack(spacing: 8) {
            Spacer()
            Button(action: onShare) {
                if Preferences.shared.showToolLabels {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .medium))
                        .accessibilityLabel(Text("Share"))
                }
            }
            .buttonStyle(PanelTextButtonStyle())
            .help(Text("Share"))
            if document.isRedacting {
                ProgressView().controlSize(.small)
                Text("Hiding personal info…").font(.system(size: 12)).foregroundStyle(.secondary)
            } else if let activity = document.retouchActivity {
                ProgressView().controlSize(.small)
                Text(activity.label).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button(document.didCopy ? "Copied" : "Copy", action: onCopy)
                .buttonStyle(PanelTextButtonStyle())
                .disabled(document.isRedacting || document.retouchActivity != nil)
            Button("Save As…", action: onSaveAs)
                .buttonStyle(PanelTextButtonStyle())
            Button("Done", action: onDone)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(document.isRedacting || document.retouchActivity != nil)
                .help(Preferences.shared.saveToFolder
                      ? Text("Copy and save in \(CaptureOutput.friendlyPath(Preferences.shared.saveFolder))")
                      : Text("Copy to clipboard"))
        }
    }
}

// MARK: - Components

private struct CanvasHost: NSViewRepresentable {
    let canvas: EditorCanvasView
    func makeNSView(context: Context) -> EditorCanvasView { canvas }
    func updateNSView(_ nsView: EditorCanvasView, context: Context) {}
}

private extension View {
    func panelBackground() -> some View {
        background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.panel)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
    }
}

private struct ToolButton: View {
    let tool: Tool
    let symbol: String
    let isActive: Bool
    var showsLabel = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                if showsLabel {
                    Text(tool.label)
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
                .foregroundStyle(isActive ? Theme.signal : .white.opacity(isHovering ? 0.95 : 0.7))
                .frame(width: showsLabel ? 58 : 32, height: showsLabel ? 40 : 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.white.opacity(isActive ? 0.1 : (isHovering ? 0.05 : 0)))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("\(Text(tool.label))  \(Text(verbatim: tool.key.uppercased()))"))
        .accessibilityLabel(Text(tool.label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .onHover { isHovering = $0 }
    }
}

private struct IconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    var hint: LocalizedStringKey?
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                if Preferences.shared.showToolLabels {
                    Text(label).font(.system(size: 9, weight: .medium))
                }
            }
            .foregroundStyle(.white.opacity(isEnabled ? (isHovering ? 0.95 : 0.7) : 0.35))
            .frame(width: Preferences.shared.showToolLabels ? 58 : 30, height: Preferences.shared.showToolLabels ? 40 : 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(hint ?? label))
        .accessibilityLabel(Text(label))
        .onHover { isHovering = $0 }
    }
}

private struct ColorSwatch: View {
    let color: AnnotationColor
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.color)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(.white.opacity(color == .black ? 0.3 : 0.12), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().strokeBorder(Theme.signal.opacity(isSelected ? 1 : 0), lineWidth: 1.5))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(Text(color.label))
        .accessibilityLabel(Text(color.label))
    }
}

private struct WidthButton: View {
    let width: StrokeWidth
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(isSelected ? Theme.signal : .white.opacity(0.7))
                .frame(width: 16, height: width.value)
                .frame(width: 30, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.white.opacity(isSelected ? 0.1 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(width.label))
        .accessibilityLabel(Text(width.label))
    }
}

private struct BackgroundSwatch: View {
    let preset: BackgroundPreset?
    var sampled: RGBColor? = nil
    var backdrop: CGImage? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if let backdrop {
                    Image(nsImage: NSImage(cgImage: backdrop, size: .zero))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if let preset {
                    Image(nsImage: preset.swatchImage(sampled: sampled))
                        .resizable()
                    if preset == .auto {
                        Text(verbatim: "A")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .shadow(color: .black.opacity(0.6), radius: 1)
                    }
                } else {
                    // “None”: subtle crossed-out checkerboard.
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.06))
                    Rectangle()
                        .fill(.white.opacity(0.4))
                        .frame(width: 1, height: 22)
                        .rotationEffect(.degrees(45))
                }
            }
            .frame(width: 18, height: 18)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .padding(2.5)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.signal.opacity(isSelected ? 1 : 0), lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(preset.map { Text($0.label) } ?? Text("No background"))
    }
}

/// Small inspector toggle button (pill, letters…).
private struct ToggleChip: View {
    let symbol: String
    let label: LocalizedStringKey
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? Theme.signal : .white.opacity(0.75))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(isOn ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Style dialogs (name, import, export).
@MainActor
enum StyleDialogs {
    static func askName(default name: String) -> String? {
        let alert = NSAlert()
        alert.messageText = String(localized: "Style name")
        let field = NSTextField(string: name)
        field.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    static func exportStyles() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Shooot Styles.json"
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? JSONEncoder().encode(Preferences.shared.savedStyles) else { return }
        do {
            try data.write(to: url)
            HUD.shared.show(symbol: "square.stack", title: "Styles exported")
        } catch {
            HUD.shared.show(symbol: "exclamationmark.triangle", title: "Couldn't export the styles", detail: error.localizedDescription)
        }
    }

    static func importStyles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url),
              let styles = try? JSONDecoder().decode([NamedStyle].self, from: data) else { return }
        let existing = Set(Preferences.shared.savedStyles.map(\.id))
        let added = styles.filter { !existing.contains($0.id) }
        Preferences.shared.savedStyles += added
        HUD.shared.show(symbol: "square.stack", title: "\(added.count) styles imported")
    }
}

/// “Custom color” swatch: color wheel, or the chosen color, ringed in yellow when active.
private struct CustomColorButton: View {
    let color: RGBColor?
    let owner: ObjectIdentifier
    let onOpen: () -> Void
    let onChange: (NSColor) -> Void

    var body: some View {
        Button {
            onOpen()
            ColorPanelBridge.shared.open(initial: color?.nsColor, owner: owner, onChange: onChange)
        } label: {
            ZStack {
                if let color {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(nsColor: color.nsColor))
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    Image(systemName: "eyedropper")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                }
            }
            .frame(width: 18, height: 18)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
            .padding(2.5)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.signal.opacity(color == nil ? 0 : 1), lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Custom colour"))
    }
}

/// Bridge to the shared macOS color panel.
final class ColorPanelBridge: NSObject {
    static let shared = ColorPanelBridge()
    private var onChange: ((NSColor) -> Void)?
    private var owner: ObjectIdentifier?

    func open(initial: NSColor?, owner: ObjectIdentifier, onChange: @escaping (NSColor) -> Void) {
        self.onChange = onChange
        self.owner = owner
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        if let initial { panel.color = initial }
        panel.orderFrontRegardless()
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        onChange?(sender.color)
    }

    /// Called when an editor closes: doesn't keep its document in memory.
    func reset(owner: ObjectIdentifier) {
        guard self.owner == owner else { return }
        self.owner = nil
        onChange = nil
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    }
}

private struct CompactSlider: View {
    let symbol: String
    let label: LocalizedStringKey
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let format: (CGFloat) -> String
    let onEditingChanged: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(isEnabled ? 0.6 : 0.25))
                .frame(width: 14)
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .controlSize(.mini)
                .tint(.white.opacity(0.85))
                .frame(width: 64)
            Text(verbatim: format(value))
                .font(Theme.readout(11, .medium))
                .foregroundStyle(.white.opacity(isEnabled ? 0.75 : 0.3))
                .frame(width: 30, alignment: .leading)
        }
        .help(Text(label))
        .accessibilityLabel(Text(label))
    }
}

private struct PanelTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(configuration.isPressed ? 0.6 : 0.9))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .panelBackground()
    }
}
