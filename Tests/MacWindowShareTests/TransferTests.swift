import Foundation
import Shared
import Testing
@testable import MacWindowShare

@Suite @MainActor struct TransferTests {
    @Test func textOnlyLeavesAfterMatchingAcceptance() throws {
        let center = TransferCenter()
        var packets: [Data] = []
        center.send = { packets.append($0) }
        let text = "你好，Mac 👋"
        center.offerText(text)
        center.offerText("busy")
        #expect(packets.count == 1)
        let frame = try #require(TransferFrame(packets[0]))
        #expect(frame.kind == .text)
        #expect(frame.body.count == 4)
        #expect(TransferOffer(frame)?.size == text.utf8.count)

        center.receive(TransferFrame(.accept, id: frame.id ^ 1).encoded)
        #expect(packets.count == 1)
        let accept = TransferFrame(.accept, id: frame.id).encoded
        center.receive(accept)
        center.receive(accept)
        #expect(packets.count == 2)
        let content = try #require(TransferFrame(packets[1]))
        #expect(content.kind == .content)
        #expect(content.body == Data(text.utf8))
        center.receive(TransferFrame(.complete, id: frame.id).encoded)
        #expect(center.canSend)
    }

    @Test func invalidLengthsAndNamesAreRejected() throws {
        let offer = try #require(TransferOffer(wireID: 17, name: "报告.txt", size: 12))
        let packet = offer.frame.encoded
        for length in 0..<13 {
            #expect(TransferFrame(packet.prefix(length)) == nil)
        }
        let slice = (Data([0]) + packet).dropFirst()
        let frame = try #require(TransferFrame(slice))
        #expect(TransferOffer(frame)?.name == offer.name)
        #expect(TransferFrame(Data([255]) + packet.dropFirst()) == nil)
        #expect(TransferFrame(TransferFrame(.accept, id: 1, body: Data([0])).encoded) == nil)
        #expect(TransferFrame(Data(repeating: 0, count: MessageEnvelope.maxPayloadSize + 1)) == nil)
        #expect(TransferOffer(wireID: 1, name: nil, size: 0) == nil)
        #expect(TransferOffer(wireID: 1, name: nil, size: TransferOffer.textLimit + 1) == nil)
        #expect(TransferOffer(wireID: 1, name: "a", size: TransferOffer.fileLimit + 1) == nil)
        #expect(TransferOffer.fileLimit + 9 <= MessageEnvelope.maxPayloadSize)
        #expect(TransferOffer(wireID: 1, name: "empty", size: 0) != nil)
        for name in ["", ".", "..", "../evil", "/tmp/a", "a:b", "a\\b", "a\0b", "a\nb",
                     ".hidden", "a\u{202E}txt", String(repeating: "x", count: 256)] {
            #expect(TransferOffer(wireID: 1, name: name, size: 1) == nil)
        }
        let center = TransferCenter()
        center.send = { _ in Issue.record("Malformed offers should be ignored") }
        center.receive(TransferFrame(.text, id: 1, body: Data(repeating: 255, count: 4)).encoded)
        center.receive(TransferFrame(.file, id: 2, body: Data([0, 0, 0, 1, 255])).encoded)
        #expect(center.canSend)
    }

    @Test func pendingOfferCannotBeReplacedOrAcceptedAfterReset() throws {
        let center = TransferCenter()
        var replies: [Data] = []
        center.send = { replies.append($0) }
        let first = try #require(TransferOffer(wireID: 42, name: "a.txt", size: 1))
        let other = try #require(TransferOffer(wireID: 43, name: nil, size: 2))
        center.receive(first.frame.encoded)
        let pending = try #require(center.pending)
        center.accept(pending)
        center.receive(TransferFrame(.content, id: 42, body: Data([1])).encoded)
        #expect(replies.isEmpty)
        center.receive(other.frame.encoded)
        #expect(center.pending?.id == pending.id)
        #expect(replies == [TransferFrame(.cancel, id: 43).encoded])
        center.reset()
        center.receive(first.frame.encoded)
        center.accept(pending, savingTo: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(replies.count == 1)
        center.cancel()
        #expect(replies.last == TransferFrame(.cancel, id: 42).encoded)
        #expect(center.canSend)
    }

    @Test func invalidContentFailsBeforeClipboardAccess() throws {
        let center = TransferCenter()
        var replies: [Data] = []
        center.send = { replies.append($0) }
        let offer = try #require(TransferOffer(wireID: 1, name: nil, size: 1))
        for bytes in [Data(), Data([0xff]), Data([1, 2])] {
            center.receive(offer.frame.encoded)
            let pending = try #require(center.pending)
            center.accept(pending)
            center.receive(TransferFrame(.content, id: 1, body: bytes).encoded)
            #expect(replies.last == TransferFrame(.cancel, id: 1).encoded)
            #expect(center.canSend)
        }
    }

    @Test func droppedFileRequiresSaveDestinationAndRoundTrips() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let source = folder.appendingPathComponent("样本.bin")
        let destination = folder.appendingPathComponent("chosen.bin")
        let bytes = Data([0, 1, 254, 255])
        try bytes.write(to: source)
        let sender = TransferCenter()
        let receiver = TransferCenter()
        sender.send = { [weak receiver] in receiver?.receive($0) }
        receiver.send = { [weak sender] in sender?.receive($0) }

        #expect(!sender.offerFiles([source, destination]))
        #expect(sender.offerFiles([source]))
        let deadline = Date().addingTimeInterval(5)
        while receiver.pending == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let offer = try #require(receiver.pending)
        #expect(offer.name == source.lastPathComponent)
        #expect(offer.size == bytes.count)
        #expect(!manager.fileExists(atPath: destination.path))
        receiver.accept(offer, savingTo: destination)
        while !sender.canSend && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(sender.canSend)
        #expect(receiver.canSend)
        let result = try Data(contentsOf: destination)
        #expect(result == bytes)
    }
}
