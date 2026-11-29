import CoreGraphics
import Foundation

/// Text format of a picked colour. Every format is valid CSS.
nonisolated enum ColorFormat: String, CaseIterable, Identifiable, Sendable {
    case hex, rgb, hsl

    var id: String { rawValue }

    /// Short name shown in the loupe (not localized: these are CSS names).
    var label: String {
        switch self {
        case .hex: "HEX"
        case .rgb: "RGB"
        case .hsl: "HSL"
        }
    }

    var next: ColorFormat {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    var previous: ColorFormat {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + all.count - 1) % all.count]
    }
}

/// A colour in gamma-encoded sRGB, components clamped to 0…1.
///
/// Out-of-gamut colours (a saturated Display P3 red, for instance) are clipped
/// per component: the copied value is the closest one a CSS `#RRGGBB` can express.
nonisolated struct SRGBColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    private static func clamp(_ value: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), 1)
    }

    /// 8-bit channel value, rounded to the nearest integer (0.5 rounds up).
    private static func byte(_ value: Double) -> Int { Int((value * 255).rounded()) }

    /// 8-bit components, as written in HEX and RGB.
    var bytes: (red: Int, green: Int, blue: Int, alpha: Int) {
        (Self.byte(red), Self.byte(green), Self.byte(blue), Self.byte(alpha))
    }

    /// Fully opaque once rounded to 8 bits (screen pixels always are).
    var isOpaque: Bool { bytes.alpha == 255 }

    /// Hue in degrees (0–359), saturation and lightness in percent, all rounded.
    /// Computed from the 8-bit values, so HSL describes exactly the same colour as HEX and RGB.
    var hsl: (hue: Int, saturation: Int, lightness: Int) {
        let b = bytes
        let r = Double(b.red) / 255, g = Double(b.green) / 255, bl = Double(b.blue) / 255
        let maxC = max(r, g, bl), minC = min(r, g, bl)
        let delta = maxC - minC
        let lightness = (maxC + minC) / 2
        guard delta > 0 else { return (0, 0, Int((lightness * 100).rounded())) }

        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        switch maxC {
        case r: hue = ((g - bl) / delta).truncatingRemainder(dividingBy: 6)
        case g: hue = (bl - r) / delta + 2
        default: hue = (r - g) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (Int(hue.rounded()) % 360, Int((saturation * 100).rounded()), Int((lightness * 100).rounded()))
    }

    /// Text copied to the clipboard. Alpha is written only when the colour is translucent.
    func formatted(_ format: ColorFormat) -> String {
        let b = bytes
        switch format {
        case .hex:
            let rgb = String(format: "#%02X%02X%02X", b.red, b.green, b.blue)
            return isOpaque ? rgb : rgb + String(format: "%02X", b.alpha)
        case .rgb:
            return isOpaque
                ? "rgb(\(b.red), \(b.green), \(b.blue))"
                : "rgba(\(b.red), \(b.green), \(b.blue), \(alphaText))"
        case .hsl:
            let h = hsl
            return isOpaque
                ? "hsl(\(h.hue), \(h.saturation)%, \(h.lightness)%)"
                : "hsla(\(h.hue), \(h.saturation)%, \(h.lightness)%, \(alphaText))"
        }
    }

    /// Alpha with at most two decimals, without trailing zeros ("0.5", "0.33").
    private var alphaText: String {
        String(format: "%g", (alpha * 100).rounded() / 100)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// Reads one pixel of a captured image as sRGB.
///
/// Screen captures are tagged with the display's colour space (Display P3 on recent Macs,
/// or the display's own ICC profile). Copying the raw bytes would give P3 values that
/// look wrong once pasted into CSS, which assumes sRGB. The pixel is therefore drawn into
/// a floating-point extended-sRGB context, so ColorSync converts it from whatever profile
/// the image carries (the same conversion Digital Color Meter's "sRGB" mode performs),
/// without 8-bit rounding and without clipping until `SRGBColor` clamps it.
nonisolated enum ColorSampler {
    /// `x`, `y`: pixel coordinates, origin at the top-left of the image.
    static func sample(_ image: CGImage, x: Int, y: Int) -> SRGBColor? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.extendedSRGB)
        else { return nil }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue
            | CGImageByteOrderInfo.order32Little.rawValue
        guard let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16,
            space: space, bitmapInfo: bitmapInfo
        ) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        guard let data = context.data else { return nil }
        let c = data.bindMemory(to: Float.self, capacity: 4)
        let alpha = Double(c[3])
        // Premultiplied storage: divide back to get the straight colour.
        let divisor = alpha > 0 ? alpha : 1
        return SRGBColor(
            red: Double(c[0]) / divisor,
            green: Double(c[1]) / divisor,
            blue: Double(c[2]) / divisor,
            alpha: alpha
        )
    }
}
