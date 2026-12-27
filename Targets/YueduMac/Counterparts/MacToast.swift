import AppKit
import SwiftUI

/// A short message over the front window that goes away by itself: what a source's `java.toast`
/// and a finished action say on iOS in an alert that closes after two seconds.
@MainActor
enum MacToast {
    private static var panel: NSPanel?
    private static var dismissal: Task<Void, Never>?

    static func show(_ message: String) {
        dismiss()
        guard !message.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let content = NSHostingView(rootView: MacToastView(message: message))
        content.frame.size = content.fittingSize
        let panel = NSPanel(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.setFrameOrigin(CGPoint(x: window.frame.midX - content.frame.width / 2,
                                     y: window.frame.minY + DSLayout.macToastBottomMargin))
        window.addChildWindow(panel, ordered: .above)
        self.panel = panel
        PlatformAccessibility.announce(message)
        dismissal = Task {
            // convention-allow: timing-wait how long the message stays up
            try? await Task.sleep(for: DSAnimation.macToastDuration)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private static func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
    }
}

private struct MacToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(DSFont.body)
            .multilineTextAlignment(.center)
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, DSSpacing.md)
            .frame(maxWidth: DSLayout.macToastMaxWidth)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
            .padding(DSSpacing.sm)
    }
}

#Preview {
    MacToastView(message: "已複製")
}
