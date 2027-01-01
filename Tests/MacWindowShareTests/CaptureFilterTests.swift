import Testing
import AppKit
import ScreenCaptureKit
@testable import MacWindowShare

@Suite struct CaptureFilterTests {

    /// The capture filter must target the selected window only — not the whole display.
    @Test @MainActor func filterCapturesOnlyTheSelectedWindow() async throws {
        _ = NSApplication.shared

        let content = try await SCShareableContent.current
        let display = try #require(content.displays.first, "No display available")
        let candidates = content.windows.filter {
            $0.frame.width >= 200 && $0.frame.height >= 200
        }
        let scWindow = try #require(candidates.first, "No shareable window available")

        let filter = CaptureEngine.makeFilter(for: scWindow)

        if #available(macOS 14.0, *) {
            let rect = filter.contentRect
            #expect(abs(rect.width - scWindow.frame.width) <= 2,
                    "Filter width \(rect.width) should match the window (\(scWindow.frame.width)), not the display (\(display.frame.width))")
            #expect(abs(rect.height - scWindow.frame.height) <= 2,
                    "Filter height \(rect.height) should match the window (\(scWindow.frame.height)), not the display (\(display.frame.height))")
        }

        if #available(macOS 15.2, *) {
            #expect(filter.includedWindows.contains { $0.windowID == scWindow.windowID },
                    "Filter should include exactly the selected window")
        }
    }
}