import AppKit
import Testing
import Foundation
import Network
@testable import MacWindowShare

@Suite @MainActor struct AppModelVideoTests {

    @Test func appModelsExchangeDecodedVideo() async throws {
        _ = NSApplication.shared
        let key = PairingKey()
        let host = AppModel(settings: makeTestSettings(), desktop: MacDesktopControl(), approveIncoming: { _ in true })
        host.sharesVideo = true
        try await host.host(deviceName: "V2Host", key: key)
        for _ in 0..<100 where host.listenerPort == nil {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let port = try #require(host.listenerPort, "host listener never became ready")

        let client = AppModel(settings: makeTestSettings())
        client.joiningCode = key.code
        try await client.join(endpoint: .hostPort(host: "127.0.0.1", port: port))

        #expect(!client.peerAllowsControl)
        host.allowRemoteControl = true
        for _ in 0..<100 where !client.peerAllowsControl {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(client.peerAllowsControl)
        host.allowRemoteControl = false
        for _ in 0..<100 where client.peerAllowsControl {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(!client.peerAllowsControl)
        client.transferCenter.offerText("test")
        for _ in 0..<100 where host.transferCenter.pending == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(host.transferCenter.pending?.size == 4)
        host.transferCenter.cancel()
        for _ in 0..<100 where !client.transferCenter.canSend {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(client.transferCenter.canSend)

        let deadline = Date().addingTimeInterval(10)
        while client.videoRenderer.bufferDepth == 0 && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let depth = client.videoRenderer.bufferDepth

        #expect(!host.peerSharesVideo)
        #expect(client.peerSharesVideo)
        #expect(host.videoRenderer.bufferDepth == 0)
        await client.leave()
        await host.leave()

        #expect(depth > 0, "client should decode at least one frame")
    }
}