import Testing
import Foundation
import AppKit
@testable import MacWindowShare
@testable import Shared

@Suite struct ClientPointerCrossingTests {

    @Test func initDoesNotActivate() {
        let crossing = ClientPointerCrossing()
        #expect(!crossing.isActive)
    }

    @Test func startActivates() {
        let crossing = ClientPointerCrossing()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        crossing.start(view: view)
        #expect(crossing.isActive)

        crossing.stop()
    }

    /// Edge-crossing detection listens for `.mouseMoved`, which requires the window
    /// to accept mouse-moved events.
    @Test func startEnablesMouseMovedEventsOnWindow() async throws {
        try await MainActor.run {
            let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.contentView = view
            #expect(!window.acceptsMouseMovedEvents, "Fresh window should default to not accepting mouse-moved events")

            let crossing = ClientPointerCrossing()
            crossing.start(view: view)
            #expect(window.acceptsMouseMovedEvents, "Pointer crossing needs mouseMoved events")

            crossing.stop()
        }
    }

    @Test func stopDeactivates() {
        let crossing = ClientPointerCrossing()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        crossing.start(view: view)
        #expect(crossing.isActive)

        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func doubleStopIsIdempotent() {
        let crossing = ClientPointerCrossing()
        crossing.stop()
        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func restartStopsAndStartsCleanly() {
        let crossing = ClientPointerCrossing()
        let view1 = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let view2 = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))

        crossing.start(view: view1)
        #expect(crossing.isActive)

        crossing.start(view: view2)
        #expect(crossing.isActive)

        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func onCrossingCallbackIsSettable() {
        let crossing = ClientPointerCrossing()
        var callbackCalled = false
        crossing.onCrossing = { _ in
            callbackCalled = true
        }
        #expect(!callbackCalled)
    }
}
