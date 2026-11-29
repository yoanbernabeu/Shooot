import CoreGraphics
import Foundation
import Testing

@Suite struct CameraMathTests {
    // MARK: Device choice

    @Test func keepsTheChosenCameraWhileConnected() {
        #expect(CameraMath.deviceID(preferred: "usb", available: ["built-in", "usb"], systemDefault: "built-in") == "usb")
    }

    @Test func aMissingCameraFallsBackToTheSystemChoice() {
        #expect(CameraMath.deviceID(preferred: "iphone", available: ["built-in", "usb"], systemDefault: "usb") == "usb")
        #expect(CameraMath.deviceID(preferred: nil, available: ["built-in", "usb"], systemDefault: "usb") == "usb")
    }

    @Test func withoutASystemChoiceTheFirstCameraIsUsed() {
        #expect(CameraMath.deviceID(preferred: "gone", available: ["built-in"], systemDefault: "gone-too") == "built-in")
        #expect(CameraMath.deviceID(preferred: nil, available: [], systemDefault: nil) == nil)
    }

    // MARK: Bubble geometry

    @Test func standardPositionIsBottomRightInside() {
        let reference = CGRect(x: 100, y: 50, width: 800, height: 600)
        let frame = CameraBubbleAnchor.standard.frame(side: 170, in: reference)
        #expect(frame == CGRect(x: 900 - 24 - 170, y: 50 + 24, width: 170, height: 170))
    }

    @Test func anchorFollowsTheNearestCorner() {
        let reference = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let frame = CGRect(x: 30, y: 600, width: 120, height: 120)
        let anchor = CameraBubbleAnchor.nearest(to: frame, in: reference)
        #expect(anchor == CameraBubbleAnchor(corner: .topLeft, inset: CGSize(width: 30, height: 80)))
        // Same distance from the same corner of another target.
        let other = CGRect(x: 2000, y: 100, width: 400, height: 300)
        #expect(anchor.frame(side: 120, in: other) == CGRect(x: 2030, y: 100 + 300 - 80 - 120, width: 120, height: 120))
    }

    @Test func anchorRoundTripsInEveryCorner() {
        let reference = CGRect(x: -500, y: -200, width: 1200, height: 900)
        for frame in [CGRect(x: -480, y: -180, width: 170, height: 170), CGRect(x: 500, y: -150, width: 170, height: 170),
                      CGRect(x: -400, y: 500, width: 170, height: 170), CGRect(x: 480, y: 480, width: 170, height: 170)] {
            let anchor = CameraBubbleAnchor.nearest(to: frame, in: reference)
            #expect(anchor.frame(side: 170, in: reference) == frame)
        }
    }

    @Test func clampKeepsTheBubbleOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(CameraMath.clamp(CGRect(x: 950, y: -20, width: 120, height: 120), to: screen) == CGRect(x: 880, y: 0, width: 120, height: 120))
        #expect(CameraMath.clamp(CGRect(x: 10, y: 10, width: 120, height: 120), to: screen) == CGRect(x: 10, y: 10, width: 120, height: 120))
    }

    @Test func roundedCornersAreSmallerThanACircle() {
        #expect(CameraBubbleShape.circle.cornerRadius(side: 170) == 85)
        #expect(CameraBubbleShape.rounded.cornerRadius(side: 170) < 85)
        #expect(CameraBubbleSize.small.side < CameraBubbleSize.medium.side && CameraBubbleSize.medium.side < CameraBubbleSize.large.side)
    }

    // MARK: Recorded size

    private func size(_ width: Int, _ height: Int) -> CGSize {
        let size = CameraMath.recordedSize(width: width, height: height)
        return CGSize(width: size.width, height: size.height)
    }

    @Test func recordedSizeIsCappedAt1080p() {
        #expect(size(1280, 720) == CGSize(width: 1280, height: 720))
        #expect(size(3840, 2160) == CGSize(width: 1920, height: 1080))
        #expect(size(1920, 1440) == CGSize(width: 1440, height: 1080))
        // Portrait (Continuity Camera held upright).
        #expect(size(2160, 3840) == CGSize(width: 1080, height: 1920))
    }
}
