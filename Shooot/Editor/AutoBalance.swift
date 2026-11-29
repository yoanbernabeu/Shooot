import CoreGraphics
import SwiftUI

// MARK: - Auto-balance

/// One click: trims the empty margins around the content and centers it on a background, ready to post.
/// The trim is an ordinary crop, adjustable afterwards with the Crop tool.
extension AnnotationDocument {
    enum AutoBalanceOutcome: Equatable {
        case balanced
        /// The margins are already tight and a background is set: nothing was changed.
        case nothingToTrim
        /// Uniform image: there is no content to frame.
        case noContent
    }

    /// Runs auto-balance and reports quietly when there is nothing to do.
    func performAutoBalance() {
        switch autoBalance() {
        case .balanced: break
        case .nothingToTrim:
            HUD.shared.show(symbol: "viewfinder", title: "Nothing to trim", detail: String(localized: "The margins are already balanced."))
        case .noContent:
            HUD.shared.show(symbol: "viewfinder", title: "No content to frame")
        }
    }

    func autoBalance() -> AutoBalanceOutcome {
        commitPendingEdits()
        // Works inside the current crop: a crop the user already made is respected.
        let region = contentRect
        let pixelRegion = CGRect(x: region.minX * scale, y: region.minY * scale, width: region.width * scale, height: region.height * scale).integral
        guard let detection = ContentBounds.detect(in: image, region: pixelRegion, scale: scale) else { return .noContent }

        var crop = CGRect(x: detection.rect.minX / scale, y: detection.rect.minY / scale,
                          width: detection.rect.width / scale, height: detection.rect.height / scale)
        // Annotations stay attached: an arrow or a label drawn in the margin is kept whole.
        for annotation in annotations where annotation.bounds.intersects(region) {
            crop = crop.union(annotation.bounds)
        }
        crop = crop.intersection(region)
        let local = crop.offsetBy(dx: -region.minX, dy: -region.minY)
        let trims = ContentBounds.trims(local, in: region.size)
        // Already tight but not staged yet: still centered on a background, ready to post.
        guard trims || background == nil else { return .nothingToTrim }

        checkpoint(named: String(localized: "Auto-balance"))
        draftCrop = nil
        if trims { cropRect = crop == bounds ? nil : crop }

        var style: BackgroundStyle
        if let background {
            style = background
        } else if let defaultStyle = Preferences.shared.defaultStyle {
            style = defaultStyle.style
            appliedStyleID = defaultStyle.id
            if let annotation = defaultStyle.annotation { self.style = annotation }
        } else {
            style = Preferences.shared.lastBackground
        }
        // Centered on the background means some background around it.
        if style.padding < 1 { style.padding = BackgroundStyle().padding }
        if detection.isShadowedWindow {
            // The native shadow was trimmed: the background's shadow and corners take over,
            // rounded at least like the window itself so no transparent corner shows.
            style.cornerRadius = max(style.cornerRadius, min(28, (detection.cornerRadius / scale).rounded()))
            if style.shadow < 0.3 { style.shadow = BackgroundStyle().shadow }
        }
        setBackground(style, recordUndo: false)
        zoom = 1
        pan = .zero
        // The Crop tool shows the raw image: switch to Background so the result is visible and adjustable.
        if tool == .crop { tool = .background }
        return .balanced
    }
}
