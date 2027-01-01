import Testing
import Foundation
@testable import MacWindowShare
@testable import Shared

@Suite struct ControlSafetyTests {

    @Test func injectedEventsAreRecognized() {
        #expect(InputTap.isInjectedEvent(userData: InjectionTag.value))
        #expect(!InputTap.isInjectedEvent(userData: 0))
        #expect(!InputTap.isInjectedEvent(userData: 12_345))
    }

    @Test func heartbeatFreshnessWindow() {
        let now = Date()
        #expect(ControlledInputLock.isHeartbeatFresh(lastHeartbeat: now.addingTimeInterval(-1), now: now))
        #expect(!ControlledInputLock.isHeartbeatFresh(lastHeartbeat: now.addingTimeInterval(-10), now: now))
    }

    @Test func edgeDetectorRequiresDwellAndRearms() {
        var detector = EdgeTakeoverDetector(dwell: 0.25)
        let start = Date()

        let firstTouch = detector.update(isAtEdge: true, now: start)
        #expect(!firstTouch)
        let stillWaiting = detector.update(isAtEdge: true, now: start.addingTimeInterval(0.1))
        #expect(!stillWaiting)
        let fired = detector.update(isAtEdge: true, now: start.addingTimeInterval(0.3))
        #expect(fired)
        let onceOnly = detector.update(isAtEdge: true, now: start.addingTimeInterval(0.4))
        #expect(!onceOnly)
        let held = detector.update(isAtEdge: true, now: start.addingTimeInterval(1.0))
        #expect(!held)

        _ = detector.update(isAtEdge: false, now: start.addingTimeInterval(0.5))

        let rearmed = detector.update(isAtEdge: true, now: start.addingTimeInterval(0.6))
        #expect(!rearmed)
        let refired = detector.update(isAtEdge: true, now: start.addingTimeInterval(0.9))
        #expect(refired)
    }

    @Test func sensitivityScalesDeltas() {
        #expect(InputMath.scaledDelta(10, sensitivity: 1.5) == 15)
        #expect(InputMath.scaledDelta(-10, sensitivity: 0.5) == -5)
    }

    @Test func protocolVersionIsValidated() {
        #expect(HelloMessage.isCompatible(version: 2))
        #expect(!HelloMessage.isCompatible(version: 1))
    }
}
@Test func releasePreservesHeightAndSupportsLegacyPeer() {
    let msg = ReleaseControlMessage(reason: 1, normalizedY: 0.78)
    #expect(ReleaseControlMessage.decode(from: msg.encode()) == msg)
    #expect(ReleaseControlMessage.decode(from: Data([1])) == ReleaseControlMessage(reason: 1))
    #expect(ReleaseControlMessage.decode(from: Data([1, 0])) == nil)
    #expect(ReleaseControlMessage(reason: 1, normalizedY: .nan).normalizedY == nil)
}
