import Testing
@testable import Shared

@Suite struct RoleManagerTests {
    @Test func testDefaultRoleIsHost() {
        let manager = RoleManager()
        #expect(manager.currentRole == .host)
    }

    @Test func testSwitchRoleToClient() {
        let manager = RoleManager()
        manager.switchRole(to: .client)
        #expect(manager.currentRole == .client)
    }

    @Test func testSwitchRoleToBoth() {
        let manager = RoleManager()
        manager.switchRole(to: .both)
        #expect(manager.currentRole == .both)
    }
}
