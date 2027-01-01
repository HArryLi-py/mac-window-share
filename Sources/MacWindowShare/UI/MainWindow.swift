import SwiftUI
import AppKit

public struct MainWindow: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: SidebarSection? = .pairing
    @State private var permissionRefresh = 0

    public enum SidebarSection: Hashable {
        case pairing
        case session
        case transfer
        case settings
    }

    public init() {}

    public var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    Label("连接", systemImage: "antenna.radiowaves.left.and.right")
                        .tag(SidebarSection.pairing)
                    Label("画面", systemImage: "display")
                        .tag(SidebarSection.session)
                    TransferLink(center: model.transferCenter)
                        .tag(SidebarSection.transfer)
                    Label("设置", systemImage: "gearshape")
                        .tag(SidebarSection.settings)
                }
                .listStyle(.sidebar)

                Divider()
                if case .connected = model.state {
                    if model.selectedWindow == nil {
                        Toggle("允许对方控制本机", isOn: $model.allowRemoteControl)
                            .padding(10)
                    } else {
                        Toggle("允许对方操作共享窗口", isOn: Binding(
                            get: { model.allowsWindowCollaboration },
                            set: { model.setWindowCollaboration($0) }
                        ))
                        .disabled(!model.peerSupportsWindowCollaboration)
                        .padding(10)
                    }
                }
                if let issue = model.controlIssue {
                    Text(issue).font(.caption).foregroundStyle(.orange).padding(10)
                }
                statusFooter
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            VStack(spacing: 0) {
                if missingPermissions {
                    PermissionOnboarding(needsScreen: model.sharesVideo)
                }
                detail
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Re-check after the user returns from System Settings.
            permissionRefresh += 1
        }
    }

    private var missingPermissions: Bool {
        _ = permissionRefresh
        let status = PermissionStatus.current()
        return (model.sharesVideo && status.screen != .granted) || status.accessibility != .granted
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .pairing {
        case .pairing:
            PairingView()
        case .session:
            SessionView()
        case .transfer:
            if case .connected = model.state {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("传输").font(.title2.bold())
                        TransferPanel(center: model.transferCenter)
                    }
                    .padding(28)
                }
            } else {
                Text("请先连接另一台 Mac，再发送剪贴板文字或文件。")
                    .foregroundStyle(.secondary)
            }
        case .settings:
            SettingsView(settings: model.settings)
        }
    }

    private var statusFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch model.state {
        case .idle: return .gray
        case .hosting, .connecting, .reconnecting: return .orange
        case .connected: return .green
        case .failed: return .red
        }
    }

    private var statusText: String {
        switch model.state {
        case .idle: return "空闲"
        case .hosting: return "等待连接"
        case .connecting: return "连接中…"
        case .connected(let name): return "已加密 · \(name)"
        case .reconnecting: return "重连中"
        case .failed(let message): return "错误：\(message)"
        }
    }
}


private struct TransferLink: View {
    @ObservedObject var center: TransferCenter

    var body: some View {
        Label("传输", systemImage: "arrow.left.arrow.right")
            .badge(center.pending == nil ? 0 : 1)
    }
}
