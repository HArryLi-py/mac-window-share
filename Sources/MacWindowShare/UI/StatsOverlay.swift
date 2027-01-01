import SwiftUI
import Shared

enum StatsFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func fps(_ value: Double) -> String {
        String(format: "%.1f fps", locale: posix, value)
    }

    static func bitrate(kbps: Int) -> String {
        String(format: "%.1f Mbps", locale: posix, Double(kbps) / 1000.0)
    }

    static func latency(ms: Int) -> String {
        "\(ms) ms"
    }
}

struct StatsOverlay: View {
    let stats: SessionStats
    let role: ControlRole

    var body: some View {
        HStack(spacing: 14) {
            metric("arrow.up.circle", StatsFormat.fps(stats.fps), help: "本机发送帧率")
            metric("wifi", StatsFormat.bitrate(kbps: stats.bitrateKbps), help: "本机发送码率")
            metric("timer", StatsFormat.latency(ms: stats.latencyMs), help: "往返时延（RTT）")

            Divider().frame(height: 14)

            Text(roleText)
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(roleColor.opacity(0.2), in: Capsule())
                .foregroundStyle(roleColor)
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func metric(_ symbol: String, _ text: String, help: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(text)
        }
        .help(help)
    }

    private var roleText: String {
        switch role {
        case .idle: return "远程画面"
        case .controlling: return "接管中"
        case .controlled: return "被控制"
        }
    }

    private var roleColor: Color {
        switch role {
        case .idle: return .secondary
        case .controlling: return .green
        case .controlled: return .orange
        }
    }
}