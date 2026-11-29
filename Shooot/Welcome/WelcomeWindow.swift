import AppKit
import SwiftUI

/// Welcome window: on first launch, and whenever the already-running app is relaunched
/// (handy when the icon is hidden by the notch).
final class WelcomeWindowController {
    static let shared = WelcomeWindowController()
    private static let seenKey = "hasSeenWelcome"

    private var window: NSWindow?

    var shouldShowOnLaunch: Bool { !UserDefaults.standard.bool(forKey: Self.seenKey) }

    func show() {
        if window == nil {
            let host = NSHostingView(rootView: WelcomeView { [weak self] in self?.close() })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 480, height: 520),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(host.fittingSize)
            window.center()
            self.window = window
        }
        // Activation has been "cooperative" since macOS 14: force the window order too.
        NSApp.activate()
        window?.orderFrontRegardless()
        window?.makeKey()
        UserDefaults.standard.set(true, forKey: Self.seenKey)
    }

    func close() {
        window?.close()
    }
}

private struct WelcomeView: View {
    let onDone: () -> Void
    @State private var isGranted = ScreenPermission.isGranted
    @State private var hasRequested = ScreenPermission.hasRequested
    @State private var didOpenSettings = false
    /// Asked during this session: coming back to Shooot then likely means a visit to System Settings.
    @State private var isAwaitingReturn = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: "Shooot")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(verbatim: version)
                    .font(Theme.readout(11, .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 14)

            Viewfinder()
                .padding(.bottom, 12)

            InfoRow(title: "Screen Recording", subtitle: permissionStatus) {
                permissionAccessory
            }
            do {
                Text("macOS calls this permission “Screen Recording”, but Shooot never films your screen: it only takes a picture when you ask, and keeps it on your Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 10)
            }
            Divider()
            InfoRow(title: "Capture the whole screen") {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(verbatim: Preferences.shared.shortcuts[.captureScreen]?.display ?? "—")
                        .font(Theme.readout(14))
                        .foregroundStyle(.secondary)
                    if let shortcut = Preferences.shared.shortcuts[.captureScreen] {
                        Text(verbatim: shortcut.spelled)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider()

            Text("Shooot lives in the menu bar. If the notch hides its icon, open Shooot again to bring this window back.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(PanelSecondaryButtonStyle())
                Button("Try It Now") {
                    onDone()
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        CaptureController.shared.captureArea()
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!isGranted)
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 28)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 480)
        // Back from System Settings (or from the system prompt): offer the relaunch macOS may need.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isAwaitingReturn && !isGranted { didOpenSettings = true }
        }
        .task {
            while !Task.isCancelled {
                isGranted = ScreenPermission.isGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var permissionStatus: LocalizedStringKey {
        if isGranted { return "Allowed" }
        // macOS often applies the permission only once the app has relaunched.
        if didOpenSettings { return "Turned it on? Relaunch to finish." }
        if hasRequested { return "Turn it on in System Settings" }
        return "Required to capture"
    }

    @ViewBuilder
    private var permissionAccessory: some View {
        if isGranted {
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 10) {
                Circle()
                    .fill(Theme.signal)
                    .frame(width: 7, height: 7)
                if didOpenSettings {
                    Button("Relaunch Shooot") { AppRelauncher.relaunch() }
                } else if hasRequested {
                    Button("Open Settings…") {
                        ScreenPermission.openSettings()
                        didOpenSettings = true
                    }
                } else {
                    // First time: the system prompt explains and links to System Settings itself.
                    Button("Allow…") {
                        ScreenPermission.request()
                        hasRequested = true
                        isAwaitingReturn = true
                    }
                }
            }
        }
    }
}

/// Viewfinder: the AF brackets frame the app's main gesture.
private struct Viewfinder: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.panel)

            ThirdsGrid()
                .stroke(.white.opacity(0.06), lineWidth: 0.5)

            AFBrackets(length: 20)
                .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                .padding(24)

            VStack(spacing: 6) {
                Text(verbatim: Preferences.shared.shortcuts[.captureArea]?.display ?? "—")
                    .font(Theme.readout(40, .medium))
                    .tracking(2)
                    .foregroundStyle(.white)
                if let shortcut = Preferences.shared.shortcuts[.captureArea] {
                    Text(verbatim: shortcut.spelled)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                Text("Frame an area to capture it")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

/// Rule-of-thirds grid, as in a viewfinder.
nonisolated private struct ThirdsGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for fraction in [1.0 / 3, 2.0 / 3] {
            path.move(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * fraction, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * fraction))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * fraction))
        }
        return path
    }
}

private struct InfoRow<Accessory: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            accessory
        }
        .padding(.vertical, 11)
    }
}

enum AppRelauncher {
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
