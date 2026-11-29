import AppKit
import CoreMedia

/// Records, during a video, what the Video studio needs to redraw the pointer and place
/// zooms: pointer positions, clicks and cursor shapes. Keystrokes, when asked for, are
/// recorded by `KeystrokeRecorder`.
///
/// Times are taken on the host clock (ScreenCaptureKit's and the camera's clock) and
/// shifted to source time at the end, once the studio video's first frame is known.
/// Mouse events come from NSEvent monitors, which need no Accessibility permission.
final class RecordingEventRecorder {
    private let target: RecordingTarget
    private let cursorsFolder: URL
    /// Recorded content in global Cocoa coordinates; follows a recorded window.
    private var content: CGRect
    /// Size of a recorded window at the start (the video's size), which it may not keep.
    private let windowSize: CGSize?
    private var track = PointerTrack()
    private var clicks: [RecordingEvents.Click] = []
    /// Buttons held down: index of their click, where and when they went down.
    private var pressed: [Int: (index: Int, location: CGPoint, time: Double)] = [:]
    private var catalog = CursorImageCatalog<Data>()
    private var cursorImages: [RecordingEvents.CursorImage] = []
    private var currentImage: Int?
    private var timers: [Timer] = []
    private var monitors: [Any] = []

    init(target: RecordingTarget, cursorsFolder: URL) {
        self.target = target
        self.cursorsFolder = cursorsFolder
        content = switch target {
        case let .area(rect, screen): rect.intersection(screen.frame)
        case let .window(info, _): info.frame
        case let .screen(screen): screen.frame
        }
        if case .window = target { windowSize = content.size } else { windowSize = nil }
    }

    isolated deinit {
        stop()
    }

    /// Host-clock time, in seconds.
    static func now() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    func start() {
        guard timers.isEmpty else { return }
        sampleCursorShape()
        samplePointer()
        // About 120 samples per second while the pointer moves; still positions cost nothing.
        timers.append(schedule(every: 1.0 / 120) { $0.samplePointer() })
        timers.append(schedule(every: 0.1) { $0.sampleCursorShape() })
        if case let .window(info, _) = target {
            let windowID = info.window.windowID
            timers.append(schedule(every: 0.25) { $0.followWindow(windowID) })
        }

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type, button = event.buttonNumber
            MainActor.assumeIsolated { self?.mouse(type, button: button) }
        }) { monitors.append(global) }
        // Clicks on Shooot's own windows (the camera bubble, the menu bar timer).
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.mouse(event.type, button: event.buttonNumber)
            return event
        }) { monitors.append(local) }
    }

    func stop() {
        timers.forEach { $0.invalidate() }
        timers.removeAll()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// Everything recorded, in source time (`origin` = host time of the studio video's
    /// first frame).
    func events(origin: Double, pixelSize: CGSize) -> RecordingEvents {
        var events = RecordingEvents(pointSize: target.pointSize, pixelSize: pixelSize)
        events.cursor = RecordingEventMath.rebase(track.samples, origin: origin)
        events.clicks = RecordingEventMath.rebase(clicks, origin: origin)
        events.cursorImages = cursorImages
        return events
    }

    // MARK: - Sampling

    private func schedule(every interval: TimeInterval, _ action: @escaping @MainActor (RecordingEventRecorder) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        timer.tolerance = interval / 10
        // `.common`: keeps sampling while a menu is open or a window is dragged.
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Normalised position in the video of a global Cocoa point.
    private func position(of point: CGPoint) -> CGPoint {
        guard let windowSize else { return RecordingEventMath.normalise(point, in: content) }
        return RecordingEventMath.normalise(point, inWindow: content, recordedSize: windowSize)
    }

    private func samplePointer() {
        let position = self.position(of: NSEvent.mouseLocation)
        track.add(t: Self.now(), position: position, image: currentImage)
    }

    private func mouse(_ type: NSEvent.EventType, button: Int) {
        let time = Self.now()
        let location = NSEvent.mouseLocation
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let position = self.position(of: location)
            let kind: RecordingEvents.Click.Button = switch type {
            case .leftMouseDown: .left
            case .rightMouseDown: .right
            default: .other
            }
            clicks.append(RecordingEvents.Click(t: time, x: position.x, y: position.y, button: kind))
            pressed[button] = (clicks.count - 1, location, time)
        default:
            guard let down = pressed.removeValue(forKey: button), clicks.indices.contains(down.index) else { return }
            let distance = hypot(location.x - down.location.x, location.y - down.location.y)
            clicks[down.index].end = RecordingEventMath.clickEnd(down: down.time, up: time, distance: distance)
        }
    }

    /// A recorded window that moves: positions stay relative to it.
    private func followWindow(_ windowID: CGWindowID) {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let quartz = CGRect(dictionaryRepresentation: bounds),
              let mainHeight = NSScreen.screens.first?.frame.height
        else { return }
        content = RecordingEventMath.cocoaRect(fromQuartz: quartz, mainDisplayHeight: mainHeight)
    }

    /// Current cursor shape: each new one is written once to `cursors/`.
    private func sampleCursorShape() {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        guard let key = image.tiffRepresentation else { return }
        if let known = catalog.existingIndex(for: key) {
            currentImage = known
            return
        }
        // Unwritable shape: stays unknown (the previous one is kept) and is tried again.
        guard let png = Self.png(of: image) else { return }
        let index = catalog.index(for: key).index
        let file = "\(index).png"
        try? png.write(to: cursorsFolder.appendingPathComponent(file), options: .atomic)
        cursorImages.append(RecordingEvents.CursorImage(file: file, size: image.size, hotSpot: cursor.hotSpot))
        currentImage = index
    }

    /// The cursor at its sharpest resolution, as PNG.
    private static func png(of image: NSImage) -> Data? {
        let pixels = image.representations.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }.max { $0.width < $1.width }
        let width = Int(max(pixels?.width ?? 0, image.size.width * 2))
        let height = Int(max(pixels?.height ?? 0, image.size.height * 2))
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(
                  bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        bitmap.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
