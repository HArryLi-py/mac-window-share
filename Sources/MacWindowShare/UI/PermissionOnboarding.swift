import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics

public enum PermissionStatus: Equatable {
    case granted
    case denied
    case unknown

    public static func current() -> (screen: PermissionStatus, accessibility: PermissionStatus) {
        let screen: PermissionStatus = CGPreflightScreenCaptureAccess() ? .granted : .denied
        let accessibility: PermissionStatus = AXIsProcessTrusted() ? .granted : .denied
        return (screen, accessibility)
    }
}

struct PermissionOnboarding: View {
    var needsScreen = true
    @State private var status = PermissionStatus.current()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                Text("系统权限")
                    .font(.headline)
                Spacer()
                Button("重新检查") {
                    status = PermissionStatus.current()
                }
                .controlSize(.small)
            }

            if needsScreen {
                row(title: "屏幕录制（共享画面）", status: status.screen,
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
            row(title: "辅助功能", status: status.accessibility,
                url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

            Text("授权后需要重新启动 App 才会生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = PermissionStatus.current()
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func row(title: String, status: PermissionStatus, url: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: status == .granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(status == .granted ? Color.green : Color.secondary)
            Text(title)
            Spacer()
            if status != .granted {
                Button("打开系统设置") {
                    if let url = URL(string: url) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
        .font(.callout)
    }
}