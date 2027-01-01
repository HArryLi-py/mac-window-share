import Foundation
import Network
import Shared
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "PeerConnection")

/// Symmetric peer transport: Bonjour discovery, one authenticated TLS connection, framed messages.
public final class PeerConnection: @unchecked Sendable {

    public enum State: Equatable {
        case idle
        case advertising
        case browsing
        case connecting
        case connected(peerName: String)
        case failed(String)
    }

    public var onStateChange: ((State) -> Void)?
    public var onMessage: ((MessageEnvelope) -> Void)?
    public var onPeerDiscovered: ((NWEndpoint, String) -> Void)?
    /// Full current peer list after every browse-result change (for pruning).
    public var onPeersChanged: (([(endpoint: NWEndpoint, name: String)]) -> Void)?

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection?.state == .ready
    }

    public var listenerPort: NWEndpoint.Port? {
        lock.lock()
        defer { lock.unlock() }
        return _listenerPort
    }

    /// How long `connect(to:)` waits before giving up (a peer stuck in
    /// `.waiting` must not hang the reconnect loop forever).
    public var connectTimeout: TimeInterval = 10

    /// Sends dispatched but not yet confirmed — the congestion signal for adaptation.
    public var sendQueueDepth: Int {
        lock.lock()
        defer { lock.unlock() }
        return _pendingSends
    }

    private let lock = NSLock()
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var pending: NWConnection?
    private var parser = MessageEnvelopeParser()
    private var _listenerPort: NWEndpoint.Port?
    private var _pendingSends = 0
    private let queue = DispatchQueue(label: "com.macwindowshare.v2.peer")
    private let serviceType = "_mws-secure._tcp"

    public init() {}

    // MARK: - Advertising

    public func startAdvertising(deviceName: String, key: PairingKey, port: NWEndpoint.Port? = nil) throws {
        resetTransport()

        let parameters = key.parameters()

        let listener: NWListener
        if let port {
            listener = try NWListener(using: parameters, on: port)
        } else {
            listener = try NWListener(using: parameters)
        }
        listener.service = NWListener.Service(name: deviceName, type: serviceType, domain: nil)
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            guard let listener, let self else { connection.cancel(); return }
            self.accept(connection, from: listener)
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.lock.withLock({ self.listener === listener }) else { return }
            switch state {
            case .ready:
                self.lock.lock()
                self._listenerPort = self.listener?.port
                self.lock.unlock()
                self.setState(.advertising)
            case .failed(let error):
                self.setState(.failed(error.localizedDescription))
            default:
                break
            }
        }

        lock.lock()
        self.listener = listener
        lock.unlock()
        listener.start(queue: queue)
    }

    // MARK: - Browsing

    public func startBrowsing() throws {
        resetTransport()

        let parameters = NWParameters()
        parameters.includePeerToPeer = true

        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, self.lock.withLock({ self.browser === browser }) else { return }
            let peers: [(endpoint: NWEndpoint, name: String)] = results.map {
                ($0.endpoint, Self.name(of: $0.endpoint))
            }
            self.onPeersChanged?(peers)
            for peer in peers {
                self.onPeerDiscovered?(peer.endpoint, peer.name)
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, self.lock.withLock({ self.browser === browser }) else { return }
            switch state {
            case .ready:
                self.setState(.browsing)
            case .failed(let error):
                self.setState(.failed(error.localizedDescription))
            default:
                break
            }
        }

        lock.lock()
        self.browser = browser
        lock.unlock()
        browser.start(queue: queue)
    }

    // MARK: - Connecting

    public func connect(to endpoint: NWEndpoint, key: PairingKey) async throws {
        resetTransport()
        setState(.connecting)
        let peer = NWConnection(to: endpoint, using: key.parameters())
        lock.withLock { pending = peer }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let flag = ContinuationFlag()
                let timeout = DispatchWorkItem { [weak self] in
                    guard flag.trySet() else { return }
                    self?.discardPending(peer)
                    continuation.resume(throwing: NWError.posix(.ETIMEDOUT))
                }
                queue.asyncAfter(deadline: .now() + connectTimeout, execute: timeout)
                @Sendable func fail(_ error: Error) {
                    guard flag.trySet() else { return }
                    timeout.cancel()
                    self.discardPending(peer)
                    continuation.resume(throwing: error)
                }
                peer.stateUpdateHandler = { [weak peer, weak self] state in
                    guard let peer, let self else { fail(CancellationError()); return }
                    switch state {
                    case .ready:
                        timeout.cancel()
                        // The first encrypted byte is the host's explicit approval.
                        self.queue.asyncAfter(deadline: .now() + 45) {
                            fail(NWError.posix(.ETIMEDOUT))
                        }
                        peer.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, error in
                            guard data == Data([1]), error == nil else {
                                fail(error ?? NWError.posix(.ECONNREFUSED))
                                return
                            }
                            guard flag.trySet() else { return }
                            guard self.activate(peer, name: Self.name(of: endpoint)) else {
                                continuation.resume(throwing: CancellationError())
                                return
                            }
                            continuation.resume()
                        }
                    case .failed(let error): fail(error)
                    case .cancelled: fail(CancellationError())
                    default: break
                    }
                }
                peer.start(queue: queue)
            }
        } onCancel: {
            peer.cancel()
        }
    }

    // MARK: - Sending

    public func send(_ type: MessageTypeV2, payload: Data) {
        lock.lock()
        guard let connection else { lock.unlock(); return }
        _pendingSends += 1
        lock.unlock()
        let data = MessageEnvelope(type: type, payload: payload).encode()

        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                logger.error("Peer send failed: \(error.localizedDescription, privacy: .public)")
            }
            guard let self else { return }
            self.lock.lock()
            if self.connection === connection { self._pendingSends = max(self._pendingSends - 1, 0) }
            self.lock.unlock()
        })
    }

    // MARK: - Lifecycle

    public func stop() {
        resetTransport()
        setState(.idle)
    }

    private func resetTransport() {
        lock.lock()
        let listener = self.listener
        let browser = self.browser
        let connection = self.connection
        let pending = self.pending
        self.pending = nil
        _pendingSends = 0
        self.listener = nil
        self.browser = nil
        self.connection = nil
        parser = MessageEnvelopeParser()
        _listenerPort = nil
        lock.unlock()

        listener?.cancel()
        browser?.cancel()
        connection?.cancel()
        pending?.cancel()
    }

    // MARK: - Private

    public var approveIncoming: (@MainActor (String) -> Bool)?

    private func discardPending(_ peer: NWConnection) {
        lock.withLock {
            if pending === peer { pending = nil }
        }
        peer.cancel()
    }

    private func accept(_ peer: NWConnection, from source: NWListener) {
        lock.lock()
        guard listener === source, connection == nil, pending == nil else {
            lock.unlock()
            peer.cancel()
            return
        }
        pending = peer
        lock.unlock()

        queue.asyncAfter(deadline: .now() + connectTimeout) { [weak self, weak peer] in
            guard let self, let peer, peer.state != .ready,
                  self.lock.withLock({ self.pending === peer }) else { return }
            self.discardPending(peer)
        }
        peer.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                Task { @MainActor in
                    guard self.lock.withLock({ self.pending === peer }) else { return }
                    let approved = self.approveIncoming?(String(describing: peer.endpoint)) ?? false
                    self.queue.async {
                        guard approved else { self.discardPending(peer); return }
                        _ = self.activate(peer, name: "Mac", sendApproval: true)
                    }
                }
            case .failed, .cancelled:
                self.discardPending(peer)
            default: break
            }
        }
        peer.start(queue: queue)
    }

    private func activate(_ peer: NWConnection, name: String, sendApproval: Bool = false) -> Bool {
        lock.lock()
        guard pending === peer, peer.state == .ready else {
            lock.unlock()
            discardPending(peer)
            return false
        }
        // Enqueue the consent byte before exposing the link to the video encoder.
        if sendApproval {
            peer.send(content: Data([1]), completion: .contentProcessed { error in
                if error != nil { peer.cancel() }
            })
        }
        pending = nil
        connection = peer
        parser = MessageEnvelopeParser()
        _pendingSends = 0
        lock.unlock()
        peer.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .failed(let error): self.finishIncoming(peer, state: .failed(error.localizedDescription))
            case .cancelled: self.finishIncoming(peer, state: .idle)
            default: break
            }
        }
        setState(.connected(peerName: name))
        startReceiving(peer)
        return true
    }

    private func isCurrent(_ peer: NWConnection) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return connection === peer
    }

    private func finishIncoming(_ peer: NWConnection, state: State) {
        lock.lock()
        guard connection === peer else { lock.unlock(); return }
        connection = nil
        _pendingSends = 0
        lock.unlock()
        peer.cancel()
        setState(state)
    }

    private func startReceiving(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.isCurrent(connection) else { return }

            if let data, !data.isEmpty {
                self.lock.lock()
                guard self.connection === connection else { self.lock.unlock(); return }
                self.parser.append(data)
                self.lock.unlock()
                self.drainParser(for: connection)
            }

            if isComplete {
                self.finishIncoming(connection, state: .idle)
                return
            }
            if let error {
                self.finishIncoming(connection, state: .failed(error.localizedDescription))
                return
            }
            self.startReceiving(connection)
        }
    }

    private func drainParser(for peer: NWConnection) {
        while true {
            let result: ParseResult
            lock.lock()
            guard connection === peer else { lock.unlock(); return }
            result = parser.next()
            lock.unlock()

            switch result {
            case .message(let envelope):
                onMessage?(envelope)
            case .needMore:
                return
            case .invalid:
                finishIncoming(peer, state: .failed("无效的数据包"))
                return
            }
        }
    }

    private func setState(_ state: State) {
        onStateChange?(state)
    }

    static func name(of endpoint: NWEndpoint) -> String {
        if case .service(let name, _, _, _) = endpoint {
            return name
        }
        return endpoint.debugDescription
    }
}