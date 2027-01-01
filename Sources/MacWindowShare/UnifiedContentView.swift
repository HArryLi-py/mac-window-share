import SwiftUI
import AppKit
import Shared

// MARK: - UnifiedContentView

struct UnifiedContentView: View {
    @EnvironmentObject var roleManager: RoleManager
    @EnvironmentObject var hostViewModel: HostViewModel
    @EnvironmentObject var clientViewModel: ClientViewModel

    var body: some View {
        TabView {
            HostTabView()
                .environmentObject(hostViewModel)
                .tabItem {
                    Label("Share", systemImage: "rectangle.righthalf.inset.fill.arrow.right")
                }

            ClientTabView()
                .environmentObject(clientViewModel)
                .tabItem {
                    Label("View", systemImage: "rectangle.inset.filled.and.person.filled")
                }
        }
        .frame(minWidth: 500, minHeight: 400)
        .onAppear {
            roleManager.currentRole = .both
        }
    }
}

// MARK: - HostTabView

struct HostTabView: View {
    @EnvironmentObject var viewModel: HostViewModel

    var body: some View {
        VStack(spacing: 16) {
            // Status bar with control badge
            HStack {
                Circle()
                    .fill(viewModel.isSharing ? Color.green : Color.gray)
                    .frame(width: 10, height: 10)
                Text(viewModel.statusMessage)
                    .font(.caption)
                Spacer()
                if viewModel.isSharing {
                    Text(viewModel.hasControl ? "In Control" : "Remote Control")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(viewModel.hasControl ? Color.green.opacity(0.2) : Color.orange.opacity(0.2))
                        .foregroundStyle(viewModel.hasControl ? Color.green : Color.orange)
                        .cornerRadius(6)
                }
            }
            .padding(.horizontal)

            // Window list
            if viewModel.windows.isEmpty {
                VStack(spacing: 8) {
                    Text("No windows found")
                        .foregroundStyle(.secondary)
                    Text("Click Refresh to scan for shareable windows")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxHeight: .infinity)
            } else {
                List(viewModel.windows) { window in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(window.title)
                                .font(.body)
                            HStack(spacing: 4) {
                                Text(window.ownerName)
                                    .font(.caption)
                                // Show which display the window is on
                                if let displayID = window.displayID,
                                   let display = viewModel.availableDisplays.first(where: { $0.id == displayID }) {
                                    Text("· \(display.name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !viewModel.isSharing {
                            Button("Share") {
                                Task {
                                    do {
                                        try await viewModel.startSharing(window: window)
                                    } catch {
                                        viewModel.statusMessage = "Error: \(error.localizedDescription)"
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            // Bottom controls
            HStack {
                Button("Refresh") {
                    Task { await viewModel.loadWindows() }
                }
                .disabled(viewModel.isSharing)

                Spacer()

                if viewModel.isSharing && !viewModel.hasControl {
                    Button("Take Back Control") {
                        viewModel.takeBackControl()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                }

                if viewModel.isSharing {
                    Button("Stop Sharing", role: .destructive) {
                        Task { await viewModel.stopSharing() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
            .padding(.horizontal)
        }
        .padding(.vertical)
        .task {
            await viewModel.loadWindows()
        }
    }
}

// MARK: - ClientTabView

struct ClientTabView: View {
    @EnvironmentObject var viewModel: ClientViewModel
    @State private var videoViewRef: NSView?

    var body: some View {
        ZStack {
            if viewModel.isConnected {
                connectedView
            } else {
                disconnectedView
            }
        }
        .background(WindowResizer(remoteWindowSize: viewModel.remoteWindowSize))
        .task {
            viewModel.loadDisplays()
            do {
                try await viewModel.startBrowsing()
            } catch {
                viewModel.statusMessage = "Error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Connected — video fills the area with floating controls

    private var connectedView: some View {
        ZStack(alignment: .topLeading) {
            // Video view fills edge-to-edge
            VideoRendererRepresentable(renderer: viewModel.videoRenderer)
                .background(
                    VideoViewAccessor { nsView in
                        videoViewRef = nsView
                        viewModel.attachVideoView(nsView)
                    }
                )
                .onTapGesture {
                    if let view = videoViewRef {
                        viewModel.takeControl(view: view)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Floating status bar at the top
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text(viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.primary)
                Text(viewModel.hasControl ? "In Control" : "Remote Control")
                    .font(.caption.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(viewModel.hasControl ? Color.green.opacity(0.25) : Color.orange.opacity(0.25))
                    .foregroundStyle(viewModel.hasControl ? Color.green : Color.orange)
                    .cornerRadius(4)
                if !viewModel.hasControl {
                    Button("Take Control") {
                        if let view = videoViewRef {
                            viewModel.takeControl(view: view)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Spacer()
                Button {
                    viewModel.disconnect()
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red.opacity(0.85))
                .help("Disconnect")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(10)
            .contentShape(Rectangle())
        }
    }

    // MARK: Disconnected — host discovery UI

    private var disconnectedView: some View {
        VStack(spacing: 16) {
            // Status bar
            HStack {
                Circle()
                    .fill(Color.gray)
                    .frame(width: 10, height: 10)
                Text(viewModel.statusMessage)
                    .font(.caption)
                Spacer()
            }
            .padding(.horizontal)

            // Display picker for client window placement
            if !viewModel.availableDisplays.isEmpty {
                HStack {
                    Text("Show on:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Display", selection: Binding(
                        get: { viewModel.selectedDisplayID ?? 0 },
                        set: { viewModel.selectedDisplayID = $0 }
                    )) {
                        ForEach(viewModel.availableDisplays) { display in
                            Text(display.label)
                                .tag(display.id)
                        }
                    }
                    .labelsHidden()
                    Spacer()
                    Button("Move Window") {
                        // Prefer mainWindow; fall back to keyWindow, as the client window
                        // may not be key if focus shifted (e.g. to a picker popup).
                        if let window = NSApp.mainWindow ?? NSApp.keyWindow {
                            viewModel.moveWindowToSelectedDisplay(window: window)
                        }
                    }
                    .font(.caption)
                }
                .padding(.horizontal)
            }

            // Host discovery list
            if viewModel.discoveredHosts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Searching for hosts...")
                        .foregroundStyle(.secondary)
                    Text("Make sure the Host mode is running and sharing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxHeight: .infinity)
            } else {
                List(viewModel.discoveredHosts, id: \.self) { host in
                    HStack {
                        Text(host.debugDescription)
                            .font(.body)
                        Spacer()
                        Button("Connect") {
                            Task {
                                do {
                                    try await viewModel.connect(to: host)
                                } catch {
                                    viewModel.statusMessage = "Error: \(error.localizedDescription)"
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            // Bottom controls
            HStack {
                Button {
                    Task {
                        do {
                            try await viewModel.startBrowsing()
                        } catch {
                            viewModel.statusMessage = "Error: \(error.localizedDescription)"
                        }
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isConnected)
                Spacer()
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
    }
}

// MARK: - VideoViewAccessor (helper to capture the underlying NSView)

/// A SwiftUI view that captures a reference to its underlying NSView via a background modifier.
struct VideoViewAccessor: NSViewRepresentable {
    let onViewCreated: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        onViewCreated(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - WindowResizer

/// An NSViewRepresentable that resizes its containing NSWindow when the remote window size changes.
struct WindowResizer: NSViewRepresentable {
    let remoteWindowSize: CGSize?

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let size = remoteWindowSize,
              let window = nsView.window else { return }

        // `remoteWindowSize` is in pixels (2× on Retina); the window is sized in points.
        let target = ClientWindowSizer.pointSize(forPixelSize: size,
                                                 backingScale: window.backingScaleFactor)
        let newSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: target)).size

        var frame = window.frame
        guard abs(frame.width - newSize.width) > 0.5 || abs(frame.height - newSize.height) > 0.5 else {
            return
        }

        // Resize around the current center instead of snapping to the origin.
        frame.origin.x += (frame.width - newSize.width) / 2
        frame.origin.y += (frame.height - newSize.height) / 2
        frame.size = newSize

        // Keep the window inside the screen's visible area.
        if let visible = window.screen?.visibleFrame {
            frame.size.width = min(frame.size.width, visible.width)
            frame.size.height = min(frame.size.height, visible.height)
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.size.width)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.size.height)
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            window.animator().setFrame(frame, display: true)
        }
    }
}
