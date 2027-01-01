import AppKit
import SwiftUI

/// Floating banner shown while this Mac is being controlled.
///
/// It lives in its own non-activating panel because the main window is hidden
/// during remote control — a banner inside it would be invisible, and the user
/// would never learn about the ⌃⌥Esc escape hatch.
final class ControlBannerPanel: NSPanel {

    init(peerName: String) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 52),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: ControlBannerView(peerName: peerName))
        positionAtTopCenter()
    }

    private func positionAtTopCenter() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        setFrame(NSRect(x: visible.midX - frame.width / 2,
                        y: visible.maxY - frame.height - 8,
                        width: frame.width,
                        height: frame.height),
                 display: true)
    }
}

struct ControlBannerView: View {
    let peerName: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
            Text("远程控制中 · \(peerName) · 按 ⌃⌥Esc 释放")
            Spacer()
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(4)
    }
}