import Testing
import Foundation
@testable import MacWindowShare
@testable import Shared

@Suite struct MessageEnvelopeParserTests {

    @Test func parserHandlesSplitChunks() {
        let parser = MessageEnvelopeParser()
        let bytes = MessageEnvelope(type: .mouseDelta,
                                    payload: Data(repeating: 7, count: 16)).encode()
        for byte in bytes {
            parser.append(Data([byte]))
        }
        guard case .message(let message) = parser.next() else {
            Issue.record("expected a complete message")
            return
        }
        #expect(message.type == .mouseDelta)
        #expect(message.payload.count == 16)
    }

    @Test func parserHandlesTwoMessagesInOneChunk() {
        let parser = MessageEnvelopeParser()
        let first = MessageEnvelope(type: .hello, payload: Data([1]))
        let second = MessageEnvelope(type: .bye, payload: Data([2]))
        parser.append(first.encode() + second.encode())

        guard case .message(let a) = parser.next(),
              case .message(let b) = parser.next() else {
            Issue.record("expected two messages")
            return
        }
        #expect(a.type == .hello)
        #expect(b.type == .bye)
        if case .needMore = parser.next() {} else {
            Issue.record("expected needMore after consuming both messages")
        }
    }

    @Test func parserReportsInvalidLength() {
        let parser = MessageEnvelopeParser()
        var data = Data([MessageTypeV2.videoSample.rawValue])
        data.append(contentsOf: [0x01, 0x00, 0x00, 0x01]) // 16 MiB > 8 MiB cap
        parser.append(data)
        if case .invalid = parser.next() {} else {
            Issue.record("expected invalid for an oversize payload length")
        }
    }
}