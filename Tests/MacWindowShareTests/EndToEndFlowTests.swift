import Testing
import Foundation
import Network
@testable import MacWindowShare

/// Gated behind `MWS_E2E=1`: two keyboard/mouse-only peers and a real
/// reconnect. Run explicitly:
///     MWS_E2E=1 swift test --filter EndToEndFlowTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MWS_E2E"] == "1",
                "Set MWS_E2E=1 to run the end-to-end flow test"))
@MainActor struct EndToEndFlowTests {

    @Test func reconnectsAfterHostRestart() async throws {
        let key = PairingKey()
        let host = AppModel(settings: makeTestSettings(), desktop: MacDesktopControl(), approveIncoming: { _ in true })
        try await host.host(deviceName: "E2EHost", key: key)
        for _ in 0..<100 where host.listenerPort == nil {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let port = try #require(host.listenerPort, "host listener never became ready")

        let client = AppModel(settings: makeTestSettings())
        client.joiningCode = key.code
        try await client.join(endpoint: .hostPort(host: "127.0.0.1", port: port))

        let connectDeadline = Date().addingTimeInterval(10)
        while !client.isConnected && Date() < connectDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(client.isConnected)

        await host.leave()

        let reconnectDeadline = Date().addingTimeInterval(10)
        while client.state != .reconnecting && Date() < reconnectDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let enteredReconnecting = client.state == .reconnecting
        #expect(enteredReconnecting, "client should enter .reconnecting after the host goes away")

        // Bring a host back on the same port so the saved endpoint is reachable.
        let restarted = AppModel(settings: makeTestSettings(), desktop: MacDesktopControl(), approveIncoming: { _ in true })
        try await restarted.host(deviceName: "E2EHost2", port: port, key: key)

        let recoveredDeadline = Date().addingTimeInterval(25)
        while !client.isConnected && Date() < recoveredDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let recovered = client.isConnected

        await client.leave()
        await restarted.leave()

        #expect(recovered, "client should reconnect to the restarted host")
    }
}