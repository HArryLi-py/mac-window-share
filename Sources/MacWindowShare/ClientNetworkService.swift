import Foundation
import Network
import Shared

// MARK: - ClientNetworkService

/// Client-side network service that discovers hosts via Bonjour and connects over TCP.
/// Uses `NWBrowser` with service type `_macwindowshare._tcp`.
public final class ClientNetworkService: @unchecked Sendable {

    // MARK: - Public Properties

    /// Called when a host is discovered via Bonjour.
    public var onHostDiscovered: ((NWEndpoint) -> Void)?

    /// Called when data is received from the connected host.
    public var onDataReceived: ((Data) -> Void)?

    /// Called when the connection to the host is established.
    public var onConnected: (() -> Void)?

    /// Called when disconnected from the host.
    public var onDisconnected: (() -> Void)?

    /// Called when reconnection state changes.
    /// - Parameter isReconnecting: true when reconnection starts, false when it ends (success or exhausted).
    public var onReconnecting: ((Bool) -> Void)?

    /// Discovered endpoints (read-only snapshot).
    public var discoveredEndpoints: [NWEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return _discoveredEndpoints
    }

    // MARK: - Private Properties

    private let lock = NSLock()
    private var _discoveredEndpoints: [NWEndpoint] = []
    private var browser: NWBrowser?
    private var currentConnection: NWConnection?
    private let serviceType = "_macwindowshare._tcp"
    private let logger = Logger.shared

    // MARK: - Reconnection State

    private var lastConnectedEndpoint: NWEndpoint?
    private var isReconnecting = false
    private var intentionalDisconnect = false
    private var reconnectingTask: Task<Void, Never>?
    private let reconnectIntervalSeconds: UInt64 = 5
    private let maxReconnectAttempts: Int = 10

    // MARK: - Init

    public init() {}

    // MARK: - Public API

    /// Start browsing for hosts advertising the service.
    public func startBrowsing() async throws {
        // Cancel any previous browser so Refresh does not leave duplicates running.
        browser?.cancel()
        browser = nil

        let params = NWParameters()
        params.includePeerToPeer = true

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: params)
        self.browser = browser

        browser.browseResultsChangedHandler = { [weak self] results, changes in
            guard let self = self else { return }
            let newEndpoints = results.map { $0.endpoint }
            self.lock.lock()
            let oldEndpoints = self._discoveredEndpoints
            self._discoveredEndpoints = newEndpoints
            self.lock.unlock()
            let newlyDiscovered = newEndpoints.filter { !oldEndpoints.contains($0) }
            for endpoint in newlyDiscovered {
                self.onHostDiscovered?(endpoint)
            }
        }

        // Start browsing and wait until the browser is ready
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flag = ContinuationFlag()

            browser.stateUpdateHandler = { state in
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

            browser.start(queue: .global(qos: .userInitiated))
        }

        // Install runtime state handler after startup completes
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                self?.logger.error("Browser failed: \(error)")
            case .cancelled:
                self?.logger.info("Browser cancelled")
            default:
                break
            }
        }

        logger.info("Client started browsing for \(self.serviceType)")
    }

    /// Stop browsing and disconnect from any connected host.
    public func stop() {
        let (task, conn) = clearAllState()

        task?.cancel()

        browser?.cancel()
        browser = nil

        conn?.cancel()
        logger.info("Client stopped")
    }

    /// Connect to a discovered host endpoint.
    public func connect(to endpoint: NWEndpoint, isReconnectAttempt: Bool = false) async throws {
        let oldReconnectTask = prepareConnect(isReconnectAttempt: isReconnectAttempt, endpoint: endpoint)
        oldReconnectTask?.cancel()

        // Cancel existing connection
        let old = swapConnection(nil)
        old?.cancel()

        let params = NWParameters.tcp
        params.includePeerToPeer = true

        let connection = NWConnection(to: endpoint, using: params)
        setConnection(connection)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flag = ContinuationFlag()

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if flag.trySet() {
                        continuation.resume()
                    }
                case .failed(let error):
                    if flag.trySet() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if flag.trySet() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            connection.start(queue: .global(qos: .userInitiated))
        }

        // Install runtime state handler after connection succeeds
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                self?.logger.error("Connection failed: \(error)")
                self?.cleanupConnection()
            case .cancelled:
                self?.cleanupConnection()
            default:
                break
            }
        }

        logger.info("Connected to host")
        onConnected?()
        startReceiving(on: connection)
    }

    /// Send data to the connected host.
    public func send(data: Data) {
        lock.lock()
        let conn = currentConnection
        lock.unlock()

        guard let conn = conn else {
            logger.warning("Send called with no connected host")
            return
        }

        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error = error {
                self?.logger.error("Send error: \(error)")
            }
        })
    }

    // MARK: - Private

    /// Atomically swap the current connection and return the old one.
    private func swapConnection(_ new: NWConnection?) -> NWConnection? {
        lock.lock()
        let old = currentConnection
        currentConnection = new
        lock.unlock()
        return old
    }

    /// Atomically set the current connection.
    private func setConnection(_ connection: NWConnection) {
        lock.lock()
        currentConnection = connection
        lock.unlock()
    }

    /// Prepare state for a new connection attempt. Returns the previous reconnecting task (if any) to be cancelled outside the lock.
    private func prepareConnect(isReconnectAttempt: Bool, endpoint: NWEndpoint) -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        let oldTask: Task<Void, Never>?
        if isReconnectAttempt {
            oldTask = nil
        } else {
            oldTask = reconnectingTask
            reconnectingTask = nil
            isReconnecting = false
        }
        intentionalDisconnect = false
        lastConnectedEndpoint = endpoint
        return oldTask
    }

    /// Atomically clear all reconnection state for stop(). Returns the task and connection to cancel outside the lock.
    private func clearAllState() -> (task: Task<Void, Never>?, conn: NWConnection?) {
        lock.lock()
        defer { lock.unlock() }
        intentionalDisconnect = true
        let task = reconnectingTask
        reconnectingTask = nil
        isReconnecting = false
        let conn = currentConnection
        currentConnection = nil
        _discoveredEndpoints = []
        lastConnectedEndpoint = nil
        return (task, conn)
    }

    /// Atomically transition to reconnecting state. Returns true if reconnection was started (was not already reconnecting).
    private func beginReconnecting() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isReconnecting else { return false }
        isReconnecting = true
        return true
    }

    /// Atomically read the reconnection loop condition.
    private func shouldContinueReconnecting() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isReconnecting && !intentionalDisconnect
    }

    /// Atomically set isReconnecting.
    private func setIsReconnecting(_ value: Bool) {
        lock.lock()
        isReconnecting = value
        lock.unlock()
    }

    /// Atomically snapshot and update reconnection state for cleanupConnection.
    private func snapshotCleanupState() -> (conn: NWConnection?, endpoint: NWEndpoint?, shouldReconnect: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let conn = currentConnection
        currentConnection = nil
        let endpoint = lastConnectedEndpoint
        let shouldReconnect = !intentionalDisconnect && endpoint != nil
        if !shouldReconnect {
            isReconnecting = false
        }
        return (conn, endpoint, shouldReconnect)
    }

    private func startReceiving(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data = data, !data.isEmpty {
                self?.onDataReceived?(data)
            }

            if isComplete {
                self?.logger.info("Host connection completed")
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
        let (conn, endpoint, shouldReconnect) = snapshotCleanupState()
        guard conn != nil else { return }
        conn?.cancel()
        logger.info("Disconnected from host")

        // Notify disconnection
        onDisconnected?()

        // Trigger auto-reconnection on unexpected disconnect
        if shouldReconnect, let endpoint = endpoint {
            startReconnecting(to: endpoint)
        } else {
            // Reconnection not triggered (intentional disconnect or no saved endpoint).
            // Always notify UI so it does not stay stuck showing "Connected" or "Reconnecting...".
            onReconnecting?(false)
        }
    }

    // MARK: - Reconnection

    /// Starts the reconnection loop for the given endpoint.
    private func startReconnecting(to endpoint: NWEndpoint) {
        guard beginReconnecting() else { return }

        logger.info("Starting auto-reconnection to \(String(describing: endpoint), privacy: .public)")
        onReconnecting?(true)

        reconnectingTask = Task { [weak self] in
            await self?.reconnect(to: endpoint)
        }
    }

    /// Retries connection every 5 seconds, up to 10 attempts.
    private func reconnect(to endpoint: NWEndpoint) async {
        for attempt in 1...maxReconnectAttempts {
            guard shouldContinueReconnecting() else { break }

            logger.info("Reconnection attempt \(attempt)/\(self.maxReconnectAttempts)")

            do {
                try await connect(to: endpoint, isReconnectAttempt: true)
                // Success — reconnection callbacks already fired via onConnected
                logger.info("Reconnection succeeded on attempt \(attempt)")
                setIsReconnecting(false)
                onReconnecting?(false)
                return
            } catch {
                logger.error("Reconnection attempt \(attempt) failed: \(error)")
            }

            // Wait before next attempt (unless this was the last one)
            if attempt < maxReconnectAttempts {
                do {
                    try await Task.sleep(nanoseconds: reconnectIntervalSeconds * 1_000_000_000)
                } catch {
                    // Task was cancelled (e.g., stop() called)
                    break
                }
            }
        }

        // Exhausted all retries or cancelled
        setIsReconnecting(false)
        onReconnecting?(false)
        logger.warning("Reconnection exhausted after \(self.maxReconnectAttempts) attempts")
    }
}
