import Foundation
import Network
import Shared

// MARK: - HostNetworkService

/// Host-side network service that advertises via Bonjour and accepts TCP connections.
/// Uses `NWListener` with service type `_macwindowshare._tcp`.
public final class HostNetworkService: @unchecked Sendable {

    // MARK: - Public Properties

    /// The underlying NWListener, exposed for testing.
    public private(set) var listener: NWListener?

    /// Number of sends that have been dispatched but not yet confirmed by the network stack.
    /// A growing count indicates the network cannot keep up — use as a congestion signal.
    public var sendQueueDepth: Int {
        lock.lock()
        defer { lock.unlock() }
        return _pendingSendCount
    }

    /// Called when data is received from the connected client.
    public var onDataReceived: ((Data) -> Void)?

    /// Called when a client connects.
    public var onClientConnected: (() -> Void)?

    /// Called when the client disconnects.
    public var onClientDisconnected: (() -> Void)?

    // MARK: - Private Properties

    private let lock = NSLock()
    private var currentConnection: NWConnection?
    private var _pendingSendCount: Int = 0
    private let serviceType = "_macwindowshare._tcp"
    private let serviceName = "MacWindowShare"
    private let logger = Logger.shared

    // MARK: - Init

    public init() {}

    // MARK: - Public API

    /// Start advertising and listening for connections.
    public func start() async throws {
        let params = NWParameters.tcp
        params.includePeerToPeer = true

        let listener = try NWListener(using: params)
        self.listener = listener

        // Configure Bonjour service
        listener.service = NWListener.Service(
            name: serviceName,
            type: serviceType,
            domain: nil
        )

        // Set up handler for new connections
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        // Start listening and wait until the listener is ready
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flag = ContinuationFlag()

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if flag.trySet() {
                        continuation.resume()
                    }
                case .failed(let error):
                    if flag.trySet() {
                        continuation.resume(throwing: error)
                    }
                default:
                    break
                }
            }

            listener.start(queue: .global(qos: .userInitiated))
        }

        // Install runtime state handler after startup completes
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                self?.logger.error("Listener failed: \(error)")
            case .cancelled:
                self?.logger.info("Listener cancelled")
            default:
                break
            }
        }

        logger.info("Host started advertising on \(self.serviceType)")
    }

    /// Stop advertising and disconnect all clients.
    public func stop() {
        listener?.cancel()
        listener = nil

        lock.lock()
        let conn = currentConnection
        currentConnection = nil
        lock.unlock()

        conn?.cancel()
        logger.info("Host stopped")
    }

    /// Send data to the connected client.
    public func send(data: Data) {
        lock.lock()
        let conn = currentConnection
        if conn != nil { _pendingSendCount += 1 }
        lock.unlock()

        guard let conn = conn else {
            logger.warning("Send called with no connected client")
            return
        }

        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error = error {
                self?.logger.error("Send error: \(error)")
            }
            if let self = self {
                self.lock.lock()
                self._pendingSendCount -= 1
                self.lock.unlock()
            }
        })
    }

    // MARK: - Private

    private func handleNewConnection(_ connection: NWConnection) {
        lock.lock()
        // Only allow one connection at a time
        if currentConnection != nil {
            lock.unlock()
            logger.warning("Rejecting additional connection (already have one)")
            connection.cancel()
            return
        }
        currentConnection = connection
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.logger.info("Client connected")
                self?.onClientConnected?()
                self?.startReceiving(on: connection)
            case .failed(let error):
                self?.logger.error("Connection failed: \(error)")
                self?.cleanupConnection()
            case .cancelled:
                self?.cleanupConnection()
            default:
                break
            }
        }

        connection.start(queue: .global(qos: .userInitiated))
    }

    private func startReceiving(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data = data, !data.isEmpty {
                self?.onDataReceived?(data)
            }

            if isComplete {
                self?.logger.info("Client connection completed")
                self?.cleanupConnection()
                return
            }

            if let error = error {
                self?.logger.error("Receive error: \(error)")
                self?.cleanupConnection()
                return
            }

            // Continue receiving
            self?.startReceiving(on: connection)
        }
    }

    private func cleanupConnection() {
        lock.lock()
        let conn = currentConnection
        currentConnection = nil
        lock.unlock()
        guard conn != nil else { return }
        conn?.cancel()
        logger.info("Client disconnected")
        onClientDisconnected?()
    }
}
