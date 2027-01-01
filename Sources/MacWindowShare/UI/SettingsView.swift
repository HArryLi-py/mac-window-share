import SwiftUI
import Shared

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Form {
            Section("视频") {
                Picker("分辨率上限", selection: $settings.resolutionScale) {
                    Text("100%").tag(1.0)
                    Text("75%").tag(0.75)
                    Text("50%").tag(0.5)
                }

                Picker("帧率", selection: $settings.fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }

                LabeledContent("码率") {
                    HStack(spacing: 8) {
                        Slider(value: Binding(
                            get: { Double(settings.bitrateMbps) },
                            set: { settings.bitrateMbps = Int($0) }
                        ), in: 4...20, step: 1)
                        Text("\(settings.bitrateMbps) Mbps")
                            .monospacedDigit()
                            .frame(width: 76, alignment: .trailing)
                    }
                }

                Toggle("自动画质", isOn: $settings.autoQuality)
            }

            Section("连接") {
                Toggle("自动重连", isOn: $settings.autoReconnect)
            }

            Section("控制") {
                Toggle("自动判断对端左右", isOn: $settings.autoPeerSide)

                Picker("对端在我的", selection: $settings.peerSide) {
                    Text("左侧").tag(PeerSide.left)
                    Text("右侧").tag(PeerSide.right)
                }
                .disabled(settings.autoPeerSide)

                if settings.autoPeerSide {
                    Text("自动：创建会话的一方对端在右，加入的一方对端在左（两块屏左右并排时选这个）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("鼠标移到边缘即接管", isOn: $settings.edgeTakeover)

                LabeledContent("鼠标灵敏度") {
                    HStack(spacing: 8) {
                        Slider(value: $settings.sensitivity, in: 0.5...2.0, step: 0.1)
                        Text(String(format: "%.1f×", settings.sensitivity))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }

                Toggle("显示远端光标", isOn: $settings.showRemoteCursor)

                Text("接管期间按 ⌃⌥Esc 可强制释放控制。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DisplayLinkSettings()

            Section("权限") {
                PermissionOnboarding()
                    .padding(.horizontal, -12)
            }
        }
        .formStyle(.grouped)
    }
}