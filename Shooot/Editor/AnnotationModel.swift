import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - Tools

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, rectangle, ellipse, line, text, highlighter, pen, counter, redact, spotlight, erase, crop, background

    var id: String { rawValue }

    /// Groups shown in the toolbar, separated by a hairline.
    static let groups: [[Tool]] = [
        [.select],
        [.arrow, .rectangle, .ellipse, .line],
        [.text, .highlighter, .pen, .counter],
        [.redact, .spotlight, .erase],
        [.crop, .background],
    ]

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .text: "textformat"
        case .highlighter: "highlighter"
        case .pen: "scribble.variable"
        case .counter: "1.circle"
        case .redact: "checkerboard.rectangle"
        case .spotlight: "circle.dashed.inset.filled"
        case .erase: "eraser"
        case .crop: "crop"
        case .background: "photo.on.rectangle"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .text: "Text"
        case .highlighter: "Highlighter"
        case .pen: "Pen"
        case .counter: "Counter"
        case .redact: "Redact"
        case .spotlight: "Spotlight"
        case .erase: "Erase"
        case .crop: "Crop"
        case .background: "Background"
        }
    }

    /// Single-key keyboard shortcut.
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .line: "l"
        case .text: "t"
        case .highlighter: "h"
        case .pen: "p"
        case .counter: "n"
        case .redact: "b"
        case .spotlight: "s"
        case .erase: "e"
        case .crop: "c"
        case .background: "g"
        }
    }

    var usesStyle: Bool {
        switch self {
        case .select, .redact, .spotlight, .erase, .crop, .background: false
        default: true
        }
    }

    /// Drawing tools restored on next open (not crop, background or the eraser).
    var isRemembered: Bool { self != .crop && self != .background && self != .erase }
}

// MARK: - Style

enum AnnotationColor: String, CaseIterable, Identifiable, Codable {
    case red, yellow, green, blue, white, black

    var id: String { rawValue }

    var nsColor: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 0.949, green: 0.239, blue: 0.239, alpha: 1)   // #F23D3D
        case .yellow: NSColor(srgbRed: 1.0, green: 0.69, blue: 0.125, alpha: 1)   // #FFB020 (amber: signal yellow stays reserved for the UI)
        case .green: NSColor(srgbRed: 0.204, green: 0.769, blue: 0.416, alpha: 1) // #34C46A
        case .blue: NSColor(srgbRed: 0.184, green: 0.482, blue: 0.965, alpha: 1)  // #2F7BF6
        case .white: .white
        case .black: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// Readable color laid on top of this color (counter number).
    var contrasting: NSColor {
        switch self {
        case .yellow, .white: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        default: .white
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .white: "White"
        case .black: "Black"
        }
    }
}

enum StrokeWidth: Int, CaseIterable, Identifiable, Codable {
    case thin, medium, thick

    var id: Int { rawValue }

    var value: CGFloat {
        switch self {
        case .thin: 2
        case .medium: 4
        case .thick: 7
        }
    }

    var textSize: CGFloat {
        switch self {
        case .thin: 16
        case .medium: 22
        case .thick: 32
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        }
    }
}

/// Redaction of sensitive information, applied before the image leaves the Mac.
enum RedactionMode: String, CaseIterable, Identifiable, Codable {
    case pixelate, blur, solid

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pixelate: "checkerboard.rectangle"
        case .blur: "drop.halffull"
        case .solid: "rectangle.fill"
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .pixelate: "Pixelate"
        case .blur: "Blur"
        case .solid: "Solid"
        }
    }
}

struct AnnotationStyle: Equatable, Codable {
    var color: AnnotationColor = .red
    var width: StrokeWidth = .medium
    /// Color picked from the color panel; overrides the palette color.
    var customColor: RGBColor?
    /// Text size in points (otherwise: based on width).
    var textSize: CGFloat?
    /// Text laid on a colored pill.
    var textPill: Bool?
    /// Counters as letters (A, B, C…) rather than numbers.
    var counterLetters: Bool?

    var resolvedColor: NSColor { customColor?.nsColor ?? color.nsColor }

    /// Readable color laid on top of the annotation's color.
    var contrastingColor: NSColor {
        let luminance = customColor?.luminance ?? (color == .yellow || color == .white ? 0.9 : 0.3)
        return luminance > 0.6 ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1) : .white
    }
}

// MARK: - Annotation

/// A vector annotation, in image points (origin at top left).
struct Annotation: Identifiable, Equatable, Codable {
    let id: UUID
    var kind: Kind
    var style: AnnotationStyle

    init(kind: Kind, style: AnnotationStyle) {
        self.id = UUID()
        self.kind = kind
        self.style = style
    }

    enum Kind: Equatable, Codable {
        case arrow(CGPoint, CGPoint)
        case rectangle(CGRect)
        case ellipse(CGRect)
        case line(CGPoint, CGPoint)
        case text(CGPoint, String)
        case highlighter([CGPoint])
        case pen([CGPoint])
        case counter(CGPoint, Int)
        case redaction(CGRect, RedactionMode)
        case spotlight(CGRect)
    }

    var usesStyle: Bool {
        switch kind {
        case .redaction, .spotlight: false
        default: true
        }
    }

    var bounds: CGRect {
        let w = style.width.value
        switch kind {
        case let .arrow(a, b), let .line(a, b):
            return CGRect(points: [a, b]).insetBy(dx: -w * 2, dy: -w * 2)
        case let .rectangle(r), let .ellipse(r), let .redaction(r, _), let .spotlight(r):
            return r.standardized
        case let .text(origin, string):
            let size = AnnotationRenderer.textSize(string, style: style)
            return CGRect(origin: origin, size: size)
        case let .highlighter(points):
            return CGRect(points: points).insetBy(dx: -w * 2.5, dy: -w * 2.5)
        case let .pen(points):
            return CGRect(points: points).insetBy(dx: -w, dy: -w)
        case let .counter(center, _):
            let d = AnnotationRenderer.counterDiameter(style)
            return CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        }
    }

    /// `strict`: only the stroke counts (not the inside of shapes), so you can draw over them.
    func hitTest(_ p: CGPoint, strict: Bool = false) -> Bool {
        let tolerance = max(6, style.width.value * 2)
        switch kind {
        case let .rectangle(r), let .ellipse(r), let .redaction(r, _), let .spotlight(r):
            let rect = r.standardized
            guard strict else { return rect.insetBy(dx: -4, dy: -4).contains(p) }
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
                && !rect.insetBy(dx: tolerance, dy: tolerance).contains(p)
        case let .arrow(a, b), let .line(a, b):
            return p.distance(toSegment: a, b) <= tolerance
        case let .pen(points), let .highlighter(points):
            return zip(points, points.dropFirst()).contains { p.distance(toSegment: $0, $1) <= tolerance }
        default:
            return bounds.insetBy(dx: -4, dy: -4).contains(p)
        }
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        switch kind {
        case let .arrow(a, b): kind = .arrow(move(a), move(b))
        case let .line(a, b): kind = .line(move(a), move(b))
        case let .rectangle(r): kind = .rectangle(r.offsetBy(dx: dx, dy: dy))
        case let .ellipse(r): kind = .ellipse(r.offsetBy(dx: dx, dy: dy))
        case let .redaction(r, mode): kind = .redaction(r.offsetBy(dx: dx, dy: dy), mode)
        case let .spotlight(r): kind = .spotlight(r.offsetBy(dx: dx, dy: dy))
        case let .text(o, s): kind = .text(move(o), s)
        case let .highlighter(points): kind = .highlighter(points.map(move))
        case let .pen(points): kind = .pen(points.map(move))
        case let .counter(c, n): kind = .counter(move(c), n)
        }
    }
}

// MARK: - Document

@Observable
final class AnnotationDocument {
    /// Working image: the original, possibly rotated or flipped.
    private(set) var image: CGImage {
        didSet { invalidateImageCaches() }
    }
    let scale: CGFloat
    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
    /// The image was replaced (rotated, flipped, erased, background removed): the stored image must be rewritten.
    private(set) var imageTransformed = false
    /// The pixels differ from the capture (eraser, background removal): they are stored as an
    /// edited base next to the untouched original.
    private(set) var baseEdited = false
    /// The background was removed: the image is a cut-out subject on transparency.
    private(set) var subjectIsolated = false
    /// Pixelated and blurred versions of the image, computed only if a redaction uses them.
    @ObservationIgnored private var pixelatedCache: CGImage??
    @ObservationIgnored private var blurredCache: CGImage??
    @ObservationIgnored private var sampledEdgeColorCache: RGBColor??
    @ObservationIgnored private var blurredBackdropCache: CGImage??
    private static let ciContext = CIContext()

    var sampledEdgeColor: RGBColor? {
        if sampledEdgeColorCache == nil { sampledEdgeColorCache = BackgroundRenderer.sampleEdgeColor(of: image) }
        return sampledEdgeColorCache ?? nil
    }

    /// Heavily blurred version of the capture, for the “blurred capture” background.
    var blurredBackdrop: CGImage? {
        if blurredBackdropCache == nil { blurredBackdropCache = Self.makeBackdrop(image) }
        return blurredBackdropCache ?? nil
    }

    private func invalidateImageCaches() {
        pixelatedCache = nil
        blurredCache = nil
        sampledEdgeColorCache = nil
        blurredBackdropCache = nil
    }

    private static func makeBackdrop(_ image: CGImage) -> CGImage? {
        guard let small = PNGFile.downscaled(image, maxPixels: 480) else { return nil }
        let input = CIImage(cgImage: small)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = 28
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return ciContext.createCGImage(output, from: input.extent)
    }

    /// Scale of the final file: 1 when an exact pixel size is enforced.
    var outputScale: CGFloat { background?.exportPixelSize != nil ? 1 : scale }

    func redactionSource(_ mode: RedactionMode) -> CGImage? {
        switch mode {
        case .pixelate:
            if pixelatedCache == nil { pixelatedCache = Self.makePixelated(image, scale: scale) }
            return pixelatedCache ?? nil
        case .blur:
            if blurredCache == nil { blurredCache = Self.makeBlurred(image, scale: scale) }
            return blurredCache ?? nil
        case .solid:
            return nil
        }
    }

    var annotations: [Annotation] = []
    var draft: Annotation?
    var cropRect: CGRect?
    var draftCrop: CGRect?
    /// Staging (background, padding, shadow); `nil` = raw capture.
    var background: BackgroundStyle?
    var selectedID: UUID?
    var editingTextID: UUID?
    var didCopy = false

    var tool: Tool = .arrow {
        didSet {
            guard tool != oldValue else { return }
            selectedID = nil
            if oldValue == .erase, retouchActivity == nil { eraseStroke = nil }
            if tool.isRemembered { Preferences.shared.lastTool = tool }
            // The Background tool applies the last used background, without counting as a change:
            // as long as the user doesn't touch it, nothing is saved.
            if tool == .background, background == nil {
                checkpoint()
                if let defaultStyle = Preferences.shared.defaultStyle {
                    background = defaultStyle.style
                    appliedStyleID = defaultStyle.id
                    if let annotation = defaultStyle.annotation { style = annotation }
                } else {
                    background = Preferences.shared.lastBackground
                }
            }
        }
    }
    var style = AnnotationStyle()
    /// Saved style applied to this document (marker in the Styles menu).
    var appliedStyleID: UUID?
    /// Auto-redaction in progress: copy / done wait for it to finish.
    var isRedacting = false
    /// Editor zoom (1 = fit to window) and display offset; excluded from undo.
    var zoom: CGFloat = 1
    var pan: CGPoint = .zero
    /// Actual displayed scale (1 = 100%), updated by the canvas.
    var displayedScale: CGFloat = 1
    var redactionMode: RedactionMode = .solid {
        didSet { Preferences.shared.lastRedaction = redactionMode }
    }
    /// Eraser stroke being painted (image points); stays visible while the fill is computed.
    var eraseStroke: [CGPoint]?
    /// Eraser brush diameter, in image points.
    var eraseBrushSize: CGFloat = 24 {
        didSet { Preferences.shared.eraseBrushSize = eraseBrushSize }
    }
    static let eraseBrushRange: ClosedRange<CGFloat> = 4...160
    /// Pixel edit running in the background (copy / done wait for it to finish).
    var retouchActivity: RetouchActivity?

    private struct Snapshot {
        let annotations: [Annotation]
        let cropRect: CGRect?
        let background: BackgroundStyle?
        let appliedStyleID: UUID?
        let style: AnnotationStyle
        /// Version of the image in `imageSteps` (images are not kept in each snapshot).
        let imageGeneration: Int
        let baseEdited: Bool
        let subjectIsolated: Bool
        /// Name of the action this snapshot undoes (“Undo Auto-balance”), if it has one.
        var actionName: String?
    }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    /// Reversible change of the working image. An erase only keeps the pixels it changed,
    /// so a long series of strokes on a large capture doesn't keep a full image per step.
    private enum ImageStep {
        case full(before: CGImage, after: CGImage)
        case patch(PixelPatch)

        var byteCount: Int {
            switch self {
            case let .full(before, _): before.bytesPerRow * before.height
            case let .patch(patch): patch.byteCount
            }
        }
    }
    /// `imageSteps[i]` turns image generation `firstStepGeneration + i` into the next one.
    @ObservationIgnored private var imageSteps: [ImageStep] = []
    @ObservationIgnored private var firstStepGeneration = 0
    @ObservationIgnored private var imageGeneration = 0
    /// Memory allowed for the image undo history before the oldest steps are dropped.
    private static let imageHistoryBudget = 512 * 1024 * 1024
    @ObservationIgnored private var retouchWaiters: [() -> Void] = []

    init(image: CGImage, scale: CGFloat, project: CaptureProject? = nil) {
        self.image = image
        self.scale = scale
        self.annotations = project?.annotations ?? []
        self.cropRect = project?.cropRect
        self.background = project?.background
        self.appliedStyleID = project?.styleID
        self.baseEdited = project?.editedBase == true
        self.subjectIsolated = project?.subjectIsolated == true
        let preferences = Preferences.shared
        self.style = preferences.lastAnnotationStyle ?? AnnotationStyle(color: preferences.lastColor, width: preferences.lastWidth)
        // Capture styled by a saved style: also take its annotation style.
        if let styleID = project?.styleID,
           let annotation = preferences.savedStyles.first(where: { $0.id == styleID })?.annotation {
            self.style = annotation
        }
        self.redactionMode = preferences.lastRedaction
        self.eraseBrushSize = min(max(preferences.eraseBrushSize, Self.eraseBrushRange.lowerBound), Self.eraseBrushRange.upperBound)
        self.tool = preferences.lastTool
    }

    var bounds: CGRect { CGRect(origin: .zero, size: size) }

    /// Kept area of the image (crop), in points.
    var contentRect: CGRect { cropRect?.standardized.intersection(bounds) ?? bounds }

    /// Are there unsaved changes?
    var hasChanges: Bool { !undoStack.isEmpty }
    /// No undo while a pixel edit is computed: its result would land on another state.
    var canUndo: Bool { !undoStack.isEmpty && retouchActivity == nil }
    var canRedo: Bool { !redoStack.isEmpty && retouchActivity == nil }

    var selected: Annotation? {
        guard let selectedID else { return nil }
        return annotations.first { $0.id == selectedID }
    }

    /// Show color and width: a drawing tool, or a selected stylable annotation.
    var showsStyleControls: Bool {
        tool.usesStyle || (selected?.usesStyle ?? false)
    }

    /// Style shown in the inspector: the selection's, otherwise the tool's.
    var activeStyle: AnnotationStyle { selected?.style ?? style }

    /// First counter number (adjustable in the inspector).
    var counterStart = 1 {
        didSet { if counterStart != oldValue { renumberCounters() } }
    }

    var nextCounter: Int {
        let numbers = annotations.compactMap { annotation -> Int? in
            if case let .counter(_, n) = annotation.kind { return n }
            return nil
        }
        return max(numbers.max() ?? 0, counterStart - 1) + 1
    }

    /// Applies a style change to the tool and the selected annotation.
    func updateStyle(recordUndo: Bool = true, _ change: (inout AnnotationStyle) -> Void) {
        change(&style)
        Preferences.shared.lastAnnotationStyle = style
        if let selectedID, selected?.usesStyle == true {
            if recordUndo { checkpoint() }
            update(selectedID) { change(&$0.style) }
        }
    }

    // MARK: History

    /// Name of the action Undo would revert, if it has one.
    var undoActionName: String? { undoStack.last?.actionName }
    var redoActionName: String? { redoStack.last?.actionName }

    func checkpoint(named actionName: String? = nil) {
        var snapshot = self.snapshot
        snapshot.actionName = actionName
        undoStack.append(snapshot)
        redoStack.removeAll()
        // Image versions only reachable through redo are gone.
        let reachable = imageGeneration - firstStepGeneration
        if imageSteps.count > reachable { imageSteps.removeSubrange(reachable...) }
        trimHistory()
    }

    /// Keeps at most 200 undo steps, and the image history within its memory budget.
    private func trimHistory() {
        var imageBytes = imageSteps.reduce(0) { $0 + $1.byteCount }
        while !undoStack.isEmpty, undoStack.count > 200 || imageBytes > Self.imageHistoryBudget {
            undoStack.removeFirst()
            let oldest = undoStack.first?.imageGeneration ?? imageGeneration
            let drop = min(oldest - firstStepGeneration, imageSteps.count)
            if drop > 0 {
                imageBytes -= imageSteps[..<drop].reduce(0) { $0 + $1.byteCount }
                imageSteps.removeFirst(drop)
                firstStepGeneration += drop
            }
        }
    }

    func undo() {
        guard retouchActivity == nil, let snapshot = undoStack.popLast() else { return }
        var current = self.snapshot
        current.actionName = snapshot.actionName
        redoStack.append(current)
        restore(snapshot)
    }

    func redo() {
        guard retouchActivity == nil, let snapshot = redoStack.popLast() else { return }
        var current = self.snapshot
        current.actionName = snapshot.actionName
        undoStack.append(current)
        restore(snapshot)
    }

    private var snapshot: Snapshot {
        Snapshot(annotations: annotations, cropRect: cropRect, background: background, appliedStyleID: appliedStyleID, style: style,
                 imageGeneration: imageGeneration, baseEdited: baseEdited, subjectIsolated: subjectIsolated)
    }

    private func restore(_ snapshot: Snapshot) {
        annotations = snapshot.annotations
        cropRect = snapshot.cropRect
        background = snapshot.background
        appliedStyleID = snapshot.appliedStyleID
        style = snapshot.style
        moveImage(to: snapshot.imageGeneration)
        baseEdited = snapshot.baseEdited
        subjectIsolated = snapshot.subjectIsolated
        if let selectedID, !annotations.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }

    // MARK: Editing

    func add(_ annotation: Annotation) {
        checkpoint()
        annotations.append(annotation)
    }

    func annotation(_ id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    func update(_ id: UUID, _ mutate: (inout Annotation) -> Void) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        mutate(&annotations[index])
    }

    func remove(_ id: UUID) {
        annotations.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    func deleteSelected() {
        guard let selectedID else { return }
        checkpoint()
        remove(selectedID)
        renumberCounters()
    }

    /// Counters stay 1, 2, 3… with no gaps after a deletion.
    func renumberCounters() {
        let counters = annotations.indices.compactMap { index -> (Int, Int)? in
            if case let .counter(_, n) = annotations[index].kind { return (index, n) }
            return nil
        }
        for (rank, entry) in counters.sorted(by: { $0.1 < $1.1 }).enumerated() {
            if case let .counter(center, _) = annotations[entry.0].kind {
                annotations[entry.0].kind = .counter(center, counterStart + rank)
            }
        }
    }

    /// Original image with only the redactions applied (so the readable original is no longer kept).
    func bakedRedactionsImage() -> CGImage? {
        let redactions = annotations.filter { if case .redaction = $0.kind { return true } else { return false } }
        guard !redactions.isEmpty else { return nil }
        let width = image.width, height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let saved = annotations
        annotations = redactions
        AnnotationRenderer.draw(self, in: context, includeDraft: false)
        annotations = saved
        return context.makeImage()
    }

    /// Automatically redacts e-mails, card numbers, IBANs and phone numbers. Returns the number of areas.
    func redactSensitiveText() async -> Int {
        let terms = Preferences.shared.customSensitiveTerms.split(separator: "\n").map(String.init)
        let boxes = await TextRecognizer.sensitiveRegions(in: image, customTerms: terms)
        guard !boxes.isEmpty else { return 0 }
        checkpoint()
        for box in boxes {
            // Vision coordinates (0…1, origin at bottom) -> image points (origin at top).
            let rect = CGRect(
                x: box.minX * size.width - 3,
                y: (1 - box.maxY) * size.height - 3,
                width: box.width * size.width + 6,
                height: box.height * size.height + 6
            )
            annotations.append(Annotation(kind: .redaction(rect, .solid), style: style))
        }
        return boxes.count
    }

    func hitTest(_ point: CGPoint, strict: Bool = false) -> Annotation? {
        annotations.last { $0.hitTest(point, strict: strict) }
    }

    func setColor(_ color: AnnotationColor) {
        style.color = color
        style.customColor = nil
        Preferences.shared.lastColor = color
        Preferences.shared.lastAnnotationStyle = style
        if let selectedID, selected?.usesStyle == true {
            checkpoint()
            update(selectedID) { $0.style.color = color; $0.style.customColor = nil }
        }
    }

    func setWidth(_ width: StrokeWidth) {
        style.width = width
        Preferences.shared.lastWidth = width
        Preferences.shared.lastAnnotationStyle = style
        if let selectedID, selected?.usesStyle == true {
            checkpoint()
            update(selectedID) { $0.style.width = width }
        }
    }

    func setBackground(_ background: BackgroundStyle?, recordUndo: Bool = true) {
        guard background != self.background else { return }
        if recordUndo { checkpoint() }
        self.background = background
        if background == nil { appliedStyleID = nil }
        if let background { Preferences.shared.lastBackground = background }
    }

    // MARK: Rotation and flipping

    /// Rotates or flips the image; annotations and crop follow. Text stays readable.
    func apply(_ transform: ImageTransform) {
        guard let transformed = transform.apply(to: image) else { return }
        commitPendingEdits()
        checkpoint()
        let old = size
        func map(_ p: CGPoint) -> CGPoint { transform.map(p, in: old) }
        func map(_ r: CGRect) -> CGRect {
            let r = r.standardized
            return CGRect(points: [map(CGPoint(x: r.minX, y: r.minY)), map(CGPoint(x: r.maxX, y: r.maxY))])
        }
        annotations = annotations.map { annotation in
            var annotation = annotation
            switch annotation.kind {
            case let .arrow(a, b): annotation.kind = .arrow(map(a), map(b))
            case let .line(a, b): annotation.kind = .line(map(a), map(b))
            case let .rectangle(r): annotation.kind = .rectangle(map(r))
            case let .ellipse(r): annotation.kind = .ellipse(map(r))
            case let .redaction(r, mode): annotation.kind = .redaction(map(r), mode)
            case let .spotlight(r): annotation.kind = .spotlight(map(r))
            case let .highlighter(points): annotation.kind = .highlighter(points.map(map))
            case let .pen(points): annotation.kind = .pen(points.map(map))
            case let .counter(c, n): annotation.kind = .counter(map(c), n)
            case let .text(origin, string):
                // Text doesn't rotate: its center follows the image.
                let box = AnnotationRenderer.textSize(string, style: annotation.style)
                let center = map(CGPoint(x: origin.x + box.width / 2, y: origin.y + box.height / 2))
                annotation.kind = .text(CGPoint(x: center.x - box.width / 2, y: center.y - box.height / 2), string)
            }
            return annotation
        }
        cropRect = cropRect.map(map)
        draftCrop = nil
        commitImage(transformed, step: .full(before: image, after: transformed))
        zoom = 1
        pan = .zero
    }

    /// Called before a transform to commit the text being typed.
    @ObservationIgnored var commitPendingEdits: () -> Void = {}

    func resetCrop() {
        guard cropRect != nil else { return }
        checkpoint()
        cropRect = nil
    }

    // MARK: Retouching (pixel edits)

    /// Fills the brushed area with its surroundings. The stroke is in image points.
    /// Only pixels inside the crop change: a stroke spilling over the background padding does nothing there.
    func erase(stroke: [CGPoint], diameter: CGFloat) async {
        guard retouchActivity == nil, !stroke.isEmpty else { eraseStroke = nil; return }
        let source = image
        let scale = self.scale
        let content = contentRect
        let clip = PixelRect(
            x: Int((content.minX * scale).rounded(.down)), y: Int((content.minY * scale).rounded(.down)),
            width: Int((content.width * scale).rounded()), height: Int((content.height * scale).rounded())
        )
        retouchActivity = .erasing
        let result = await Task.detached(priority: .userInitiated) { () -> Inpainter.Result? in
            var mask = RetouchMask.stroke(stroke, diameter: diameter, scale: scale, width: source.width, height: source.height)
            RetouchMask.clip(&mask, width: source.width, height: source.height, to: clip)
            return Inpainter.inpaintWithPatch(source, mask: mask)
        }.value
        eraseStroke = nil
        // Rotated in the meantime: the result no longer matches the image.
        if let result, image === source {
            replaceImage(with: result.image, step: .patch(result.patch), isolatingSubject: subjectIsolated,
                         actionName: String(localized: "Erase"))
        }
        finishRetouch()
    }

    /// Isolates the main subject and makes the rest transparent.
    /// Returns false if no subject was found (nothing changes).
    func removeBackground() async -> Bool {
        guard retouchActivity == nil else { return true }
        let source = image
        retouchActivity = .removingBackground
        let result = await Task.detached(priority: .userInitiated) { SubjectIsolation.isolate(source) }.value
        if let result, image === source {
            replaceImage(with: result, step: .full(before: source, after: result), isolatingSubject: true,
                         actionName: String(localized: "Remove Background"))
        }
        finishRetouch()
        return result != nil
    }

    /// Runs `body` once no pixel edit is being computed (right away if none is).
    func whenRetouchFinishes(_ body: @escaping () -> Void) {
        if retouchActivity == nil { body() } else { retouchWaiters.append(body) }
    }

    private func finishRetouch() {
        retouchActivity = nil
        let waiters = retouchWaiters
        retouchWaiters = []
        waiters.forEach { $0() }
    }

    private func replaceImage(with result: CGImage, step: ImageStep, isolatingSubject: Bool, actionName: String) {
        commitPendingEdits()
        checkpoint(named: actionName)
        commitImage(result, step: step)
        baseEdited = true
        subjectIsolated = isolatingSubject
    }

    /// Makes `new` the working image, right after a checkpoint, recording how to go back.
    private func commitImage(_ new: CGImage, step: ImageStep) {
        imageSteps.append(step)
        imageGeneration += 1
        image = new
        imageTransformed = true
        trimHistory()
    }

    /// Brings the working image to a version of the undo history.
    private func moveImage(to target: Int) {
        guard target != imageGeneration else { return }
        var current = image
        while imageGeneration > target {
            let index = imageGeneration - 1 - firstStepGeneration
            guard imageSteps.indices.contains(index) else { break }
            switch imageSteps[index] {
            case let .full(before, _): current = before
            case let .patch(patch): current = patch.apply(to: current, undo: true) ?? current
            }
            imageGeneration -= 1
        }
        while imageGeneration < target {
            let index = imageGeneration - firstStepGeneration
            guard imageSteps.indices.contains(index) else { break }
            switch imageSteps[index] {
            case let .full(_, after): current = after
            case let .patch(patch): current = patch.apply(to: current, undo: false) ?? current
            }
            imageGeneration += 1
        }
        if current !== image {
            image = current
            imageTransformed = true
        }
    }

    // MARK: Export

    /// Final full-resolution image: cropped, annotated, with its background if any.
    func renderImage() -> CGImage? {
        let content = contentRect
        let layout = background?.layout(for: content.size) ?? (canvas: content.size, contentOrigin: .zero)
        let width = Int((layout.canvas.width * scale).rounded())
        let height = Int((layout.canvas.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }

        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Coordinates in points, origin at top left, like the annotations.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        drawComposition(in: context, includeDraft: false)
        return context.makeImage()
    }

    /// Final image, resized to the requested exact size if there is one.
    func finalImage() -> CGImage? {
        guard let image = renderImage() else { return nil }
        guard let size = background?.exportPixelSize else { return image }
        return PNGFile.resized(image, width: Int(size.width), height: Int(size.height)) ?? image
    }

    /// Draws the final composition in a coordinate space whose origin is the canvas corner.
    func drawComposition(in context: CGContext, includeDraft: Bool, hiding hiddenID: UUID? = nil) {
        let content = contentRect
        if let background {
            let layout = background.layout(for: content.size)
            let contentFrame = CGRect(origin: layout.contentOrigin, size: content.size)
            let radius = min(background.cornerRadius, content.width / 2, content.height / 2)
            let sampled = background.preset == .auto ? sampledEdgeColor : nil
            BackgroundRenderer.drawFill(background, sampled: sampled, backdrop: background.preset == .blurred ? blurredBackdrop : nil,
                                        in: CGRect(origin: .zero, size: layout.canvas), context: context)
            if subjectIsolated {
                drawCutout(in: context, frame: contentFrame, radius: radius, background: background, includeDraft: includeDraft, hiding: hiddenID)
                return
            }
            BackgroundRenderer.drawShadow(for: contentFrame, radius: radius, intensity: background.shadow, darkBackground: !background.isLight(sampled: sampled), context: context)
            context.saveGState()
            context.addPath(CGPath(roundedRect: contentFrame, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
            context.translateBy(x: contentFrame.minX - content.minX, y: contentFrame.minY - content.minY)
            AnnotationRenderer.draw(self, in: context, includeDraft: includeDraft, hiding: hiddenID)
            context.restoreGState()
            // Thin hairline: separates the content from the background, even when both are dark.
            let hairline = background.isLight(sampled: sampled) ? NSColor.black.withAlphaComponent(0.1) : NSColor.white.withAlphaComponent(0.22)
            context.saveGState()
            context.setStrokeColor(hairline.cgColor)
            context.setLineWidth(1 / max(scale, 1))
            context.addPath(CGPath(roundedRect: contentFrame.insetBy(dx: 0.25, dy: 0.25), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.strokePath()
            context.restoreGState()
        } else {
            context.saveGState()
            context.clip(to: CGRect(origin: .zero, size: content.size))
            context.translateBy(x: -content.minX, y: -content.minY)
            AnnotationRenderer.draw(self, in: context, includeDraft: includeDraft, hiding: hiddenID)
            context.restoreGState()
        }
    }

    /// Cut-out subject on a background: the shadow follows the subject's outline, not a rectangle.
    private func drawCutout(in context: CGContext, frame: CGRect, radius: CGFloat, background: BackgroundStyle,
                            includeDraft: Bool, hiding hiddenID: UUID?) {
        let content = contentRect
        let clip = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        func enterContent() {
            context.addPath(clip)
            context.clip()
            context.translateBy(x: frame.minX - content.minX, y: frame.minY - content.minY)
        }
        if background.shadow > 0 {
            let intensity = background.shadow
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -10 * intensity), blur: 30 * intensity,
                              color: NSColor.black.withAlphaComponent(0.45 * intensity).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.saveGState()
            enterContent()
            AnnotationRenderer.drawImage(image, in: bounds, context: context)
            context.restoreGState()
            context.endTransparencyLayer()
            context.restoreGState()
        }
        context.saveGState()
        enterContent()
        AnnotationRenderer.draw(self, in: context, includeDraft: includeDraft, hiding: hiddenID, drawsImage: background.shadow <= 0)
        context.restoreGState()
    }

    private static func makeBlurred(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = input.clampedToExtent()
        filter.radius = Float(14 * scale)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return ciContext.createCGImage(output, from: input.extent)
    }

    private static func makePixelated(_ image: CGImage, scale: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.pixellate()
        filter.inputImage = input.clampedToExtent()
        filter.scale = Float(16 * scale)
        filter.center = .zero
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return ciContext.createCGImage(output, from: input.extent)
    }
}

/// Pixel edit in progress.
enum RetouchActivity {
    case erasing, removingBackground

    var title: LocalizedStringResource {
        switch self {
        case .erasing: "Erasing…"
        case .removingBackground: "Removing background…"
        }
    }

    var symbol: String {
        switch self {
        case .erasing: "eraser"
        case .removingBackground: "person.and.background.dotted"
        }
    }
}

// MARK: - Geometry

extension CGRect {
    init(points: [CGPoint]) {
        guard let first = points.first else { self = .zero; return }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    init(from a: CGPoint, to b: CGPoint, square: Bool) {
        var dx = b.x - a.x
        var dy = b.y - a.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = side * (dx < 0 ? -1 : 1)
            dy = side * (dy < 0 ? -1 : 1)
        }
        self = CGRect(x: a.x, y: a.y, width: dx, height: dy).standardized
    }
}

extension CGPoint {
    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(x - a.x, y - a.y) }
        let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / lengthSquared))
        return hypot(x - (a.x + t * dx), y - (a.y + t * dy))
    }

    /// Constrains the segment a→self to a multiple of 45°.
    func snapped45(from a: CGPoint) -> CGPoint {
        let dx = x - a.x, dy = y - a.y
        let length = hypot(dx, dy)
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }
}
