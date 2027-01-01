import Foundation
import Testing
@testable import Shared

@Suite struct ProtocolTests {
    @Test func testFrameHeaderRoundTrip() {
        let header = FrameHeader(sequenceNumber: 42, timestamp: 1234567890, width: 1920, height: 1080, dataSize: 1024)
        let data = header.encode()
        let decoded = FrameHeader.decode(from: data)
        #expect(decoded?.sequenceNumber == 42)
        #expect(decoded?.width == 1920)
    }

    @Test func testInputEventMouseRoundTrip() {
        let event = InputEvent.mouse(x: 100.5, y: 200.3, button: .left, pressed: true)
        let data = event.encode()
        let decoded = InputEvent.decode(from: data)
        #expect(decoded == event)
    }

    @Test func testInputEventMouseDragRoundTrip() {
        let event = InputEvent.mouseDrag(x: 0.25, y: 0.75, button: .left)
        let data = event.encode()
        let decoded = InputEvent.decode(from: data)
        #expect(decoded == event)
    }

    @Test func testInputEventKeyRoundTrip() {
        let event = InputEvent.key(keyCode: 0x00, pressed: true, modifiers: [])
        let data = event.encode()
        let decoded = InputEvent.decode(from: data)
        #expect(decoded == event)
    }

    @Test func testMessageTypeRawValues() {
        #expect(MessageType.frame.rawValue == 0x01)
        #expect(MessageType.input.rawValue == 0x02)
        #expect(MessageType.hello.rawValue == 0x03)
        #expect(MessageType.bye.rawValue == 0x04)
        #expect(MessageType.takeControl.rawValue == 0x05)
        #expect(MessageType.releaseControl.rawValue == 0x06)
        #expect(MessageType.resize.rawValue == 0x07)
    }

    @Test func testControlMessageTypesInitFromRawValue() {
        #expect(MessageType(rawValue: 0x05) == .takeControl)
        #expect(MessageType(rawValue: 0x06) == .releaseControl)
        #expect(MessageType(rawValue: 0xFF) == nil)
    }

    @Test func testResizeMessageRoundTrip() {
        let msg = ResizeMessage(width: 1920.0, height: 1080.0)
        let data = msg.encode()
        #expect(data.count == 16)
        let decoded = ResizeMessage.decode(from: data)
        #expect(decoded == msg)
    }

    @Test func testResizeMessageFractionalDimensions() {
        let msg = ResizeMessage(width: 1280.5, height: 720.25)
        let data = msg.encode()
        let decoded = ResizeMessage.decode(from: data)
        #expect(decoded?.width == 1280.5)
        #expect(decoded?.height == 720.25)
    }

    @Test func testResizeMessageDecodeInvalidData() {
        let shortData = Data(count: 15)
        #expect(ResizeMessage.decode(from: shortData) == nil)

        let emptyData = Data()
        #expect(ResizeMessage.decode(from: emptyData) == nil)
    }
}
