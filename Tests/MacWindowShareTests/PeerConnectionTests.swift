import Testing
import Foundation
import Network
@testable import MacWindowShare
@testable import Shared

private final class MessageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [MessageEnvelope] = []
    var values: [MessageEnvelope] {
        lock.lock(); defer { lock.unlock() }
        return _values
    }
    func append(_ value: MessageEnvelope) {
        lock.lock(); _values.append(value); lock.unlock()
    }
}

@Suite @MainActor struct PeerConnectionTests {

    @Test func peersExchangeMessagesOverLoopback() async throws {
        let host = PeerConnection()
        host.approveIncoming = { _ in true }
        let client = PeerConnection()
        let received = MessageBox()
        client.onMessage = { received.append($0) }

        let key = PairingKey()
        try host.startAdvertising(deviceName: "PeerTestHost", key: key)
        let portDeadline = Date().addingTimeInterval(5)
        while host.listenerPort == nil && Date() < portDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = try #require(host.listenerPort, "listener never became ready")

        try await client.connect(to: .hostPort(host: "127.0.0.1", port: port), key: key)

        let connectDeadline = Date().addingTimeInterval(5)
        while !host.isConnected && Date() < connectDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(host.isConnected, "host never registered the incoming connection")

        let hello = HelloMessage(protocolVersion: 2, deviceName: "Host",
                                 screenWidth: 1470, screenHeight: 956, peerSide: .right)
        host.send(.hello, payload: hello.encode())

        let messageDeadline = Date().addingTimeInterval(5)
        while received.values.isEmpty && Date() < messageDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let envelope = try #require(received.values.first, "client received no message")
        #expect(envelope.type == .hello)
        #expect(HelloMessage.decode(from: envelope.payload)?.deviceName == "Host")

        client.stop()
        host.stop()
    }

    @Test func stopIsIdempotent() {
        let connection = PeerConnection()
        connection.stop()
        connection.stop()
        #expect(!connection.isConnected)
    }

    @Test func sendWithoutConnectionDoesNotCrash() {
        let connection = PeerConnection()
        connection.send(.bye, payload: Data([0]))
        #expect(true)
    }
}
@MainActor @Test func declinedPeerCannotReceiveDesktop() async throws {
    let host = PeerConnection()
    let client = PeerConnection()
    defer { host.stop(); client.stop() }
    var requested = false
    host.approveIncoming = { _ in requested = true; return false }
    let key = PairingKey()
    try host.startAdvertising(deviceName: "DeclineTest", key: key)
    for _ in 0..<100 where host.listenerPort == nil {
        try await Task.sleep(nanoseconds: 30_000_000)
    }
    let port = try #require(host.listenerPort)
    try? await client.connect(to: .hostPort(host: "127.0.0.1", port: port), key: key)
    for _ in 0..<100 where !requested {
        try await Task.sleep(nanoseconds: 30_000_000)
    }
    #expect(requested)
    #expect(!host.isConnected)
}


@Test func pairingCodeRoundTripsAndRejectsInvalidInput() {
    let key = PairingKey()
    #expect(PairingKey(code: key.code.lowercased()) == key)
    #expect(PairingKey(code: key.code.replacingOccurrences(of: "-", with: "")) == key)
    #expect(PairingKey(code: String(key.code.dropLast())) == nil)
    #expect(PairingKey(code: String(repeating: "G", count: 32)) == nil)
}

@MainActor @Test func wrongKeyCannotPromptOrReceiveFrames() async throws {
    let host = PeerConnection()
    let client = PeerConnection()
    defer { host.stop(); client.stop() }
    var prompted = false
    host.approveIncoming = { _ in prompted = true; return true }
    try host.startAdvertising(deviceName: "AuthTest", key: PairingKey())
    for _ in 0..<100 where host.listenerPort == nil {
        try await Task.sleep(nanoseconds: 30_000_000)
    }
    let port = try #require(host.listenerPort)
    client.connectTimeout = 2
    do {
        try await client.connect(to: .hostPort(host: "127.0.0.1", port: port), key: PairingKey())
        Issue.record("Invalid pairing secret accepted")
    } catch {
        #expect(!prompted)
        #expect(!host.isConnected)
        #expect(!client.isConnected)
    }
}
