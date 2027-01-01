import AppKit
import Network
import Shared
import Testing
@testable import MacWindowShare

@Suite @MainActor
struct WindowCollaborationTests {
    @Test func coordinatesExcludeLetterboxAndUseTopLeftOrigin() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 400)
        let video = CGSize(width: 800, height: 400)
        #expect(PeerVideoNSView.imagePoint(at: CGPoint(x: 100, y: 320), in: bounds,
                                          imageSize: video, isFlipped: false) == nil)
        let point = PeerVideoNSView.imagePoint(at: CGPoint(x: 100, y: 250), in: bounds,
                                               imageSize: video, isFlipped: false)
        #expect(point == WindowPoint(x: 0.25, y: 0.25))
        #expect(!WindowPoint(x: .infinity, y: 0.5).isValid)
        #expect(!WindowPoint(x: -0.1, y: 0.5).isValid)
    }

    @Test func peerPermissionGatesInputAndRevocation() async throws {
        _ = NSApplication.shared
        let key = PairingKey()
        let host = PeerConnection()
        host.approveIncoming = { _ in true }
        let model = AppModel(settings: makeTestSettings(edgeTakeover: false))
        defer { host.stop() }
        try host.startAdvertising(deviceName: "WindowCollaborationTest", key: key)
        try await waitUntil { host.listenerPort != nil }
        model.joiningCode = key.code
        let port = try #require(host.listenerPort)
        try await model.join(endpoint: .hostPort(host: "127.0.0.1", port: port))
        let incoming = AsyncStream<WindowInteraction>.makeStream()
        host.onMessage = { envelope in
            if envelope.type == .windowCollaboration,
               case .input(_, let interaction) = WindowCollaborationMessage.decode(from: envelope.payload) {
                incoming.continuation.yield(interaction)
            }
        }
        let hello = HelloMessage(protocolVersion: HelloMessage.currentProtocolVersion, deviceName: "Host",
                                 screenWidth: 800, screenHeight: 600, peerSide: .right,
                                 supportsWindowCollaboration: true)
        host.send(.hello, payload: hello.encode())
        try await waitUntil { model.peerSupportsWindowCollaboration }
        let permission = UUID()
        let permit = try #require(WindowCollaborationMessage.permission(permission).encode())
        host.send(.windowCollaboration, payload: permit)
        try await waitUntil { model.peerWindowPermission == permission }

        let click = WindowInteraction.button(WindowPoint(x: 0.24, y: 0.61), down: true, clicks: 1)
        model.sendWindowInteraction(.cancel, permission: UUID())
        model.sendWindowInteraction(click, permission: permission)

        let revoke = try #require(WindowCollaborationMessage.permission(nil).encode())
        host.send(.windowCollaboration, payload: revoke)
        try await waitUntil { model.peerWindowPermission == nil }
        model.sendWindowInteraction(.cancel, permission: permission)

        // The host observes only the actual click, never an input with an invalid grant.
        try await Task.sleep(for: .milliseconds(100))
        incoming.continuation.finish()
        var received: [WindowInteraction] = []
        for await event in incoming.stream { received.append(event) }
        #expect(received == [click])
        await model.leave()
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(predicate())
    }
}
