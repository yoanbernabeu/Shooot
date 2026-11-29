import AppKit
import QuartzCore

/// Pixel-accurate loupe: grid, outlined center pixel, hex color and coordinates.
nonisolated final class LoupeLayer: CALayer {
    private static let pixelCount = 15          // odd, so there is a center pixel
    /// Size of a magnified pixel: 9 pt gives a 135 pt loupe (larger for the colour picker).
    private let pixelSize: CGFloat
    private static let footerHeight: CGFloat = 30

    private let clipLayer = CALayer()
    private let zoomLayer = CALayer()
    private let gridLayer = CAShapeLayer()
    private let centerLayer = CAShapeLayer()
    private let footerLayer = CALayer()
    private let swatchLayer = CALayer()
    private let hexLayer = CATextLayer()
    private let coordsLayer = CATextLayer()

    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    /// Color of the targeted pixel (for "C": copy the color).
    private(set) var currentHex: String?

    init(contentsScale scale: CGFloat, pixelSize: CGFloat = 9) {
        self.pixelSize = pixelSize
        super.init()
        contentsScale = scale
        setup()
    }

    override init(layer: Any) {
        pixelSize = (layer as? LoupeLayer)?.pixelSize ?? 9
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        let zoomSide = CGFloat(Self.pixelCount) * pixelSize
        let size = CGSize(width: zoomSide, height: zoomSide + Self.footerHeight)
        bounds = CGRect(origin: .zero, size: size)

        // Drop shadow on the container, rounded clipping on the child layer.
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.45
        shadowRadius = 16
        shadowOffset = CGSize(width: 0, height: -6)
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)

        clipLayer.frame = bounds
        clipLayer.cornerRadius = 10
        clipLayer.cornerCurve = .continuous
        clipLayer.masksToBounds = true
        clipLayer.backgroundColor = Theme.panelNS.cgColor
        clipLayer.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        clipLayer.borderWidth = 0.5
        addSublayer(clipLayer)

        let zoomFrame = CGRect(x: 0, y: Self.footerHeight, width: zoomSide, height: zoomSide)
        zoomLayer.frame = zoomFrame
        zoomLayer.magnificationFilter = .nearest
        zoomLayer.contentsGravity = .resize
        clipLayer.addSublayer(zoomLayer)

        let grid = CGMutablePath()
        for i in 1..<Self.pixelCount {
            let offset = CGFloat(i) * pixelSize
            grid.move(to: CGPoint(x: offset, y: 0)); grid.addLine(to: CGPoint(x: offset, y: zoomSide))
            grid.move(to: CGPoint(x: 0, y: offset)); grid.addLine(to: CGPoint(x: zoomSide, y: offset))
        }
        gridLayer.frame = zoomFrame
        gridLayer.path = grid
        gridLayer.strokeColor = NSColor.white.withAlphaComponent(0.07).cgColor
        gridLayer.lineWidth = 0.5
        clipLayer.addSublayer(gridLayer)

        let center = CGFloat(Self.pixelCount / 2) * pixelSize
        let centerRect = CGRect(x: center, y: center, width: pixelSize, height: pixelSize)
        centerLayer.frame = zoomFrame
        centerLayer.path = CGPath(rect: centerRect.insetBy(dx: -0.5, dy: -0.5), transform: nil)
        centerLayer.strokeColor = Theme.signalNS.cgColor
        centerLayer.fillColor = nil
        centerLayer.lineWidth = 1.5
        centerLayer.shadowColor = NSColor.black.cgColor
        centerLayer.shadowOpacity = 0.8
        centerLayer.shadowRadius = 1
        centerLayer.shadowOffset = .zero
        clipLayer.addSublayer(centerLayer)

        // Footer: color swatch, hex value, coordinates.
        footerLayer.frame = CGRect(x: 0, y: 0, width: zoomSide, height: Self.footerHeight)
        let separator = CALayer()
        separator.frame = CGRect(x: 0, y: Self.footerHeight - 0.5, width: zoomSide, height: 0.5)
        separator.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
        footerLayer.addSublayer(separator)

        swatchLayer.frame = CGRect(x: 10, y: (Self.footerHeight - 12) / 2, width: 12, height: 12)
        swatchLayer.cornerRadius = 3.5
        swatchLayer.cornerCurve = .continuous
        swatchLayer.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        swatchLayer.borderWidth = 0.5
        footerLayer.addSublayer(swatchLayer)

        for (text, frame, alignment) in [
            (hexLayer, CGRect(x: 28, y: 8, width: 60, height: 15), CATextLayerAlignmentMode.left),
            (coordsLayer, CGRect(x: zoomSide - 70, y: 8, width: 60, height: 15), CATextLayerAlignmentMode.right),
        ] {
            text.frame = frame
            text.alignmentMode = alignment
            text.contentsScale = contentsScale
            footerLayer.addSublayer(text)
        }
        clipLayer.addSublayer(footerLayer)
    }

    func update(image: CGImage, pixelX: Int, pixelY: Int, pointLabel: (Int, Int)) {
        let n = Self.pixelCount
        let half = n / 2
        let requested = CGRect(x: pixelX - half, y: pixelY - half, width: n, height: n)
        let available = requested.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        guard let context = CGContext(
            data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: n, height: n))
        context.interpolationQuality = .none

        if !available.isNull, let crop = image.cropping(to: available) {
            // Image pixels have their origin at the top; the context, at the bottom.
            let x = available.minX - requested.minX
            let yFromTop = available.minY - requested.minY
            let y = CGFloat(n) - yFromTop - available.height
            context.draw(crop, in: CGRect(x: x, y: y, width: available.width, height: available.height))
        }

        zoomLayer.contents = context.makeImage()

        // Center pixel: row `half` from the top in the context's memory.
        var hex = "—"
        if let data = context.data {
            let bytes = data.bindMemory(to: UInt8.self, capacity: n * n * 4)
            let offset = (half * n + half) * 4
            let r = bytes[offset], g = bytes[offset + 1], b = bytes[offset + 2]
            hex = String(format: "#%02X%02X%02X", r, g, b)
            currentHex = hex
            swatchLayer.backgroundColor = CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }

        let font = Theme.readoutNS(12, .medium)
        hexLayer.string = NSAttributedString(string: hex, attributes: [.font: font, .foregroundColor: NSColor.white])
        coordsLayer.string = NSAttributedString(
            string: "\(pointLabel.0), \(pointLabel.1)",
            attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.5)]
        )
    }

    /// Replaces the footer's hex and coordinates with a custom readout
    /// (colour picker: the value in the chosen format, and the format's name on the right).
    func setReadout(value: String, tag: String, swatch: CGColor) {
        let zoomSide = CGFloat(Self.pixelCount) * pixelSize
        let font = Theme.readoutNS(12, .medium)
        let valueText = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.white])
        let tagText = NSAttributedString(string: tag, attributes: [
            .font: Theme.readoutNS(11, .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.5),
        ])
        let tagWidth = ceil(tagText.size().width)
        let available = zoomSide - 28 - 10
        // The tag gives way to the value when both don't fit.
        let showsTag = ceil(valueText.size().width) + 8 + tagWidth <= available
        hexLayer.frame = CGRect(x: 28, y: 8, width: showsTag ? available - tagWidth - 8 : available, height: 15)
        hexLayer.string = valueText
        coordsLayer.frame = CGRect(x: zoomSide - 10 - tagWidth, y: 8, width: tagWidth, height: 15)
        coordsLayer.string = showsTag ? tagText : nil
        swatchLayer.backgroundColor = swatch
    }
}
