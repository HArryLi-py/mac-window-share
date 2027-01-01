import Testing
import AppKit
import Foundation
import Shared
import Network
@testable import MacWindowShare

@Suite @MainActor struct ControlSessionTests {

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MWS_LIVE_INPUT"] == "1",
                   "Uses real global keyboard and mouse taps on this Mac"))
    func takeControlRoundTrip() async throws {
        let key = PairingKey()
        let host = AppModel(settings: makeTestSettings(), desktop: MacDesktopControl(), approveIncoming: { _ in true })
        try await host.host(deviceName: "ControlHost", key: key)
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

        host.allowRemoteControl = true
        for _ in 0..<100 where !client.peerAllowsControl {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try #require(client.peerAllowsControl)
        client.takeControl()

        let controlDeadline = Date().addingTimeInterval(10)
        while host.controlRole != .controlled && Date() < controlDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let hostControlled = host.controlRole == .controlled

        host.releaseControl(reason: 1)

        let releaseDeadline = Date().addingTimeInterval(10)
        while client.controlRole != .idle && Date() < releaseDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let clientIdle = client.controlRole == .idle

        await client.leave()
        await host.leave()

        #expect(hostControlled, "host must enter .controlled when the client takes control")
        #expect(clientIdle, "controller must return to idle when the host releases")
    }
}
@MainActor
private final class TestDesktop: DesktopControl {
    let tap = InputTap()
    var position: CGPoint = .zero
    var capturing = false
    var engaged = false
    var keys = Set<UInt16>()
    var buttons = Set<MouseButton>()

    func startCapture(at center: CGPoint) -> Bool {
        capturing = true
        position = center
        return true
    }

    func stopCapture(returningTo point: CGPoint) {
        capturing = false
        position = point
    }

    func engage(at point: CGPoint, peerName: String, onEscape: @escaping () -> Void) -> Bool {
        position = point
        engaged = true
        return true
    }

    func release() { engaged = false }

    func move(dx: Double, dy: Double, dragging: MouseButton?) -> CGPoint {
        position = CursorBoundary.move(position, dx: dx, dy: dy, screens: CursorBoundary.screenFrames())
        return position
    }

    func button(_ button: MouseButton, pressed: Bool) {
        if pressed { buttons.insert(button) } else { buttons.remove(button) }
    }

    func key(_ code: UInt16, pressed: Bool, modifiers: KeyModifiers) {
        if pressed { keys.insert(code) } else { keys.remove(code) }
    }

    func scroll(dx: Double, dy: Double, phase: UInt8) {}
}

extension ControlSessionTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(condition())
    }

    @Test func encryptedEdgeCrossingAndDisconnectRelease() async throws {
        _ = NSApplication.shared
        let a = TestDesktop()
        let b = TestDesktop()
        let right = CursorBoundary.linkedScreen(edge: .right)
        let left = CursorBoundary.linkedScreen(edge: .left)
        a.position = CGPoint(x: right.maxX - 1, y: right.midY)
        b.position = CGPoint(x: left.midX, y: left.midY)
        let host = AppModel(settings: makeTestSettings(edgeTakeover: true), desktop: a,
                            approveIncoming: { _ in true })
        let client = AppModel(settings: makeTestSettings(edgeTakeover: true, autoReconnect: false), desktop: b)
        try await host.host(deviceName: "EdgeTest")
        try await waitUntil { host.listenerPort != nil }
        let port = try #require(host.listenerPort)
        client.joiningCode = try #require(host.sessionKey).code
        try await client.join(endpoint: .hostPort(host: "127.0.0.1", port: port))
        try await waitUntil { host.isConnected && client.isConnected }
        host.takeControl()
        #expect(!a.capturing)
        host.allowRemoteControl = true
        client.allowRemoteControl = true
        try await waitUntil { a.capturing && b.engaged }
        #expect(abs(b.position.y - left.midY) < 2)
        a.tap.onMouseDelta?(-40, 0)
        try await waitUntil { !a.capturing && !b.engaged }
        #expect(abs(a.position.y - right.midY) < 3)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(!b.capturing)
        b.position = CGPoint(x: left.midX, y: left.midY)
        try await Task.sleep(nanoseconds: 150_000_000)
        b.position.x = left.minX
        try await waitUntil { b.capturing && a.engaged }
        b.tap.onKey?(12, true, [])
        b.tap.onButton?(.left, true)
        b.tap.onButton?(.right, true)
        try await waitUntil { a.keys.contains(12) && a.buttons.count == 2 }
        await client.leave()
        try await waitUntil { !a.engaged }
        #expect(!b.capturing)
        #expect(a.keys.isEmpty && a.buttons.isEmpty)
        #expect(!host.allowRemoteControl)
        await host.leave()
    }
}
