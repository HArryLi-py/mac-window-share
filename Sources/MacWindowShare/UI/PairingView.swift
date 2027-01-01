import SwiftUI
import AppKit

struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var deviceName = ProcessInfo.processInfo.hostName
    @State private var manualAddress = ""
    @State private var localAddress: String?
    @State private var peers: [PairingListModel.Peer] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                switch model.state {
                case .idle:
                    idleContent
                case .hosting:
                    hostingContent
                case .connecting:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在建立加密连接，请在创建方确认共享…")
                            .font(.body.weight(.medium))
                        Spacer()
                        Button("取消") { Task { await model.leave() } }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                case .connected(let name):
                    connectedContent(peerName: name)
                case .reconnecting:
                    statusCard(title: "正在重连…",
                               subtitle: "保持两台 Mac 在同一局域网。",
                               systemImage: "arrow.triangle.2.circlepath",
                               tint: .orange)
                    Button("停止重连") { Task { await model.leave() } }
                case .failed(let message):
                    failedContent(message)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onReceive(model.pairingList.$peers) { peers = $0 }
        .task(id: model.state) {
            if case .idle = model.state { model.startBrowsing() }
        }
        .task {
            // Keep the address fresh when Wi-Fi / networks change.
            while !Task.isCancelled {
                localAddress = NetworkInfo.localIPv4Address()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("连接另一台 Mac")
                .font(.system(size: 26, weight: .semibold, design: .rounded))
            Text("两台 Mac 各自选择共享方式。连接后在侧栏授权，移到屏幕边缘即可跨机控制。")
                .font(.callout)
                .foregroundStyle(.secondary)
            localAddressRow
        }
    }

    private var localAddressRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("本机地址")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let ip = localAddress {
                Text(NetworkInfo.displayAddress(ip: ip, port: model.listenerPort))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)

                Button("复制") {
                    let value = NetworkInfo.displayAddress(ip: ip, port: model.listenerPort)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                }
                .buttonStyle(.link)
                .font(.caption)
            } else {
                Text("未检测到局域网地址")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
            .padding(.top, 2)

            Text(sideHint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var sideHint: String {
        if model.settings.autoPeerSide {
            return "接管边：自动 · 创建方从右边移出，加入方从左边移出（鼠标停在边上约 0.08 秒接管）"
        }
        let side = model.settings.peerSide == .right ? "右侧" : "左侧"
        return "接管边：\(side) · 鼠标停在边上约 0.08 秒接管"
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("本机共享方式", selection: $model.sharesVideo) {
                Text("仅键鼠").tag(false)
                Text("共享画面").tag(true)
            }
            .pickerStyle(.segmented)
            if model.sharesVideo {
                ShareSourcePicker(selection: $model.selectedWindow)
            } else {
                Label("本机只传递控制事件，屏幕内容留在本机。", systemImage: "keyboard")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.selectedWindow != nil {
                Text("连接后可在侧栏授权单窗口协作。操作时请将共享窗口留在前台。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                Task {
                    do { try await model.host(deviceName: deviceName) }
                    catch { /* AppModel already surfaces the failure in `state` */ }
                }
            } label: {
                Label("创建会话", systemImage: "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            VStack(alignment: .leading, spacing: 10) {
                Text("加入已有会话").font(.headline)
                SecureField("输入另一台 Mac 上的配对码", text: $model.joiningCode)
                    .textFieldStyle(.roundedBorder)
                if !model.joiningCode.isEmpty && PairingKey(code: model.joiningCode) == nil {
                    Text("配对码由 32 位十六进制字符组成，可以直接粘贴。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("发现的 Mac")
                    .font(.headline)

                if peers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在搜索同一局域网内的 Mac…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 8) {
                        ForEach(peers) { peer in
                            peerRow(peer)
                        }
                    }
                }
            }

            DisclosureGroup("手动连接（Bonjour 不可用时）") {
                HStack(spacing: 8) {
                    TextField("192.168.1.5:59002", text: $manualAddress)
                        .textFieldStyle(.roundedBorder)
                    Button("连接") {
                        Task {
                            do { try await model.connectManually(manualAddress) }
                            catch { /* AppModel surfaces the failure in `state` */ }
                        }
                    }
                    .disabled(ManualEndpoint.parse(manualAddress) == nil || PairingKey(code: model.joiningCode) == nil)
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
    }

    private func peerRow(_ peer: PairingListModel.Peer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name)
                    .font(.body.weight(.medium))
                Text("同一局域网")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("连接") {
                Task {
                    do { try await model.join(endpoint: peer.endpoint) }
                    catch { /* AppModel already surfaces the failure in `state` */ }
                }
            }
            .buttonStyle(.bordered)
            .disabled(PairingKey(code: model.joiningCode) == nil)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var hostingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard(title: "等待另一台 Mac 连接",
                       subtitle: "在另一台 Mac 上输入本次配对码，选择本机名称并连接，随后在这里确认。",
                       systemImage: "dot.radiowaves.left.and.right",
                       tint: .orange)

            if let key = model.sessionKey {
                GroupBox("本次配对码") {
                    HStack {
                        Text(key.code)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(key.code, forType: .string)
                        }
                    }
                    .padding(6)
                }
            }
            HStack {
                Text("本机名称")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(deviceName)
                    .fontWeight(.medium)
            }
            .font(.callout)

            if let address = NetworkInfo.localIPv4Address(), let port = model.listenerPort {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("手动连接地址")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(address):\(port.rawValue)")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    }
                    Text("如果对方搜不到你，让他在「手动连接」里输入这串地址。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }

            Button("停止会话", role: .destructive) {
                Task { await model.leave() }
            }
        }
    }

    private func connectedContent(peerName: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard(title: "已连接到 \(peerName)",
                       subtitle: "连接已加密。可在「画面」查看共享内容，在「传输」发送文件或文字。",
                       systemImage: "checkmark.circle.fill",
                       tint: .green)

            Label(model.peerAllowsControl ? "可跨屏控制对方，按 ⌃⌥Esc 返回" : "等待对方开启「允许对方控制本机」",
                  systemImage: model.peerAllowsControl ? "cursorarrow.motionlines" : "lock")
                .font(.callout)
            Button("断开连接", role: .destructive) {
                Task { await model.leave() }
            }
        }
    }

    private func failedContent(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            statusCard(title: "连接失败",
                       subtitle: message + " 请检查两端版本、配对码和共享权限。",
                       systemImage: "exclamationmark.triangle.fill",
                       tint: .red)
            Button("重新搜索") {
                Task { await model.leave() }
            }
        }
    }

    private func statusCard(title: String, subtitle: String,
                            systemImage: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}