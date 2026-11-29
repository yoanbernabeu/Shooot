import AppKit
import SwiftUI

/// Transient notifications at the top of the active screen, in the instrument style.
final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    /// The countdown has its own panel and task: a message shown meanwhile doesn't cancel it.
    private var countdownPanel: NSPanel?
    private var countdownTask: Task<Void, Never>?

    struct Action {
        let title: LocalizedStringKey
        let perform: () -> Void
    }

    /// Short message: icon (or colour swatch), title, optional detail, optional action.
    func show(symbol: String, title: LocalizedStringResource, detail: String? = nil, swatch: CGColor? = nil, action: Action? = nil, duration: Double = 2.4) {
        Motion.announce([String(localized: title), detail].compactMap { $0 }.joined(separator: ". "))
        present(AnyView(MessageView(symbol: symbol, title: title, detail: detail, swatch: swatch, action: action) { [weak self] in
            self?.hide()
        }), interactive: action != nil, duration: duration)
    }

    /// Self-timer countdown. Calls `completion` with `true` at zero, `false` if cancelled
    /// (`cancelCountdown`, or a new countdown). Other messages don't interrupt it.
    func countdown(from seconds: Int, completion: @escaping (Bool) -> Void) {
        cancelCountdown()
        let model = CountdownModel(remaining: seconds)
        let panel = makePanel(AnyView(CountdownView(model: model)), interactive: false, centered: true)
        countdownPanel = panel
        countdownTask = Task { [weak self] in
            while model.remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return completion(false) }
                withAnimation(.snappy) { model.remaining -= 1 }
            }
            panel.orderOut(nil)
            if self?.countdownPanel === panel { self?.countdownPanel = nil }
            // Gives the panel time to disappear before freezing the screen.
            try? await Task.sleep(for: .milliseconds(80))
            completion(!Task.isCancelled)
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownPanel?.orderOut(nil)
        countdownPanel = nil
    }

    func hide(animated: Bool = true) {
        dismissTask?.cancel()
        guard let panel else { return }
        self.panel = nil
        guard animated else { return panel.orderOut(nil) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    private func present(_ view: AnyView, interactive: Bool, duration: Double?) {
        panel?.orderOut(nil)
        dismissTask?.cancel()
        panel = makePanel(view, interactive: interactive, centered: false)

        if let duration {
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
    }

    /// Builds and shows a HUD panel (at the top of the active screen, or centered).
    private func makePanel(_ view: AnyView, interactive: Bool, centered: Bool) -> NSPanel {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)

        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = !interactive
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let origin = centered
            ? CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            : CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 12)
        panel.setFrameOrigin(CGPoint(x: origin.x, y: origin.y + (centered || Motion.reduced ? 0 : 8)))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrameOrigin(origin)
        }
        return panel
    }
}

// MARK: - Views

private struct MessageView: View {
    let symbol: String
    let title: LocalizedStringResource
    let detail: String?
    var swatch: CGColor?
    let action: HUD.Action?
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let swatch {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(cgColor: swatch))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 320, alignment: .leading)
                }
            }
            if let action {
                Button {
                    action.perform()
                    dismiss()
                } label: {
                    Text(action.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(white: 0.08))
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(Theme.signal, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, action == nil ? 18 : 8)
        .padding(.vertical, 10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        .padding(24)
        .fixedSize()
    }
}

@Observable
private final class CountdownModel {
    var remaining: Int
    init(remaining: Int) { self.remaining = remaining }
}

private struct CountdownView: View {
    let model: CountdownModel

    var body: some View {
        ZStack {
            AFBrackets(length: 16)
                .stroke(Theme.signal, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                .padding(14)
            Text(verbatim: "\(model.remaining)")
                .font(Theme.readout(64))
                .foregroundStyle(.white)
                .contentTransition(.numericText(countsDown: true))
        }
        .frame(width: 132, height: 132)
        .background(Theme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
        .padding(32)
    }
}
