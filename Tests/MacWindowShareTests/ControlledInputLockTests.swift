import Testing
@testable import MacWindowShare
@testable import Shared

@Suite struct ControlledInputLockTests {

    @Test func lockIsReleasedWhenSessionDies() {
        #expect(ControlledInputLock.shouldRemainLocked(controlActive: true, connectionAlive: true, heartbeatFresh: true))
        #expect(!ControlledInputLock.shouldRemainLocked(controlActive: false, connectionAlive: true, heartbeatFresh: true))
        #expect(!ControlledInputLock.shouldRemainLocked(controlActive: true, connectionAlive: false, heartbeatFresh: true))
        #expect(!ControlledInputLock.shouldRemainLocked(controlActive: true, connectionAlive: true, heartbeatFresh: false))
    }

    @Test func releaseIsIdempotent() {
        let lock = ControlledInputLock()
        lock.release()
        lock.release()
        #expect(!lock.isEngaged)
    }

    @Test func engageWithoutAccessibilityFails() {
        if !PermissionChecker.checkAccessibility() {
            let lock = ControlledInputLock()
            #expect(!lock.engage(reason: "test"))
            #expect(!lock.isEngaged)
        }
    }
}