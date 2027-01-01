import Testing
import Foundation
import Network
import Shared
@testable import MacWindowShare

@Suite(.serialized) struct ClientNetworkServiceTests {
    @Test func clientBrowsesForHosts() async throws {
        // Start a host so the client can discover it
        let host = HostNetworkService()
        try await host.start()

        let service = ClientNetworkService()
        let discovered = DiscoveredHostTracker()

        service.onHostDiscovered = { endpoint in
            discovered.fulfill()
        }

        try await service.startBrowsing()

        // Poll for discovery with 10s timeout
        let startTime = Date()
        while !discovered.wasDiscovered && Date().timeIntervalSince(startTime) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000) // 0.1s
        }

        service.stop()
        host.stop()

        #expect(discovered.wasDiscovered, "Should discover a host within 10s")
    }

    @Test func clientStopsCleanly() async throws {
        let service = ClientNetworkService()
        try await service.startBrowsing()
        // Brief wait to ensure browser starts
        try await Task.sleep(nanoseconds: 200_000_000) // 0.2s
        service.stop()
        // Endpoints should be cleared after stop
        #expect(service.discoveredEndpoints.isEmpty)
    }

    @Test func clientConnectsAndSendsData() async throws {
        // Start host
        let host = HostNetworkService()
        try await host.start()

        let hostReceived = DataTracker()
        host.onDataReceived = { data in
            hostReceived.record(data)
        }

        let clientConnectedTracker = BoolTracker()
        host.onClientConnected = {
            clientConnectedTracker.set(true)
        }

        // Start client and discover host
        let client = ClientNetworkService()
        let discovered = DiscoveredHostTracker()
        var discoveredEndpoint: NWEndpoint?

        client.onHostDiscovered = { endpoint in
            discoveredEndpoint = endpoint
            discovered.fulfill()
        }

        try await client.startBrowsing()

        // Wait for discovery
        let startTime = Date()
        while !discovered.wasDiscovered && Date().timeIntervalSince(startTime) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(discovered.wasDiscovered, "Should discover a host")

        guard let endpoint = discoveredEndpoint else {
            Issue.record("No endpoint discovered")
            client.stop()
            host.stop()
            return
        }

        // Connect to the host
        try await client.connect(to: endpoint)

        // Wait for host to see the connection
        let connectStart = Date()
        while !clientConnectedTracker.value && Date().timeIntervalSince(connectStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(clientConnectedTracker.value, "Host should see client connected")

        // Send data from client to host
        let testData = Data([0xDE, 0xAD, 0xBE, 0xEF])
        client.send(data: testData)

        // Wait for host to receive
        let recvStart = Date()
        while hostReceived.lastData == nil && Date().timeIntervalSince(recvStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(hostReceived.lastData == testData, "Host should receive the sent data")

        client.stop()
        host.stop()
    }

    @Test func sendWithNoConnectionDoesNotCrash() {
        let service = ClientNetworkService()
        // Sending before any host connection should be a no-op
        service.send(data: Data([0x01, 0x02, 0x03]))
    }

    @Test func clientReconnectsOnUnexpectedDisconnect() async throws {
        // Start host
        let host = HostNetworkService()
        try await host.start()

        let client = ClientNetworkService()
        let discovered = DiscoveredHostTracker()
        var discoveredEndpoint: NWEndpoint?

        client.onHostDiscovered = { endpoint in
            discoveredEndpoint = endpoint
            discovered.fulfill()
        }

        try await client.startBrowsing()

        // Wait for discovery
        let startTime = Date()
        while !discovered.wasDiscovered && Date().timeIntervalSince(startTime) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(discovered.wasDiscovered, "Should discover a host")
        guard discovered.wasDiscovered else {
            client.stop()
            host.stop()
            return
        }
        guard let endpoint = discoveredEndpoint else {
            Issue.record("No endpoint discovered")
            client.stop()
            host.stop()
            return
        }

        // Track reconnection state
        let reconnectingTracker = BoolTracker()
        client.onReconnecting = { isReconnecting in
            reconnectingTracker.set(isReconnecting)
        }

        let disconnectedTracker = BoolTracker()
        client.onDisconnected = {
            disconnectedTracker.set(true)
        }

        // Connect
        try await client.connect(to: endpoint)

        // Wait for host to see connection
        let connStart = Date()
        while Date().timeIntervalSince(connStart) < 2.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        // Host stops, which kills the TCP connection (unexpected disconnect from client's perspective)
        host.stop()

        // Wait for client to detect disconnect and start reconnection
        let reconnStart = Date()
        while !reconnectingTracker.value && Date().timeIntervalSince(reconnStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        client.stop()

        #expect(disconnectedTracker.value, "Client should detect disconnection")
        #expect(reconnectingTracker.value, "Client should start reconnection after unexpected disconnect")
    }

    @Test func clientDoesNotReconnectOnStop() async throws {
        // Start host
        let host = HostNetworkService()
        try await host.start()

        let client = ClientNetworkService()
        let discovered = DiscoveredHostTracker()
        var discoveredEndpoint: NWEndpoint?

        client.onHostDiscovered = { endpoint in
            discoveredEndpoint = endpoint
            discovered.fulfill()
        }

        try await client.startBrowsing()

        // Wait for discovery
        let startTime = Date()
        while !discovered.wasDiscovered && Date().timeIntervalSince(startTime) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(discovered.wasDiscovered, "Should discover a host")
        guard discovered.wasDiscovered else {
            client.stop()
            host.stop()
            return
        }
        guard let endpoint = discoveredEndpoint else {
            Issue.record("No endpoint discovered")
            client.stop()
            host.stop()
            return
        }

        let reconnectingTracker = BoolTracker()
        client.onReconnecting = { isReconnecting in
            reconnectingTracker.set(isReconnecting)
        }

        // Connect
        try await client.connect(to: endpoint)

        // Wait briefly for connection to settle
        try await Task.sleep(nanoseconds: 500_000_000)

        // Client calls stop() — this is an intentional disconnect
        client.stop()

        // Wait a bit to confirm no reconnection is triggered
        try await Task.sleep(nanoseconds: 2_000_000_000)

        host.stop()

        #expect(!reconnectingTracker.value, "Client should NOT start reconnection after intentional stop()")
    }

    @Test func clientReconnectsSuccessfully() async throws {
        // Use NWListener directly to control when connections are accepted/dropped.
        // The listener stays up throughout the test, so the client can reconnect to the same port.
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let listener = try NWListener(using: params)

        let connectionReceived = BoolTracker()
        let secondConnectionReceived = BoolTracker()
        var firstConnection: NWConnection?
        var secondConnection: NWConnection?

        // Use a counter to distinguish first and second connections
        var connectionCount = 0
        let countLock = NSLock()

        listener.newConnectionHandler = { connection in
            countLock.lock()
            connectionCount += 1
            let count = connectionCount
            countLock.unlock()

            if count == 1 {
                firstConnection = connection
                connectionReceived.set(true)
            } else if count == 2 {
                secondConnection = connection
                secondConnectionReceived.set(true)
            }

            connection.stateUpdateHandler = { state in
                if state == .ready {
                    // Connection is ready
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flag = ContinuationFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if flag.trySet() { continuation.resume() }
                case .failed(let error):
                    if flag.trySet() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
        }

        guard let port = listener.port else {
            Issue.record("Listener has no port")
            listener.cancel()
            return
        }

        // Client connects to localhost on the listener's port
        let client = ClientNetworkService()
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)

        let reconnectingTracker = BoolTracker()
        let reconnectionTriggered = BoolTracker()
        var reconnectionEnded = false
        let reconnectionEndedLock = NSLock()

        client.onReconnecting = { isReconnecting in
            reconnectingTracker.set(isReconnecting)
            if isReconnecting {
                reconnectionTriggered.set(true)
            }
            if !isReconnecting {
                reconnectionEndedLock.lock()
                reconnectionEnded = true
                reconnectionEndedLock.unlock()
            }
        }

        let connectedTracker = BoolTracker()
        var connectCount = 0
        let connectCountLock = NSLock()
        client.onConnected = {
            connectCountLock.lock()
            connectCount += 1
            connectCountLock.unlock()
            connectedTracker.set(true)
        }

        try await client.connect(to: endpoint)

        // Wait for the listener to receive the first connection
        let waitStart = Date()
        while !connectionReceived.value && Date().timeIntervalSince(waitStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(connectionReceived.value, "Listener should receive first connection")
        guard connectionReceived.value else {
            client.stop()
            listener.cancel()
            return
        }

        // Drop the first connection (simulate unexpected disconnect)
        firstConnection?.cancel()

        // Wait for the listener to receive the second connection (from client's auto-reconnect)
        let reconnectWaitStart = Date()
        while !secondConnectionReceived.value && Date().timeIntervalSince(reconnectWaitStart) < 15.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        client.stop()
        listener.cancel()

        #expect(reconnectionTriggered.value, "Client should enter reconnecting state")
        #expect(secondConnectionReceived.value, "Client should successfully reconnect to the listener")

        connectCountLock.lock()
        let totalConnects = connectCount
        connectCountLock.unlock()
        #expect(totalConnects >= 2, "Client should have connected at least twice (initial + reconnect)")
    }

    @Test func hostAcceptsNewConnectionAfterClientDisconnects() async throws {
        // Start host
        let host = HostNetworkService()
        try await host.start()

        let disconnectTracker = BoolTracker()
        let reconnectTracker = BoolTracker()
        host.onClientDisconnected = {
            disconnectTracker.set(true)
        }
        host.onClientConnected = {
            reconnectTracker.set(true)
        }

        // First client connects
        let client1 = ClientNetworkService()
        let discovered1 = DiscoveredHostTracker()
        var endpoint1: NWEndpoint?

        client1.onHostDiscovered = { ep in
            endpoint1 = ep
            discovered1.fulfill()
        }

        try await client1.startBrowsing()

        let start1 = Date()
        while !discovered1.wasDiscovered && Date().timeIntervalSince(start1) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(discovered1.wasDiscovered, "Client 1 should discover host")
        guard discovered1.wasDiscovered else {
            client1.stop()
            host.stop()
            return
        }
        guard let ep1 = endpoint1 else {
            Issue.record("No endpoint discovered")
            client1.stop()
            host.stop()
            return
        }

        // Reset the reconnect tracker since the first connection also fires onClientConnected
        reconnectTracker.set(false)

        try await client1.connect(to: ep1)

        // Wait for connection to settle
        try await Task.sleep(nanoseconds: 500_000_000)

        // First client disconnects
        client1.stop()

        // Wait for host to detect disconnection
        let discStart = Date()
        while !disconnectTracker.value && Date().timeIntervalSince(discStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(disconnectTracker.value, "Host should detect client disconnection")

        // Second client connects
        let client2 = ClientNetworkService()
        let discovered2 = DiscoveredHostTracker()
        var endpoint2: NWEndpoint?

        client2.onHostDiscovered = { ep in
            endpoint2 = ep
            discovered2.fulfill()
        }

        try await client2.startBrowsing()

        let start2 = Date()
        while !discovered2.wasDiscovered && Date().timeIntervalSince(start2) < 10.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(discovered2.wasDiscovered, "Client 2 should discover host")
        guard discovered2.wasDiscovered else {
            client2.stop()
            host.stop()
            return
        }
        guard let ep2 = endpoint2 else {
            Issue.record("No endpoint discovered for client 2")
            client2.stop()
            host.stop()
            return
        }

        try await client2.connect(to: ep2)

        // Wait for host to see the new connection
        let reconnStart = Date()
        while !reconnectTracker.value && Date().timeIntervalSince(reconnStart) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        client2.stop()
        host.stop()

        #expect(reconnectTracker.value, "Host should accept new client connection after previous client disconnected")
    }
}

/// Thread-safe discovery tracker for tests
final class DiscoveredHostTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _discovered = false
    var wasDiscovered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _discovered
    }
    func fulfill() {
        lock.lock()
        defer { lock.unlock() }
        _discovered = true
    }
}

/// Thread-safe data tracker for tests
final class DataTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _lastData: Data?
    var lastData: Data? {
        lock.lock()
        defer { lock.unlock() }
        return _lastData
    }
    func record(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        _lastData = data
    }
}

/// Thread-safe bool tracker for tests
final class BoolTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
    func set(_ newValue: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _value = newValue
    }
}
