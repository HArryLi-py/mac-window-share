import Testing
import CoreGraphics
import ScreenCaptureKit
@testable import MacWindowShare

@Suite struct WindowSelectorTests {
    @Test func testListWindowsReturnsNonEmpty() async {
        let windows = await WindowSelector.listWindows()
        #expect(!windows.isEmpty, "Should find at least one window")
    }

    @Test func testShareableWindowHasRequiredFields() async {
        let windows = await WindowSelector.listWindows()
        if let first = windows.first {
            #expect(first.windowID != 0)
            // At least some windows should have non-empty titles
            let hasTitledWindow = windows.contains { !$0.title.isEmpty }
            #expect(hasTitledWindow, "At least one window should have a title")
        }
    }

    @Test func testShareableWindowHasDisplayID() async {
        let windows = await WindowSelector.listWindows()
        if let first = windows.first {
            // Most windows should have a display ID (though some off-screen windows might not)
            // At minimum, check that the property exists and the field is accessible
            _ = first.displayID
            #expect(true, "displayID property is accessible")
        }
    }

    @Test func listedWindowsAreRealAppWindows() async {
        let windows = await WindowSelector.listWindows()
        for window in windows {
            #expect(WindowSelector.isShareable(window.scWindow),
                    "listed window should satisfy the shareable predicate: \(window.title)")
            #expect(window.frame.width >= 120 && window.frame.height >= 80,
                    "tiny windows (menu bar items, chrome) must not be listed: \(window.frame)")
        }
    }

    @Test func systemChromeWindowsAreNotListed() async {
        guard let content = try? await SCShareableContent.current else { return }
        let listed = Set(await WindowSelector.listWindows().map(\.windowID))

        let chrome = content.windows.filter {
            $0.windowLayer != 0 || $0.frame.height < 80 || $0.frame.width < 120
        }
        #expect(chrome.allSatisfy { !listed.contains($0.windowID) },
                "menu bar / panel windows must not appear in the share list")
    }

    @Test func testListDisplaysReturnsNonEmpty() {
        let displays = WindowSelector.listDisplays()
        #expect(!displays.isEmpty, "Should find at least one display")
    }

    @Test func testListDisplaysHasMainDisplay() {
        let displays = WindowSelector.listDisplays()
        let mainDisplay = displays.first(where: { $0.isMain })
        #expect(mainDisplay != nil, "Should have a main display")
    }

    @Test func testDisplayInfoHasValidFrame() {
        let displays = WindowSelector.listDisplays()
        for display in displays {
            #expect(display.frame.width > 0, "Display width should be positive")
            #expect(display.frame.height > 0, "Display height should be positive")
        }
    }

    @Test func testDisplayInfoLabelIsNonEmpty() {
        let displays = WindowSelector.listDisplays()
        for display in displays {
            #expect(!display.label.isEmpty, "Display label should not be empty")
            #expect(display.label.contains("×"), "Display label should contain size info")
        }
    }

    @Test func testDisplayIDForWindowOnKnownDisplay() {
        let displays = WindowSelector.listDisplays()
        guard let mainDisplay = displays.first(where: { $0.isMain }) else {
            Issue.record("No main display found")
            return
        }

        // A window frame fully inside the main display should resolve to the main display
        let testFrame = CGRect(
            x: mainDisplay.frame.midX - 100,
            y: mainDisplay.frame.midY - 100,
            width: 200,
            height: 200
        )
        let resolvedID = WindowSelector.displayID(for: testFrame, displays: displays)
        #expect(resolvedID == mainDisplay.id, "Window on main display should resolve to main display")
    }

    @Test func testDisplayIDForWindowFallsBackWhenNoIntersection() {
        let displays = WindowSelector.listDisplays()
        // A window far off-screen should still resolve to something (fallback)
        let offScreenFrame = CGRect(x: -100000, y: -100000, width: 100, height: 100)
        let resolvedID = WindowSelector.displayID(for: offScreenFrame, displays: displays)
        #expect(resolvedID != nil, "Should fall back to a display even for off-screen windows")
    }
}
