import AppKit
import ScreenCaptureKit
import Testing
@testable import MacWindowShare

@Suite(.serialized) @MainActor
struct ShareSourceTests {
    init() {
        // ScreenCaptureKit and NSScreen require a WindowServer session in the test runner.
        _ = NSApplication.shared
    }

    @Test func configurationUsesBackingScaleAndQualityScale() {
        for factor: CGFloat in [1, 2] {
            let config = ScreenCaptureEngine.makeConfiguration(
                fps: 30, scale: 0.75, pointSize: CGSize(width: 800, height: 600),
                backingScale: factor, showsCursor: false
            )
            #expect(config.width == 600 * Int(factor))
            #expect(config.height == 450 * Int(factor))
            #expect(!config.showsCursor)
        }
    }

    @Test func nilSelectionUsesPrimaryDisplay() async throws {
        let content = try await SCShareableContent.current
        let primary = try #require(content.displays.first { $0.displayID == CGMainDisplayID() })
        let source = try ScreenCaptureEngine.resolveSource(window: nil, windows: [], displays: content.displays)
        #expect(source.pointSize == CGSize(width: primary.width, height: primary.height))
        if #available(macOS 14.0, *) {
            #expect(source.filter.style == .display)
        }
    }

    @Test func selectedWindowUsesLiveGeometryAndWindowOnlyFilter() async throws {
        let content = try await SCShareableContent.current
        let live = try #require(content.windows.first(where: WindowSelector.isShareable))
        let selected = selection(for: live)
        let source = try ScreenCaptureEngine.resolveSource(
            window: selected, windows: content.windows, displays: content.displays
        )
        #expect(source.pointSize == live.frame.size)
        #expect(source.backingScale > 0)
        if #available(macOS 14.0, *) {
            #expect(source.filter.style == .window)
            #expect(source.backingScale == CGFloat(source.filter.pointPixelScale))
        }
        if #available(macOS 15.2, *) {
            #expect(source.filter.includedWindows.map(\.windowID) == [live.windowID])
        }
    }

    @Test func missingWindowFailsEvenWithADisplayAvailable() async throws {
        let content = try await SCShareableContent.current
        let live = try #require(content.windows.first(where: WindowSelector.isShareable))
        let selected = selection(for: live)
        let display = try #require(content.displays.first)
        #expect(throws: ScreenCaptureError.windowUnavailable) {
            try ScreenCaptureEngine.resolveSource(window: selected, windows: [], displays: [display])
        }
    }

    @Test func dropAcceptsOnlyOneCurrentRow() async throws {
        let content = try await SCShareableContent.current
        let live = try #require(content.windows.first(where: WindowSelector.isShareable))
        let row = selection(for: live)
        let token = row.id.uuidString
        let refreshed = selection(for: live)
        #expect(ShareSourcePicker.droppedWindow([token], in: [row])?.id == row.id)
        #expect(ShareSourcePicker.droppedWindow([token], in: [refreshed]) == nil)
        #expect(ShareSourcePicker.droppedWindow([token, token], in: [row]) == nil)
        #expect(ShareSourcePicker.droppedWindow(["display"], in: [row]) == nil)
    }

    private func selection(for window: SCWindow) -> ShareableWindow {
        // Simulate a picker snapshot taken before the window was moved or resized.
        ShareableWindow(windowID: window.windowID, title: "Document", ownerName: "App",
                        frame: .zero, displayID: nil, scWindow: window)
    }
}
