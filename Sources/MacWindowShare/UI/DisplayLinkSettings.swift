import AppKit
import ColorSync
import SwiftUI

struct DisplayLinkSettings: View {
    @AppStorage(CursorBoundary.displayPreferenceKey) private var selection = ""
    @State private var displays = [Choice]()

    private struct Choice: Identifiable {
        let id: String
        let label: String
    }

    var body: some View {
        Section("跨屏控制") {
            Picker("本机连接屏幕", selection: $selection) {
                Text("自动").tag("")
                ForEach(displays) { display in
                    Text(display.label).tag(display.id)
                }
                if !selection.isEmpty && !displays.contains(where: { $0.id == selection }) {
                    Text("所选屏幕已断开（暂用自动）").tag(selection)
                }
            }

            Text("自动模式按对端方向选择本机最左侧或最右侧的屏幕。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: refreshDisplays)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshDisplays()
        }
    }

    private func refreshDisplays() {
        displays = WindowSelector.listDisplays().compactMap { display in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(display.id)?.takeRetainedValue() else {
                return nil
            }
            let frame = CGDisplayBounds(display.id)
            let position = "(\(Int(frame.minX)), \(Int(frame.minY)))"
            return Choice(id: CFUUIDCreateString(nil, uuid) as String,
                          label: "\(display.name) \(position)")
        }
    }
}
