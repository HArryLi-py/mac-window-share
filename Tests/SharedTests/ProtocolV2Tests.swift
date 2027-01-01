import Testing
import Foundation
@testable import Shared

@Suite struct ProtocolV2Tests {

    @Test func envelopeRoundTrip() {
        let env = MessageEnvelope(type: .hello, payload: Data([1, 2, 3]))
        let decoded = MessageEnvelope.decode(from: env.encode())
        #expect(decoded?.type == .hello)
        #expect(decoded?.payload == Data([1, 2, 3]))
    }

    @Test func envelopeRejectsOversizeLength() {
        var data = Data([MessageTypeV2.videoSample.rawValue])
        data.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF]) // 4 GiB
        #expect(MessageEnvelope.decode(from: data) == nil)
    }

    @Test func helloRoundTrip() {
        let msg = HelloMessage(protocolVersion: 2, deviceName: "Mac", screenWidth: 1470,
                               screenHeight: 956, peerSide: .right)
        #expect(HelloMessage.decode(from: msg.encode()) == msg)
    }

    @Test func takeControlCarriesEdgeAndY() {
        let msg = TakeControlMessage(edge: .left, normalizedY: 0.42)
        #expect(TakeControlMessage.decode(from: msg.encode()) == msg)
    }

    @Test func videoConfigRoundTrip() {
        let msg = VideoConfigMessage(sps: Data([1, 2, 3]), pps: Data([4, 5]))
        #expect(VideoConfigMessage.decode(from: msg.encode()) == msg)
    }

    @Test func mouseDeltaRoundTrip() {
        let msg = MouseDeltaMessage(dx: 1.5, dy: -2.25)
        #expect(MouseDeltaMessage.decode(from: msg.encode()) == msg)
    }

    @Test func scrollRoundTrip() {
        let msg = ScrollMessage(dx: 0.5, dy: -3, phase: 2)
        #expect(ScrollMessage.decode(from: msg.encode()) == msg)
    }

    @Test func videoSampleHeaderRoundTrip() {
        let header = VideoSampleHeader(isKeyframe: true, ptsMicros: 123_456, width: 1470, height: 956)
        #expect(VideoSampleHeader.decode(from: header.encode()) == header)
    }

    @Test func statsRoundTrip() {
        let msg = StatsMessage(fps: 30, bitrateKbps: 10_240, latencyMs: 42)
        #expect(StatsMessage.decode(from: msg.encode()) == msg)
    }
}
@Suite struct PingMessageTests {
    @Test func pingRoundTrip() {
        let ping = PingMessage(sentMicros: 1_234_567)
        #expect(PingMessage.decode(from: ping.encode()) == ping)
    }
}
