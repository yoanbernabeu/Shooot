import AppKit
import SwiftUI

final class HistoryWindowController: NSObject, NSWindowDelegate {
    static let shared = HistoryWindowController()

    private var window: NSWindow?
    private var isOpen = false

    func windowWillClose(_ notification: Notification) {
        if isOpen {
            isOpen = false
            AppActivation.windowClosed(self)
        }
    }

    func show() {
        if window == nil {
            // 52 pt header bar with the window buttons lined up in it.
            let window = HeaderBarWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1000, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable]
            )
            window.title = String(localized: "History")
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.08, alpha: 1)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.minSize = CGSize(width: 640, height: 420)
            window.setFrameAutosaveName("ShoootHistory")
            window.delegate = self
            window.contentView = NSHostingView(rootView: HistoryView().ignoresSafeArea())
            if !window.setFrameUsingName("ShoootHistory") { window.center() }
            self.window = window
        }
        if !isOpen {
            isOpen = true
            AppActivation.windowOpened(self)
        }
        NSApp.activate()
        window?.orderFrontRegardless()
        window?.makeKey()
    }
}

// MARK: - Capture actions

@MainActor
enum CaptureActions {
    /// Final image of a project (annotations included).
    static func finalResult(_ item: CaptureItem) -> CaptureResult? {
        let store = CaptureStore.shared
        guard let project = store.project(item.id), let original = store.base(item.id) else { return nil }
        guard project.hasImageEdits else { return CaptureResult(image: original, scale: project.scale, screen: nil) }
        let document = AnnotationDocument(image: original, scale: project.scale, project: project)
        guard let image = document.finalImage() else { return nil }
        return CaptureResult(image: image, scale: document.outputScale, screen: nil, exactSize: document.background?.exportPixelSize != nil)
    }

    /// Recording file: the saved copy if it still exists, otherwise the library's.
    static func mediaURL(_ item: CaptureItem) -> URL? {
        guard item.recording != nil else { return nil }
        if let url = item.exportURL, FileManager.default.fileExists(atPath: url.path) { return url }
        return CaptureStore.shared.mediaURL(item.id)
    }

    /// Plays a recording in the default app.
    static func open(_ item: CaptureItem) {
        guard let url = mediaURL(item) else { return }
        NSWorkspace.shared.open(url)
    }

    static func copy(_ item: CaptureItem) {
        if item.recording != nil {
            guard let url = mediaURL(item) else { return }
            RecordingFiles.copy(url)
            return HUD.shared.show(symbol: "doc.on.doc", title: "Copied to clipboard")
        }
        guard let result = finalResult(item) else { return }
        CaptureOutput.copyToPasteboard(result)
        HUD.shared.show(symbol: "doc.on.doc", title: "Copied to clipboard")
    }

    /// Several captures: copied together (apps that accept multiple images receive them all).
    static func copy(_ items: [CaptureItem]) {
        guard items.count > 1 else { return items.first.map(copy) ?? () }
        // Captures as images, recordings as files.
        let objects: [NSPasteboardWriting] = items.compactMap { item in
            if item.recording != nil { return mediaURL(item).map { $0 as NSURL } }
            return finalResult(item).map { NSImage(cgImage: $0.image, size: $0.pointSize) }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(objects)
        HUD.shared.show(symbol: "doc.on.doc", title: "\(objects.count) captures copied")
    }

    /// Exports captures to a chosen folder, in the format set in Settings.
    static func export(_ items: [CaptureItem]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let imageExt = Preferences.shared.exportFormat.fileExtension
        var used = Set<String>()
        for item in items {
            let recordingURL = mediaURL(item)
            let result = recordingURL == nil ? finalResult(item) : nil
            guard recordingURL != nil || result != nil else { continue }
            let ext = item.recording?.format.fileExtension ?? imageExt
            let original = item.exportURL?.deletingPathExtension().lastPathComponent
                ?? "Shooot " + item.createdAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: ".")
            var base = original
            var suffix = 2
            // Never duplicate or overwrite a file already in the folder.
            while used.contains(base) || FileManager.default.fileExists(atPath: folder.appendingPathComponent(base).appendingPathExtension(ext).path) {
                base = "\(original) \(suffix)"
                suffix += 1
            }
            used.insert(base)
            let destination = folder.appendingPathComponent(base).appendingPathExtension(ext)
            if let recordingURL {
                try? FileManager.default.copyItem(at: recordingURL, to: destination)
            } else if let result {
                CaptureOutput.write(result, to: destination)
            }
        }
        HUD.shared.show(symbol: "square.and.arrow.up", title: "\(items.count) captures exported",
                        action: HUD.Action(title: "Show") { NSWorkspace.shared.open(folder) }, duration: 4)
    }

    enum CombineLayout { case vertical, horizontal }

    /// Combines several captures into a single image (in display order), added to
    /// the history and opened in the editor to add a background or annotations.
    static func combine(_ items: [CaptureItem], layout: CombineLayout) {
        let results = items.filter { $0.recording == nil }.compactMap(finalResult)
        guard results.count > 1, let image = combinedImage(results, layout: layout) else { return }
        let scale = results.map(\.scale).max() ?? 2
        let result = CaptureResult(image: image.image, scale: scale, screen: nil, kind: .combined)
        let id = CaptureStore.shared.add(result, kind: .combined, exportURL: nil)
        CaptureController.shared.editor.open(projectID: id)
    }

    /// Images stacked without spacing, centered on the cross axis, transparent background.
    static func combinedImage(_ results: [CaptureResult], layout: CombineLayout) -> (image: CGImage, pointSize: CGSize)? {
        let scale = results.map(\.scale).max() ?? 2
        let sizes = results.map(\.pointSize)
        let canvas = layout == .vertical
            ? CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +))
            : CGSize(width: sizes.map(\.width).reduce(0, +), height: sizes.map(\.height).max() ?? 0)
        let width = Int((canvas.width * scale).rounded()), height = Int((canvas.height * scale).rounded())
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        // Coordinates in points, origin at the top left.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        var offset: CGFloat = 0
        for (result, size) in zip(results, sizes) {
            let frame = layout == .vertical
                ? CGRect(x: ((canvas.width - size.width) / 2).rounded(), y: offset, width: size.width, height: size.height)
                : CGRect(x: offset, y: ((canvas.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(result.image, in: CGRect(origin: .zero, size: size))
            context.restoreGState()
            offset += layout == .vertical ? size.height : size.width
        }
        guard let image = context.makeImage() else { return nil }
        return (image, canvas)
    }

    static func copyText(_ item: CaptureItem) {
        guard let text = item.recognizedText, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HUD.shared.show(symbol: "text.viewfinder", title: "Text copied", detail: String(text.prefix(120)).replacingOccurrences(of: "\n", with: " "))
    }

    /// Opens the editor; a recording opens in the Video studio when it has studio data,
    /// otherwise it plays (nothing to annotate).
    static func annotate(_ item: CaptureItem) {
        if item.recording != nil { return canEdit(item) ? edit(item) : open(item) }
        CaptureController.shared.editor.open(projectID: item.id)
    }

    /// Recordings made with studio data can be opened in the Video studio.
    static func canEdit(_ item: CaptureItem) -> Bool {
        item.recording?.format == .mp4 && StudioController.canOpen(item.id)
    }

    static func edit(_ item: CaptureItem) {
        StudioController.shared.open(projectID: item.id)
    }

    static func pin(_ item: CaptureItem) {
        guard item.recording == nil, let result = finalResult(item) else { return }
        CaptureController.shared.pin(image: NSImage(cgImage: result.image, size: result.pointSize), pointSize: result.pointSize)
    }

    static func reveal(_ item: CaptureItem) {
        guard let url = mediaURL(item) ?? item.exportURL, FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// A recording to drag: the saved copy, otherwise the library's file under a capture's
    /// name (it is "recording.mp4" in the library).
    static func recordingDragURL(projectID: UUID, savedURL: URL?) -> URL? {
        if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) { return savedURL }
        let store = CaptureStore.shared
        guard let media = store.mediaURL(projectID), FileManager.default.fileExists(atPath: media.path) else { return nil }
        let project = store.project(projectID)
        return CaptureOutput.draggedCopy(of: media, id: projectID, date: project?.createdAt ?? .now, kind: project?.kind ?? .area) ?? media
    }

    static func dragProvider(_ item: CaptureItem) -> NSItemProvider {
        if item.recording != nil {
            return recordingDragURL(projectID: item.id, savedURL: item.exportURL).flatMap { CaptureOutput.dragProvider(for: $0) } ?? NSItemProvider()
        }
        if let url = item.exportURL, FileManager.default.fileExists(atPath: url.path), let provider = CaptureOutput.dragProvider(for: url) {
            return provider
        }
        // Never saved, or the file was moved away: a copy named like a saved capture.
        if var result = finalResult(item) {
            result.kind = item.kind
            if let url = CaptureOutput.draggedFile(result, id: item.id, date: item.createdAt),
               let provider = CaptureOutput.dragProvider(for: url) {
                return provider
            }
            return NSItemProvider(object: NSImage(cgImage: result.image, size: result.pointSize))
        }
        return NSItemProvider()
    }
}

// MARK: - View

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all, edited, recordings
    var id: String { rawValue }
    var label: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .edited: "Edited"
        case .recordings: "Recordings"
        }
    }

    func includes(_ item: CaptureItem) -> Bool {
        switch self {
        case .all: true
        case .edited: item.isEdited
        case .recordings: item.recording != nil
        }
    }
}

struct HistoryView: View {
    private let store = CaptureStore.shared
    @State private var query = ""
    @State private var filter: HistoryFilter = .all
    @State private var selection: Set<UUID> = []
    @State private var anchor: UUID?
    @State private var columns = 4
    @FocusState private var gridFocused: Bool
    @FocusState private var searchFocused: Bool

    private var filtered: [CaptureItem] {
        store.items.filter { item in
            filter.includes(item)
                && (query.isEmpty
                    || (item.recognizedText ?? "").localizedStandardContains(query)
                    || (item.exportURL?.lastPathComponent ?? "").localizedStandardContains(query))
        }
    }

    private var sections: [(title: String, items: [CaptureItem])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { day in
            (Self.title(for: day), grouped[day]!.sorted { $0.createdAt > $1.createdAt })
        }
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            content
        }
        .environment(\.colorScheme, .dark)
        .background(Color(nsColor: NSColor(srgbRed: 0.075, green: 0.075, blue: 0.08, alpha: 1)))
        .onKeyPress(characters: .init(charactersIn: "f"), phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            searchFocused = true
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "a"), phases: .down) { press in
            guard press.modifiers.contains(.command), !searchFocused else { return .ignored }
            selection = Set(filtered.map(\.id))
            return .handled
        }
        .overlay(alignment: .bottom) { batchBar }
        .animation(.snappy(duration: 0.2), value: selectedItems.count > 1)
        // Whatever leaves the filter also leaves the selection.
        .onChange(of: query) { selection.formIntersection(filtered.map(\.id)) }
        .onChange(of: filter) { selection.formIntersection(filtered.map(\.id)) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("History")
                    .font(.system(size: 15, weight: .semibold))
                Text(verbatim: "\(store.items.count)")
                    .font(Theme.readout(13, .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 2) {
                ForEach(HistoryFilter.allCases) { option in
                    Button { filter = option } label: {
                        Text(option.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(filter == option ? Theme.signal : .white.opacity(0.7))
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(.white.opacity(filter == option ? 0.1 : 0))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))

            SearchField(text: $query, focused: $searchFocused) {
                // Return in the search field: opens the first result.
                if let first = filtered.first { CaptureActions.annotate(first) }
            }
        }
        .padding(.leading, 96)
        .padding(.trailing, 16)
        .frame(height: 52)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if store.items.isEmpty {
            EmptyState(
                title: "No captures yet",
                message: "Your captures appear here for \(Text(Preferences.shared.historyRetention.label)), with their annotations still editable."
            )
        } else if filtered.isEmpty {
            if query.isEmpty && filter == .recordings {
                EmptyState(title: "No recordings", message: "Record a video or a GIF to find it here.")
            } else {
                EmptyState(
                    title: query.isEmpty ? "No edited captures" : "No matching captures",
                    message: query.isEmpty ? "Annotate a capture to find it here." : "No capture contains “\(query)”."
                )
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26, pinnedViews: []) {
                    ForEach(sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: section.title)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(verbatim: "\(section.items.count)")
                                    .font(Theme.readout(12, .medium))
                                    .foregroundStyle(.secondary)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 18)], spacing: 22) {
                                ForEach(section.items) { item in
                                    HistoryTile(item: item, isSelected: selection.contains(item.id))
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel(Text(item.createdAt, format: .dateTime.hour().minute()))
                                        .accessibilityValue(item.recording.map { Text(verbatim: RecordingFiles.badge($0)) }
                                            ?? Text(verbatim: "\(Int(item.pointSize.width)) × \(Int(item.pointSize.height))"))
                                        .accessibilityAddTraits(selection.contains(item.id) ? [.isSelected, .isButton] : .isButton)
                                        .accessibilityAction(named: item.recording == nil ? Text("Annotate") : CaptureActions.canEdit(item) ? Text("Open in Video Studio") : Text("Open")) { CaptureActions.annotate(item) }
                                        .accessibilityAction(named: Text("Copy")) { CaptureActions.copy(item) }
                                        .accessibilityAction(named: Text("Remove from History")) { store.deleteWithUndo(item.id) }
                                        .onTapGesture(count: 2) { CaptureActions.annotate(item) }
                                        .highPriorityGesture(TapGesture().modifiers(.command).onEnded { select(item, modifiers: .command); gridFocused = true })
                                        .highPriorityGesture(TapGesture().modifiers(.shift).onEnded { select(item, modifiers: .shift); gridFocused = true })
                                        .onTapGesture { select(item, modifiers: []); gridFocused = true }
                                        .onDrag { CaptureActions.dragProvider(item) }
                                        .contextMenu { contextMenu(for: item) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
            }
            .onGeometryChange(for: Int.self) { proxy in
                max(1, Int((proxy.size.width - 44 + 18) / (210 + 18)))
            } action: { columns = $0 }
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                guard !selection.isEmpty else { return .ignored }
                let ids = selectedItems.map(\.id)
                selection = []
                store.deleteManyWithUndo(ids)
                return .handled
            }
            .onKeyPress(.return) {
                guard let item = selectedItem else { return .ignored }
                CaptureActions.annotate(item)
                return .handled
            }
            .onKeyPress(characters: .init(charactersIn: "c"), phases: .down) { press in
                guard press.modifiers.contains(.command), !selectedItems.isEmpty else { return .ignored }
                CaptureActions.copy(selectedItems)
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                moveSelection(by: press.key == .leftArrow ? -1 : press.key == .rightArrow ? 1 : press.key == .upArrow ? -columns : columns)
                return .handled
            }
        }
    }

    /// Keyboard navigation, in display order.
    private func moveSelection(by offset: Int) {
        let ordered = sections.flatMap(\.items)
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == anchor } ?? (offset > 0 ? -1 : ordered.count)
        let next = min(max(current + offset, 0), ordered.count - 1)
        selection = [ordered[next].id]
        anchor = ordered[next].id
    }

    private var selectedItem: CaptureItem? { selectedItems.first }

    /// Selection in display order.
    private var selectedItems: [CaptureItem] {
        sections.flatMap(\.items).filter { selection.contains($0.id) }
    }

    /// Click: single selection; ⌘: add or remove; ⇧: range from the last click.
    private func select(_ item: CaptureItem, modifiers flags: NSEvent.ModifierFlags) {
        if flags.contains(.command) {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
            anchor = item.id
        } else if flags.contains(.shift), let anchor {
            let ordered = sections.flatMap(\.items).map(\.id)
            if let a = ordered.firstIndex(of: anchor), let b = ordered.firstIndex(of: item.id) {
                selection = Set(ordered[min(a, b)...max(a, b)])
            }
        } else {
            selection = [item.id]
            anchor = item.id
        }
    }

    /// Bulk action bar, shown when several captures are selected.
    @ViewBuilder
    private var batchBar: some View {
        if selectedItems.count > 1 {
            HStack(spacing: 12) {
                Text("\(selectedItems.count) selected")
                    .font(.system(size: 13, weight: .semibold))
                Spacer().frame(width: 8)
                Button("Copy") { CaptureActions.copy(selectedItems) }
                    .buttonStyle(PanelSecondaryButtonStyle())
                Button("Export…") { CaptureActions.export(selectedItems) }
                    .buttonStyle(PanelSecondaryButtonStyle())
                Menu {
                    Button("Vertically") { CaptureActions.combine(selectedItems, layout: .vertical) }
                    Button("Side by Side") { CaptureActions.combine(selectedItems, layout: .horizontal) }
                } label: {
                    Text("Combine")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PanelSecondaryButtonStyle())
                .fixedSize()
                .disabled(selectedItems.filter { $0.recording == nil }.count < 2)
                .help(Text("Combine into a single image, in display order"))
                Button("Remove", role: .destructive) {
                    let ids = selectedItems.map(\.id)
                    selection = []
                    store.deleteManyWithUndo(ids)
                }
                .buttonStyle(PanelSecondaryButtonStyle())
                Button { selection = [] } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Deselect"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func contextMenu(for item: CaptureItem) -> some View {
        if item.recording != nil {
            recordingMenu(for: item)
        } else {
            captureMenu(for: item)
        }
    }

    @ViewBuilder
    private func recordingMenu(for item: CaptureItem) -> some View {
        if CaptureActions.canEdit(item) {
            Button("Open in Video Studio") { CaptureActions.edit(item) }
            Button("Play") { CaptureActions.open(item) }
        } else {
            Button("Open") { CaptureActions.open(item) }
        }
        Button("Copy") { CaptureActions.copy(item) }
        Button("Show in Finder") { CaptureActions.reveal(item) }
        Divider()
        Button("Remove from History", role: .destructive) {
            selection.remove(item.id)
            store.deleteWithUndo(item.id)
        }
    }

    @ViewBuilder
    private func captureMenu(for item: CaptureItem) -> some View {
        Button("Annotate") { CaptureActions.annotate(item) }
        Button("Copy") { CaptureActions.copy(item) }
        if item.recognizedText?.isEmpty == false {
            Button("Copy Text") { CaptureActions.copyText(item) }
        }
        Button("Pin to Screen") { CaptureActions.pin(item) }
        Button("Show in Finder") { CaptureActions.reveal(item) }
            .disabled(item.exportURL == nil)
        Divider()
        Button("Remove from History", role: .destructive) {
            selection.remove(item.id)
            store.deleteWithUndo(item.id)
        }
    }
}

// MARK: - Thumbnail

private struct HistoryTile: View {
    let item: CaptureItem
    let isSelected: Bool

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(white: 0.115))
                if let image = CaptureStore.shared.thumbnail(for: item) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                        .padding(8)
                }
                if let recording = item.recording, !isHovering {
                    RecordingBadge(info: recording)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(12)
                }
            }
            .frame(height: 168)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(isHovering ? 0.16 : 0.08), lineWidth: 0.5)
            )
            .overlay {
                // Selection: the app's AF brackets.
                if isSelected {
                    AFBrackets(length: 14)
                        .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                        .padding(-4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isHovering {
                    HStack(spacing: 0) {
                        if item.recording != nil {
                            if CaptureActions.canEdit(item) {
                                TileButton(symbol: "film", label: "Open in Video Studio") { CaptureActions.edit(item) }
                                TileButton(symbol: "play.fill", label: "Play") { CaptureActions.open(item) }
                            } else {
                                TileButton(symbol: "play.fill", label: "Open") { CaptureActions.open(item) }
                            }
                            TileButton(symbol: "doc.on.doc", label: "Copy") { CaptureActions.copy(item) }
                            TileButton(symbol: "folder", label: "Show in Finder") { CaptureActions.reveal(item) }
                        } else {
                            TileButton(symbol: "pencil.tip", label: "Annotate") { CaptureActions.annotate(item) }
                            TileButton(symbol: "doc.on.doc", label: "Copy") { CaptureActions.copy(item) }
                            TileButton(symbol: "pin", label: "Pin to Screen") { CaptureActions.pin(item) }
                        }
                    }
                    .padding(2)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
                    .padding(8)
                    .transition(.opacity)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: kindSymbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(item.createdAt, format: .dateTime.hour().minute())
                    .font(Theme.readout(12, .medium))
                    .foregroundStyle(.secondary)
                if item.isEdited {
                    Image(systemName: "pencil.tip")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help(Text("Edited"))
                }
                Spacer(minLength: 4)
                Text(verbatim: item.recording.map { RecordingFiles.badge($0) } ?? "\(Int(item.pointSize.width)) × \(Int(item.pointSize.height))")
                    .font(Theme.readout(11, .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            if let name = item.exportURL?.deletingPathExtension().lastPathComponent {
                Text(verbatim: name)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 2)
                    .padding(.top, -4)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovering = hovering }
        }
    }

    private var kindSymbol: String {
        if let recording = item.recording { return recording.format == .gif ? "photo.stack" : "record.circle" }
        return switch item.kind {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        case .scrolling: "arrow.down.to.line"
        case .combined: "square.stack"
        }
    }
}

private struct TileButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(isHovering ? 1 : 0.75))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .onHover { isHovering = $0 }
    }
}

private struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
            TextField("Search text in captures", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 240, height: 28)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Color.white.opacity(0.35) : Theme.hairline, lineWidth: focused.wrappedValue ? 1 : 0.5)
        )
    }
}

private struct EmptyState: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 14) {
            AFBrackets(length: 14)
                .stroke(.white.opacity(0.3), style: StrokeStyle(lineWidth: 2, lineCap: .square))
                .frame(width: 64, height: 48)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
