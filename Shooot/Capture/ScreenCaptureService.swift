import AppKit
import ScreenCaptureKit

/// Frozen image of a screen, at its native resolution.
struct DisplaySnapshot {
    let screen: NSScreen
    let image: CGImage

    /// Pixels per point (2 on a Retina display).
    var scale: CGFloat { CGFloat(image.width) / screen.frame.width }
}

/// Window visible at capture time.
struct WindowInfo {
    let window: SCWindow
    /// Frame in global Cocoa coordinates (origin at the bottom-left of the main screen).
    let frame: CGRect
    let appName: String
}

/// Everything frozen at trigger time: screens + windows (front to back).
struct CaptureSnapshot {
    let displays: [DisplaySnapshot]
    let windows: [WindowInfo]
}

/// Final result of a capture.
struct CaptureResult {
    let image: CGImage
    let scale: CGFloat
    /// Source screen, where the thumbnail is shown.
    let screen: NSScreen?
    var kind: CaptureKind = .area
    /// Frontmost app (and window) at capture time, for the file name.
    var appName: String?
    var windowTitle: String?
    /// Enforced pixel size (social networks…): no downscaling on export or paste.
    var exactSize = false

    var pointSize: CGSize {
        CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    }
}

/// Carries a non-`Sendable` value between tasks on the same actor.
nonisolated struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
}

enum ScreenCaptureService {
    /// Last known shareable content: screens rarely change, so they can be captured
    /// without waiting for the up-to-date window list.
    private static var cachedContent: SCShareableContent?

    /// Warms up ScreenCaptureKit (at launch) so the first capture is instant.
    static func warmUp() {
        if ScreenPermission.isGranted {
            Task { cachedContent = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        }
        // Screen plugged in, unplugged, wake from sleep: the cache is no longer reliable.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { cachedContent = nil }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { cachedContent = nil }
        }
    }

    /// Captures using the cache; if the cache is stale (error), retries with fresh content.
    static func snapshotWithFallback(onFreshWindows: @escaping ([WindowInfo]) -> Void = { _ in }) async throws -> CaptureSnapshot {
        do {
            return try await snapshot(onFreshWindows: onFreshWindows)
        } catch where cachedContent != nil {
            cachedContent = nil
            return try await snapshot(onFreshWindows: onFreshWindows)
        }
    }

    /// Snapshots all screens at once (without the cursor or Shooot's windows),
    /// and records the visible windows for window mode.
    /// With the cache, the selection doesn't wait for the window list: `onFreshWindows`
    /// receives the up-to-date list as soon as it arrives.
    static func snapshot(onFreshWindows: @escaping ([WindowInfo]) -> Void = { _ in }) async throws -> CaptureSnapshot {
        // The up-to-date window list is requested in parallel with the screen captures.
        let freshContent = Task { UncheckedBox(value: try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) }
        // With "Hide desktop icons", the exclusion list must be up to date
        // (otherwise a thumbnail or pin opened since would show up in the capture).
        let useCache = cachedContent != nil && !Preferences.shared.hideDesktopIcons
        let content = useCache ? cachedContent! : try await freshContent.value.value
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        // Desktop icons: Finder windows below the normal level.
        let hiddenWindows = Preferences.shared.hideDesktopIcons
            ? content.windows.filter { $0.owningApplication?.bundleIdentifier == "com.apple.finder" && $0.windowLayer < 0 }
            : []
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }

        // All screens are captured at the same time: the selection appears faster.
        var pending: [(screen: NSScreen, task: Task<CGImage, Error>)] = []
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == displayID })
            else { continue }

            let filter = hiddenWindows.isEmpty
                ? SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
                : SCContentFilter(display: display, excludingWindows: ownWindows + hiddenWindows)
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = Int(screen.frame.width * scale)
            config.height = Int(screen.frame.height * scale)
            config.showsCursor = false
            config.captureResolution = .best

            pending.append((screen, Task { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }))
        }
        var displays: [DisplaySnapshot] = []
        for entry in pending {
            displays.append(DisplaySnapshot(screen: entry.screen, image: try await entry.task.value))
        }
        if useCache {
            // Cached windows right away; the fresh list follows without delaying the selection.
            Task {
                guard let fresh = try? await freshContent.value.value else { return }
                cachedContent = fresh
                onFreshWindows(visibleWindows(from: fresh, excluding: ownPID))
            }
            return CaptureSnapshot(displays: displays, windows: visibleWindows(from: content, excluding: ownPID))
        }
        let windowsContent = (try? await freshContent.value.value) ?? content
        cachedContent = windowsContent

        return CaptureSnapshot(displays: displays, windows: visibleWindows(from: windowsContent, excluding: ownPID))
    }

    /// Visible normal windows, sorted front to back.
    private static func visibleWindows(from content: SCShareableContent, excluding ownPID: pid_t) -> [WindowInfo] {
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0

        return content.windows
            .filter { window in
                window.windowLayer == 0
                    && window.isOnScreen
                    && rank[window.windowID] != nil
                    && window.frame.width >= 40 && window.frame.height >= 40
                    && window.owningApplication?.processID != ownPID
            }
            .sorted { (rank[$0.windowID] ?? .max) < (rank[$1.windowID] ?? .max) }
            .map { window in
                // Quartz coordinates (origin at top) -> Cocoa (origin at bottom).
                let f = window.frame
                let frame = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
                return WindowInfo(window: window, frame: frame, appName: window.owningApplication?.applicationName ?? "")
            }
    }

    /// Captures a single window, crisp even if it is partially hidden.
    static func capture(_ info: WindowInfo, withShadow: Bool) async throws -> (image: CGImage, scale: CGFloat) {
        let filter = SCContentFilter(desktopIndependentWindow: info.window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = !withShadow
        config.shouldBeOpaque = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, scale)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
