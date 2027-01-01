import SwiftUI

@MainActor
struct ShareSourcePicker: View {
    @Binding var selection: ShareableWindow?
    @State private var windows: [ShareableWindow] = []
    @State private var refreshID = UUID()
    @State private var isLoading = true
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("共享内容").font(.headline)
                Spacer()
                Button("共享主屏幕") { selection = nil }
                    .disabled(selection == nil)
                Button {
                    refreshID = UUID()
                } label: {
                    Label("刷新窗口列表", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .disabled(isLoading)
            }

            dropTarget

            if isLoading {
                ProgressView("正在查找窗口…").controlSize(.small)
            } else if windows.isEmpty {
                Text("没有可共享的窗口。请打开应用窗口并检查屏幕录制权限，然后刷新。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(windows) { window in
                            windowRow(window)
                        }
                    }
                }
                .frame(maxHeight: 144)
            }
        }
        .task(id: refreshID) {
            isLoading = true
            let available = await WindowSelector.listWindows()
            guard !Task.isCancelled else { return }
            windows = available
            // A missing window must never implicitly select the entire display.
            if let selection, let current = available.first(where: { selection.matches($0.scWindow) }) {
                self.selection = current
            }
            isLoading = false
        }
    }

    private var dropTarget: some View {
        HStack(spacing: 10) {
            Image(systemName: selection == nil ? "display" : "macwindow")
                .font(.title2)
            VStack(alignment: .leading, spacing: 3) {
                Text(selection.map(windowLabel) ?? "主屏幕")
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let selection, !isLoading, !windows.contains(where: { selection.matches($0.scWindow) }) {
                    Text("所选窗口已不可用，请刷新或重新选择。")
                        .foregroundStyle(.orange)
                } else {
                    Text("点击下方窗口或将它拖到这里，即可只共享该窗口。")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.5),
                              style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
        }
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard !isLoading, let window = Self.droppedWindow(items, in: windows) else { return false }
            selection = window
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private func windowRow(_ window: ShareableWindow) -> some View {
        let selected = selection?.matches(window.scWindow) == true
        return Button {
            selection = window
        } label: {
            HStack {
                Image(systemName: "macwindow")
                Text(windowLabel(window)).lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .padding(7)
            .background(selected ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(window.id.uuidString)
    }

    private func windowLabel(_ window: ShareableWindow) -> String {
        window.title.isEmpty ? window.ownerName : "\(window.ownerName) · \(window.title)"
    }

    // Only accept a row from the current list. Refreshing generates fresh UUIDs.
    static func droppedWindow(_ items: [String], in windows: [ShareableWindow]) -> ShareableWindow? {
        guard items.count == 1, let id = items.first else { return nil }
        return windows.first { $0.id.uuidString == id }
    }
}
