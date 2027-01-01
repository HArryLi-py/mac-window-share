import SwiftUI
import AppKit
import Shared

struct SessionView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.92)

            if model.isConnected && !model.peerSharesVideo {
                VStack(spacing: 12) {
                    Image(systemName: "keyboard").font(.system(size: 38))
                    Text("对方已选择仅键鼠模式").font(.title3.weight(.semibold))
                    Text("跨屏后，请直接查看另一台 Mac 的屏幕。").font(.callout)
                }
                .foregroundStyle(.white)
            } else if model.isConnected {
                PeerVideoView(renderer: model.videoRenderer, onInteraction: windowInteraction)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyState
            }

            VStack(spacing: 0) {
                HStack {
                    StatsOverlay(stats: model.stats, role: model.controlRole)
                    Spacer()
                }
                .padding(12)
                .allowsHitTesting(false)

                if model.controlRole == .controlled {
                    controlledBanner
                        .padding(.horizontal, 12)
                }

                Spacer()
                bottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var windowInteraction: ((WindowInteraction) -> Void)? {
        guard let permission = model.peerWindowPermission, model.controlRole == .idle else { return nil }
        return { model.sendWindowInteraction($0, permission: permission) }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "display")
                .font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.5))
            Text("还没有连接")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("先在「连接」里创建或加入一个会话。")
                .font(.callout)
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var controlledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
            Text("远程控制中 · 按 ⌃⌥Esc 释放")
            Spacer()
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(.orange)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if model.peerWindowPermission != nil {
                Label("协作已启用 · 点击画面后操作", systemImage: "cursorarrow.rays")
                    .font(.callout)
                    .foregroundStyle(.white)
            } else {
                desktopControl
            }

            Spacer()

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Label("全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                Task { await model.leave() }
            } label: {
                Label("断开", systemImage: "xmark.circle")
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
    }

    @ViewBuilder
    private var desktopControl: some View {
        switch model.controlRole {
        case .idle:
            Button {
                model.takeControl()
            } label: {
                Label("接管对方桌面", systemImage: "cursorarrow.motionlines")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.isConnected || !model.peerAllowsControl)
            if !model.peerAllowsControl {
                Text("等待对方开启控制权限").font(.caption).foregroundStyle(.secondary)
            }

        case .controlling:
            Button {
                model.releaseControl()
            } label: {
                Label("释放控制", systemImage: "escape")
            }
            .buttonStyle(.bordered)

        case .controlled:
            Label("对方正在控制这台 Mac", systemImage: "person.crop.circle.badge.checkmark")
                .font(.callout)
                .foregroundStyle(.orange)
        }
    }
}
