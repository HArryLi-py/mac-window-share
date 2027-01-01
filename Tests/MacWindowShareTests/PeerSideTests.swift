import Testing
@testable import MacWindowShare
@testable import Shared

@Suite struct PeerSideTests {
    @Test func autoSideDependsOnRole() {
        #expect(AppModel.effectivePeerSide(auto: true, configured: .left, isHosting: true) == .right)
        #expect(AppModel.effectivePeerSide(auto: true, configured: .right, isHosting: false) == .left)
    }

    @Test func manualSideWinsOverRole() {
        #expect(AppModel.effectivePeerSide(auto: false, configured: .left, isHosting: true) == .left)
        #expect(AppModel.effectivePeerSide(auto: false, configured: .right, isHosting: false) == .right)
    }
}
