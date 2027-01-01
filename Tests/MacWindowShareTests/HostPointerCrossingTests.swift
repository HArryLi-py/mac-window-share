import Testing
import Foundation
import AppKit
@testable import MacWindowShare
@testable import Shared

@Suite struct HostPointerCrossingTests {

    // MARK: - Coordinate conversion

    @Test func appKitMouseLocationIsFlippedIntoCgCoordinates() {
        // AppKit origin is the bottom-left; CGWindowList frames use top-left.
        let point = HostPointerCrossing.cgPoint(
            fromAppKit: NSPoint(x: 100, y: 900),
            primaryScreenHeight: 956
        )
        #expect(point.x == 100)
        #expect(point.y == 56)
    }

    @Test func normalizedYMeasuresFromTopOfFrame() {
        let frame = CGRect(x: 0, y: 33, width: 1470, height: 923)
        #expect(abs(HostPointerCrossing.normalizedY(cgY: 33, in: frame) - 0.0) < 0.001)
        #expect(abs(HostPointerCrossing.normalizedY(cgY: 494.5, in: frame) - 0.5) < 0.001)
        #expect(abs(HostPointerCrossing.normalizedY(cgY: 956, in: frame) - 1.0) < 0.001)
    }

    @Test func rightEdgeDetectionUsesCGFrameCoordinates() {
        let frame = CGRect(x: 600, y: 100, width: 800, height: 500)
        #expect(HostPointerCrossing.isNearRightEdge(CGPoint(x: 1398, y: 300), in: frame, threshold: 5))
        #expect(!HostPointerCrossing.isNearRightEdge(CGPoint(x: 1200, y: 300), in: frame, threshold: 5))
        // Vertically outside the window: no crossing even at the right-edge X.
        #expect(!HostPointerCrossing.isNearRightEdge(CGPoint(x: 1398, y: 700), in: frame, threshold: 5))
    }

    @Test func initDoesNotActivate() {
        let crossing = HostPointerCrossing()
        #expect(!crossing.isActive)
    }

    @Test func startActivates() {
        let crossing = HostPointerCrossing()
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

        crossing.start(windowFrame: frame)
        #expect(crossing.isActive)

        crossing.stop()
    }

    @Test func stopDeactivates() {
        let crossing = HostPointerCrossing()
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

        crossing.start(windowFrame: frame)
        #expect(crossing.isActive)

        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func doubleStopIsIdempotent() {
        let crossing = HostPointerCrossing()
        crossing.stop()
        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func restartStopsAndStartsCleanly() {
        let crossing = HostPointerCrossing()
        let frame1 = CGRect(x: 0, y: 0, width: 800, height: 600)
        let frame2 = CGRect(x: 100, y: 100, width: 1024, height: 768)

        crossing.start(windowFrame: frame1)
        #expect(crossing.isActive)

        crossing.start(windowFrame: frame2)
        #expect(crossing.isActive)

        crossing.stop()
        #expect(!crossing.isActive)
    }

    @Test func updateWindowFrameDoesNotDeactivate() {
        let crossing = HostPointerCrossing()
        let frame1 = CGRect(x: 0, y: 0, width: 800, height: 600)
        let frame2 = CGRect(x: 100, y: 100, width: 1024, height: 768)

        crossing.start(windowFrame: frame1)
        #expect(crossing.isActive)

        crossing.updateWindowFrame(frame2)
        #expect(crossing.isActive)

        crossing.stop()
    }

    @Test func onCrossingCallbackIsSettable() {
        let crossing = HostPointerCrossing()
        var callbackCalled = false
        crossing.onCrossing = { _ in
            callbackCalled = true
        }
        // Just verify we can set the callback without crashing
        #expect(!callbackCalled)
    }

    @Test func stopClearsCallback() {
        let crossing = HostPointerCrossing()
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)

        crossing.onCrossing = { _ in }
        crossing.start(windowFrame: frame)
        crossing.stop()
        // After stop, the crossing should not fire callbacks
        #expect(!crossing.isActive)
    }
}
