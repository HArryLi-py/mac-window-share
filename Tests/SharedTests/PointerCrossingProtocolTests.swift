import Testing
import Foundation
@testable import Shared

@Suite struct PointerCrossingProtocolTests {

    // MARK: - MessageType raw values

    @Test func mouseEnterMessageHasCorrectRawValue() {
        #expect(MessageType.mouseEnter.rawValue == 0x08)
    }

    @Test func mouseExitMessageHasCorrectRawValue() {
        #expect(MessageType.mouseExit.rawValue == 0x09)
    }

    @Test func mouseEnterInitFromRawValue() {
        let msg = MessageType(rawValue: 0x08)
        #expect(msg == .mouseEnter)
    }

    @Test func mouseExitInitFromRawValue() {
        let msg = MessageType(rawValue: 0x09)
        #expect(msg == .mouseExit)
    }

    // MARK: - CrossingMessage

    @Test func crossingMessageRoundTrip() {
        let msg = CrossingMessage(normalizedY: 0.42)
        let encoded = msg.encode()
        let decoded = CrossingMessage.decode(from: encoded)
        #expect(decoded != nil)
        #expect(abs(decoded!.normalizedY - 0.42) < 0.0001)
    }

    @Test func crossingMessageRoundTripZero() {
        let msg = CrossingMessage(normalizedY: 0.0)
        let encoded = msg.encode()
        let decoded = CrossingMessage.decode(from: encoded)
        #expect(decoded != nil)
        #expect(abs(decoded!.normalizedY) < 0.0001)
    }

    @Test func crossingMessageRoundTripOne() {
        let msg = CrossingMessage(normalizedY: 1.0)
        let encoded = msg.encode()
        let decoded = CrossingMessage.decode(from: encoded)
        #expect(decoded != nil)
        #expect(abs(decoded!.normalizedY - 1.0) < 0.0001)
    }

    @Test func crossingMessageEncodeSize() {
        let msg = CrossingMessage(normalizedY: 0.5)
        let encoded = msg.encode()
        #expect(encoded.count == 8)
    }

    @Test func crossingMessageDecodeInvalidData() {
        let tooShort = Data([0x01, 0x02, 0x03])
        let decoded = CrossingMessage.decode(from: tooShort)
        #expect(decoded == nil)
    }

    @Test func crossingMessageDecodeEmptyData() {
        let decoded = CrossingMessage.decode(from: Data())
        #expect(decoded == nil)
    }

    // MARK: - Wire format integration

    @Test func mouseEnterPacketFormat() {
        // Verify the full wire format: [messageType: 1 byte][crossingMsg: 8 bytes]
        let crossingMsg = CrossingMessage(normalizedY: 0.75)
        var packet = Data()
        packet.append(MessageType.mouseEnter.rawValue)
        packet.append(crossingMsg.encode())

        #expect(packet.count == 9)
        #expect(packet[0] == MessageType.mouseEnter.rawValue)

        let decoded = CrossingMessage.decode(from: packet.dropFirst())
        #expect(decoded != nil)
        #expect(abs(decoded!.normalizedY - 0.75) < 0.0001)
    }

    @Test func mouseExitPacketFormat() {
        let crossingMsg = CrossingMessage(normalizedY: 0.25)
        var packet = Data()
        packet.append(MessageType.mouseExit.rawValue)
        packet.append(crossingMsg.encode())

        #expect(packet.count == 9)
        #expect(packet[0] == MessageType.mouseExit.rawValue)

        let decoded = CrossingMessage.decode(from: packet.dropFirst())
        #expect(decoded != nil)
        #expect(abs(decoded!.normalizedY - 0.25) < 0.0001)
    }
}
