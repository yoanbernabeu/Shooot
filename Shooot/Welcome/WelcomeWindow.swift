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
    /// System Settings came to the front since Shooot asked (from our button or the system prompt).
    @State private var visitedSettings = false
    /// Back from System Settings without the permission showing yet: macOS may need a relaunch.
    @State private var needsRelaunch = false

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

            InfoRow(
                title: "Screen Recording",
                subtitle: permissionStatus,
                subtitleLink: needsRelaunch && !isGranted ? InfoRowLink(title: "Open Settings…") { ScreenPermission.openSettings() } : nil
            ) {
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
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if hasRequested, app?.bundleIdentifier == "com.apple.systempreferences" { visitedSettings = true }
        }
        // Back from System Settings: offer the relaunch macOS may need to apply the permission.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visitedSettings && !isGranted { needsRelaunch = true }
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
        if needsRelaunch { return "Turned it on? Relaunch to finish." }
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
                if needsRelaunch {
                    Button("Relaunch Shooot") { AppRelauncher.relaunch() }
                } else if hasRequested {
                    Button("Open Settings…") { ScreenPermission.openSettings() }
                } else {
                    // First time: the system prompt explains and links to System Settings itself.
                    Button("Allow…") {
                        ScreenPermission.request()
                        hasRequested = true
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

/// Quiet secondary action, shown as a text link after a row's subtitle.
private struct InfoRowLink {
    let title: LocalizedStringKey
    let action: () -> Void
}

private struct InfoRow<Accessory: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    var subtitleLink: InfoRowLink?
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                if let subtitle {
                    HStack(spacing: 6) {
                        Text(subtitle)
                        if let subtitleLink {
                            Button(subtitleLink.title, action: subtitleLink.action)
                                .buttonStyle(.plain)
                                .underline()
                        }
                    }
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
        // Wait for this process to really exit, then open this exact bundle: a fixed delay
        // could hand `open` to the still-running instance, or to another copy with the same id.
        let path = Bundle.main.bundlePath
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; /usr/bin/open -n \"$0\"", path, pid]
        try? task.run()
        NSApp.terminate(nil)
    }
}
