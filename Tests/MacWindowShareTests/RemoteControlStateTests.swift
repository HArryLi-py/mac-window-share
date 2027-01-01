import Testing
@testable import MacWindowShare
@testable import Shared

@Suite struct RemoteControlStateTests {

    @Test func stateMachineAllowsOnlyOneDirection() {
        var state = RemoteControlState()
        let beganControlling = state.beginControlling()
        #expect(beganControlling)
        let beganControlled = state.beginControlled()
        #expect(!beganControlled)
        state.end()
        #expect(state.isIdle)
        let restarted = state.beginControlled()
        #expect(restarted)
    }

    @Test func endIsIdempotent() {
        var state = RemoteControlState()
        state.end()
        #expect(state.isIdle)
        state.end()
        #expect(state.isIdle)
    }

    @Test func roleTracksTransitions() {
        var state = RemoteControlState()
        #expect(state.role == .idle)
        state.beginControlling()
        #expect(state.role == .controlling)
        state.end()
        state.beginControlled()
        #expect(state.role == .controlled)
    }
}