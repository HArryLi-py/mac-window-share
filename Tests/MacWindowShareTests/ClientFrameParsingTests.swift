import Testing
import AppKit
import Network
import Foundation
@testable import MacWindowShare
@testable import Shared

@Suite @MainActor struct ClientFrameParsingTests {

    /// A control message (e.g. `.releaseControl`) must not corrupt the reassembly
    /// buffer: the parser has to keep decoding frames that arrive afterwards.
    @Test func controlMessageDoesNotBreakFrameParsing() async throws {
        _ = NSApplication.shared

        let host = HostNetworkService()
        try await host.start()
        let port = try #require(host.listener?.port, "host listener has no port")

        let client = ClientViewModel()
        try await client.connect(to: .hostPort(host: "127.0.0.1", port: port))

        let framePacket = Self.makeFramePacket(width: 64, height: 64)

        let deadline = Date().addingTimeInterval(5)
        while client.videoRenderer.bufferDepth == 0 && Date() < deadline {
            // Send the control message first, then a frame. If `removeFirst` leaves a
            // non-zero Data startIndex, the parser traps on `frameBuffer[0]`.
            host.send(data: Data([MessageType.releaseControl.rawValue]))
            host.send(data: framePacket)
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let depth = client.videoRenderer.bufferDepth
        let dropped = client.videoRenderer.droppedFrameCount

        client.disconnect()
        host.stop()

        #expect(depth > 0, "client should still decode frames after a control message (dropped: \(dropped))")
    }

    private static func makeFramePacket(width: Int, height: Int) -> Data {
        let bytesPerRow = width * 4
        let dataSize = bytesPerRow * height
        let header = FrameHeader(
            sequenceNumber: 0,
            timestamp: 0,
            width: UInt16(width),
            height: UInt16(height),
            dataSize: UInt32(dataSize)
        )
        var packet = Data(capacity: 1 + 20 + dataSize)
        packet.append(MessageType.frame.rawValue)
        packet.append(header.encode())
        packet.append(Data(count: dataSize))
        return packet
    }
}