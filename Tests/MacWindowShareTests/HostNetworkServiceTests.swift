import Testing
import Foundation
import Network
@testable import MacWindowShare

@Suite struct HostNetworkServiceTests {
    @Test func hostStartsAdvertising() async throws {
        let service = HostNetworkService()
        try await service.start()
        #expect(service.listener != nil)
        service.stop()
    }

    @Test func hostStopsCleanly() async throws {
        let service = HostNetworkService()
        try await service.start()
        #expect(service.listener != nil)
        service.stop()
        // After stop, listener should be nil
        #expect(service.listener == nil)
    }

    @Test func sendWithNoConnectionDoesNotCrash() {
        let service = HostNetworkService()
        // Sending before any client connects should be a no-op
        service.send(data: Data([0x01, 0x02, 0x03]))
    }
}
