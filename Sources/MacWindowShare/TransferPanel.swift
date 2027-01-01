import AppKit
import SwiftUI

@MainActor
struct TransferPanel: View {
    @ObservedObject var center: TransferCenter
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let offer = center.pending {
                incoming(offer)
            } else if center.canCancel {
                Text(center.status)
                Button("取消传输") { center.cancel() }
            } else {
                Button {
                    center.sendClipboard()
                } label: {
                    Label("发送剪贴板文本", systemImage: "doc.on.clipboard")
                }
                .disabled(!center.canSend)
                .help("最多 64 KiB")

                VStack(spacing: 3) {
                    Label("拖入文件发送", systemImage: "tray.and.arrow.down")
                    Text("单个文件 · 最多 7 MiB").font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                .background(targeted ? Color.accentColor.opacity(0.1) : Color.clear)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                .contentShape(Rectangle())
                .dropDestination(for: URL.self) { urls, _ in
                    center.offerFiles(urls)
                } isTargeted: { active in
                    targeted = active && center.canSend
                }
                .disabled(!center.canSend)

                if center.send == nil {
                    Text("请先连接对方").foregroundStyle(.secondary)
                } else if !center.status.isEmpty {
                    Text(center.status).foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func incoming(_ offer: TransferOffer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(offer.name == nil ? "收到剪贴板文本请求" : "收到文件请求")
                .foregroundStyle(.secondary)
            if let name = offer.name {
                Text(verbatim: name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(name)
            }
            Text("\(offer.size) 字节").font(.caption).foregroundStyle(.secondary)
            HStack {
                if let name = offer.name {
                    Button("接收并存储…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = name
                        panel.isExtensionHidden = false
                        panel.begin { result in
                            guard result == .OK, let url = panel.url else { return }
                            center.accept(offer, savingTo: url)
                        }
                    }
                } else {
                    Button("接收并复制") { center.accept(offer) }
                }
                Button("拒绝") { center.cancel() }
            }
        }
    }
}
