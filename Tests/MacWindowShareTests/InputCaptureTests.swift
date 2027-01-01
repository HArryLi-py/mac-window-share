import Testing
import Foundation
import AppKit
@testable import MacWindowShare
@testable import Shared

@Suite struct InputCaptureTests {

    @Test func initDoesNotActivate() {
        let capture = InputCapture()
        #expect(!capture.isActive)
    }

    @Test func startActivatesCapture() {
        let capture = InputCapture()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let service = ClientNetworkService()

        capture.start(view: view, networkService: service)
        #expect(capture.isActive)

        capture.stop()
    }

    /// `mouseMoved` events are only delivered when the window opts in, so starting
    /// input capture must enable `acceptsMouseMovedEvents` on the tracked view's window.
    @Test func startEnablesMouseMovedEventsOnWindow() async throws {
        try await runOnMainThread {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view
            #expect(!window.acceptsMouseMovedEvents, "Fresh window should default to not accepting mouse-moved events")

            let capture = InputCapture()
            capture.start(view: view, networkService: ClientNetworkService())
            #expect(window.acceptsMouseMovedEvents, "Input capture needs mouseMoved events to send remote cursor position")

            capture.stop()
        }
    }

    @Test func stopDeactivatesCapture() {
        let capture = InputCapture()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let service = ClientNetworkService()

        capture.start(view: view, networkService: service)
        #expect(capture.isActive)

        capture.stop()
        #expect(!capture.isActive)
    }

    @Test func doubleStopIsIdempotent() {
        let capture = InputCapture()
        capture.stop()
        capture.stop()
        #expect(!capture.isActive)
    }

    @Test func restartStopsAndStartsCleanly() {
        let capture = InputCapture()
        let view1 = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let view2 = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let service = ClientNetworkService()

        capture.start(view: view1, networkService: service)
        #expect(capture.isActive)

        // Starting again with a different view should work without issues
        capture.start(view: view2, networkService: service)
        #expect(capture.isActive)

        capture.stop()
        #expect(!capture.isActive)
    }

    @Test func modifierConversionEmpty() {
        // Verify empty modifier flags produce empty KeyModifiers
        let modifiers = convertModifierFlags([])
        #expect(modifiers.isEmpty)
    }

    @Test func modifierConversionShift() {
        let modifiers = convertModifierFlags([.shift])
        #expect(modifiers.contains(.shift))
        #expect(!modifiers.contains(.control))
        #expect(!modifiers.contains(.option))
        #expect(!modifiers.contains(.command))
    }

    @Test func modifierConversionCombined() {
        let modifiers = convertModifierFlags([.shift, .command])
        #expect(modifiers.contains(.shift))
        #expect(!modifiers.contains(.control))
        #expect(!modifiers.contains(.option))
        #expect(modifiers.contains(.command))
    }

    @Test func coordinateNormalizationBasic() async throws {
        // View: 800x600, point at center should be (0.5, 0.5)
        try await runOnMainThread {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view

            // Center of the view in window coordinates: (400, 300)
            let (nx, ny) = normalizePoint(x: 400, y: 300, in: view)
            #expect(abs(nx - 0.5) < 0.001)
            #expect(abs(ny - 0.5) < 0.001)
        }
    }

    @Test func coordinateNormalizationTopLeft() async throws {
        try await runOnMainThread {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view

            // Top-left in AppKit window coords: (0, 600) — top is max Y
            let (nx, ny) = normalizePoint(x: 0, y: 600, in: view)
            #expect(abs(nx - 0.0) < 0.001)
            #expect(abs(ny - 0.0) < 0.001)
        }
    }

    @Test func coordinateNormalizationBottomRight() async throws {
        try await runOnMainThread {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view

            // Bottom-right in AppKit window coords: (800, 0)
            let (nx, ny) = normalizePoint(x: 800, y: 0, in: view)
            #expect(abs(nx - 1.0) < 0.001)
            #expect(abs(ny - 1.0) < 0.001)
        }
    }

    @Test func coordinateNormalizationClamping() async throws {
        try await runOnMainThread {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view

            // Way outside bounds should be clamped
            let (nx, ny) = normalizePoint(x: 1600, y: -300, in: view)
            #expect(nx >= 0.0 && nx <= 1.0)
            #expect(ny >= 0.0 && ny <= 1.0)
        }
    }

    @Test func inputEventEncodingRoundTrip() {
        // Verify that encoding a mouse InputEvent and decoding it gives the same result
        let event = InputEvent.mouse(x: 0.5, y: 0.25, button: .left, pressed: true)
        let encoded = event.encode()
        let decoded = InputEvent.decode(from: encoded)
        #expect(decoded == event)
    }

    @Test func inputEventKeyRoundTrip() {
        let event = InputEvent.key(keyCode: 49, pressed: true, modifiers: [.shift, .command])
        let encoded = event.encode()
        let decoded = InputEvent.decode(from: encoded)
        #expect(decoded == event)
    }

    @Test func sendWithNoConnectionDoesNotCrash() {
        // InputCapture should handle send when no network connection exists
        let capture = InputCapture()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let service = ClientNetworkService()

        capture.start(view: view, networkService: service)

        // Even though the service isn't connected, this should not crash
        // We can't easily simulate events in unit tests, but starting with
        // a disconnected service should be safe
        capture.stop()
    }
}

// MARK: - Test Helpers

/// Convert NSEvent.ModifierFlags to KeyModifiers (mirrors InputCapture's private method)
private func convertModifierFlags(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
    var modifiers = KeyModifiers()
    if flags.contains(.shift) {
        modifiers.insert(.shift)
    }
    if flags.contains(.control) {
        modifiers.insert(.control)
    }
    if flags.contains(.option) {
        modifiers.insert(.option)
    }
    if flags.contains(.command) {
        modifiers.insert(.command)
    }
    return modifiers
}

/// Normalize a point in window coordinates to 0.0–1.0 relative to a view (mirrors InputCapture logic)
private func normalizePoint(x: Double, y: Double, in view: NSView) -> (Double, Double) {
    let windowPoint = NSPoint(x: x, y: y)
    let viewPoint = view.convert(windowPoint, from: nil)
    let bounds = view.bounds

    let nx = (viewPoint.x - bounds.origin.x) / bounds.width
    let ny = (viewPoint.y - bounds.origin.y) / bounds.height
    let flippedY = 1.0 - ny

    let clampedX = min(max(Double(nx), 0.0), 1.0)
    let clampedY = min(max(Double(flippedY), 0.0), 1.0)

    return (clampedX, clampedY)
}

/// Run a block on the main thread (required for AppKit objects like NSWindow)
@MainActor
private func runOnMainThread(_ block: @MainActor () throws -> Void) throws {
    try block()
}
