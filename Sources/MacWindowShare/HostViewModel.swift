import SwiftUI
import CoreMedia
import VideoToolbox
import AppKit
import Shared

private let logger = Logger.shared

// MARK: - FrameSequence

/// Thread-safe sequence number counter for frame headers.
private final class FrameSequence: @unchecked Sendable {
    private var counter: UInt32 = 0
    private let lock = NSLock()

    func next() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        let val = counter
        counter &+= 1
        return val
    }

    func reset() {
        lock.lock()
        counter = 0
        lock.unlock()
    }
}

// MARK: - SizeTracker

/// Thread-safe tracker for the last sent window dimensions.
private final class SizeTracker: @unchecked Sendable {
    private var lastWidth: Int = 0
    private var lastHeight: Int = 0
    private let lock = NSLock()

    /// Returns true if the size changed, and updates the stored dimensions.
    func checkAndUpdate(width: Int, height: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if width != lastWidth || height != lastHeight {
            lastWidth = width
            lastHeight = height
            return true
        }
        return false
    }

    func reset() {
        lock.lock()
        lastWidth = 0
        lastHeight = 0
        lock.unlock()
    }
}

// MARK: - HostViewModel

@MainActor
class HostViewModel: ObservableObject {
    @Published var windows: [ShareableWindow] = []
    @Published var isSharing: Bool = false
    @Published var statusMessage: String = "Idle"
    @Published var hasControl: Bool = true
    @Published var availableDisplays: [DisplayInfo] = []

    private let networkService = HostNetworkService()
    private let captureEngine = CaptureEngine()
    private let frameSequence = FrameSequence()
    private let sizeTracker = SizeTracker()
    private let inputInjector = InputInjector()
    private let pointerCrossing = HostPointerCrossing()
    private let performanceMonitor = PerformanceMonitor()

    /// The window ID currently being shared, used for input injection targeting.
    private var sharedWindowID: CGWindowID?

    /// Observer token for NSApplication.willTerminateNotification.
    private var terminationObserver: NSObjectProtocol?

    // MARK: - Public API

    func loadWindows() async {
        statusMessage = "Loading windows..."
        availableDisplays = WindowSelector.listDisplays()
        windows = await WindowSelector.listWindows()
        statusMessage = "Found \(windows.count) window(s) on \(availableDisplays.count) display(s)"
        logger.info("Loaded \(self.windows.count) windows on \(self.availableDisplays.count) display(s)")
    }

    func startSharing(window: ShareableWindow) async throws {
        logger.info("Starting share session for window: \(window.title, privacy: .public)")
        statusMessage = "Starting network service..."

        // Store the window ID for input injection
        sharedWindowID = window.windowID
        inputInjector.setTarget(windowID: window.windowID)

        try await networkService.start()

        // Capture references for the nonisolated closure context
        let service = networkService
        let seq = frameSequence
        let sizes = sizeTracker
        let windowID = window.windowID
        let crossing = pointerCrossing
        let monitor = performanceMonitor
        let engine = captureEngine

        // Reset performance monitor for new session
        performanceMonitor.reset()

        captureEngine.onFrame = { sampleBuffer in
            Self.processAndSendFrame(
                sampleBuffer,
                service: service,
                seq: seq,
                sizes: sizes,
                windowID: windowID,
                crossing: crossing,
                monitor: monitor,
                engine: engine
            )
        }

        // Handle incoming messages from the client (input events + control messages)
        networkService.onDataReceived = { [weak self] data in
            Task { @MainActor in
                self?.handleClientData(data)
            }
        }

        // A client that connects after capture already started missed the initial
        // `.resize` message (it was dropped with no connection). Reset the size
        // tracker so the next frame re-announces the window dimensions.
        networkService.onClientConnected = { [weak self] in
            Task { @MainActor in
                self?.sizeTracker.reset()
            }
        }

        // Handle unexpected stream stop (window minimized, closed, or capture error)
        captureEngine.onStreamStopped = { [weak self] error in
            Task { @MainActor in
                self?.handleStreamStopped(error: error)
            }
        }

        // Register for app termination to send .bye before quitting
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sendBye()
            }
        }

        statusMessage = "Starting capture..."
        try await captureEngine.start(window: window)

        // Start pointer crossing detection for seamless mouse transition
        if let windowFrame = InputInjector.fetchWindowFrame(for: window.windowID) {
            pointerCrossing.onCrossing = { [weak self] normalizedY in
                Task { @MainActor in
                    self?.handlePointerCrossing(normalizedY: normalizedY)
                }
            }
            pointerCrossing.start(windowFrame: windowFrame)
        }

        isSharing = true
        hasControl = true
        statusMessage = "Sharing: \(window.title)"
        logger.info("Share session started")
    }

    func stopSharing() async {
        logger.info("Stopping share session")

        // Send .bye to client before disconnecting
        sendBye()

        // Remove termination observer
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
            terminationObserver = nil
        }

        captureEngine.onFrame = nil
        captureEngine.onStreamStopped = nil
        await captureEngine.stop()
        pointerCrossing.stop()
        networkService.onDataReceived = nil
        networkService.onClientConnected = nil
        networkService.stop()
        frameSequence.reset()
        sizeTracker.reset()
        performanceMonitor.reset()
        isSharing = false
        hasControl = true
        sharedWindowID = nil
        statusMessage = "Stopped"
        // Ensure cursor is visible after stopping
        CGDisplayShowCursor(CGMainDisplayID())
    }

    // MARK: - Control Switching

    /// Host takes back control from the client.
    /// Sends a `.releaseControl` message to the client and restores local control.
    func takeBackControl() {
        guard isSharing, !hasControl else { return }

        logger.info("Host taking back control from client")

        // Send releaseControl message to client
        var data = Data()
        data.append(MessageType.releaseControl.rawValue)
        networkService.send(data: data)

        hasControl = true
        statusMessage = "In Control"
        logger.info("Host regained control")
    }

    // MARK: - Incoming Client Data Handling

    /// Processes data received from the client: input events and control messages.
    /// Called on the network queue; dispatches to MainActor for state updates.
    private func handleClientData(_ data: Data) {
        guard !data.isEmpty else { return }

        let messageType = data[0]
        let payload = data.dropFirst()

        switch messageType {
        case MessageType.input.rawValue:
            // Only inject input when the client has control (host hasControl == false)
            guard !hasControl else {
                logger.debug("Ignoring client input — host has control")
                return
            }
            if let event = InputEvent.decode(from: Data(payload)) {
                inputInjector.inject(event: event)
            }

        case MessageType.takeControl.rawValue:
            Task { @MainActor in
                self.handleTakeControl()
            }

        case MessageType.mouseExit.rawValue:
            Task { @MainActor in
                self.handleMouseExit(Data(payload))
            }

        default:
            logger.warning("Unknown message type from client: \(messageType)")
        }
    }

    /// Handles a `.takeControl` request from the client.
    @MainActor
    private func handleTakeControl() {
        guard isSharing, hasControl else { return }
        logger.info("Client requesting control takeover")
        hasControl = false
        statusMessage = "Remote Control"
        logger.info("Client took control")
    }

    // MARK: - Pointer Crossing

    /// Called when the mouse crosses the right edge of the shared window.
    /// Sends `.mouseEnter` to the client and transfers control.
    @MainActor
    private func handlePointerCrossing(normalizedY: Double) {
        guard isSharing, hasControl else { return }

        logger.info("Pointer crossed right edge, transferring control to client (Y: \(normalizedY))")

        // Send mouseEnter message to client with the Y position
        let crossingMsg = CrossingMessage(normalizedY: normalizedY)
        var data = Data()
        data.append(MessageType.mouseEnter.rawValue)
        data.append(crossingMsg.encode())
        networkService.send(data: data)

        // Transfer control to the client
        hasControl = false
        statusMessage = "Remote Control (Seamless)"
        logger.info("Control transferred to client via pointer crossing")
    }

    /// Handles a `.mouseExit` message from the client (mouse crossed back to Host).
    @MainActor
    private func handleMouseExit(_ payload: Data) {
        guard isSharing, !hasControl else { return }

        // Decode the Y position
        guard let crossingMsg = CrossingMessage.decode(from: payload) else {
            logger.warning("Failed to decode mouseExit message")
            return
        }

        logger.info("Received mouseExit from client (Y: \(crossingMsg.normalizedY))")

        // Show the cursor on the Host
        CGDisplayShowCursor(CGMainDisplayID())

        // Place the cursor back inside the shared window, well clear of the
        // crossing band — landing exactly on the edge would make the 60 Hz
        // detector hand control straight back to the client.
        if let windowID = sharedWindowID,
           let frame = InputInjector.fetchWindowFrame(for: windowID) {
            let x = frame.maxX - 30
            let y = frame.minY + CGFloat(1.0 - crossingMsg.normalizedY) * frame.height
            CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
        }

        // Regain control
        hasControl = true
        statusMessage = "In Control"
        logger.info("Host regained control via pointer crossing")
    }

    // MARK: - Window Lifecycle

    /// Called when the capture stream stops unexpectedly (window minimized, closed, or error).
    /// Sends `.bye` to the client and cleans up the session.
    @MainActor
    private func handleStreamStopped(error: Error?) {
        guard isSharing else { return }

        if let error = error {
            logger.warning("Capture stream stopped unexpectedly: \(error.localizedDescription, privacy: .public)")
            statusMessage = "Window unavailable: \(error.localizedDescription)"
        } else {
            logger.info("Capture stream stopped")
            statusMessage = "Window unavailable"
        }

        // Send .bye to client so it knows the session ended
        sendBye()

        // Clean up resources without re-sending .bye
        captureEngine.onFrame = nil
        captureEngine.onStreamStopped = nil
        pointerCrossing.stop()
        networkService.onDataReceived = nil
        networkService.onClientConnected = nil
        networkService.stop()
        frameSequence.reset()
        sizeTracker.reset()
        performanceMonitor.reset()
        isSharing = false
        hasControl = true
        sharedWindowID = nil
        CGDisplayShowCursor(CGMainDisplayID())

        // Remove termination observer
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
            terminationObserver = nil
        }

        logger.info("Session cleaned up after stream stop")
    }

    /// Sends a `.bye` message to the connected client.
    @MainActor
    private func sendBye() {
        var data = Data()
        data.append(MessageType.bye.rawValue)
        networkService.send(data: data)
        logger.info("Sent .bye to client")
    }

    // MARK: - Frame Processing (nonisolated — called from capture queue)

    /// Extracts BGRA pixel data from a CMSampleBuffer, builds a FrameHeader,
    /// and sends the packet over the network.
    /// Wire format: [MessageType: 1 byte] [FrameHeader: 20 bytes] [pixel data: N bytes]
    /// If the frame dimensions changed since the last call, a `.resize` message is sent first.
    ///
    /// Performance optimization:
    /// - Records send queue depth into the PerformanceMonitor as congestion signal.
    /// - Applies adaptive frame skip and resolution scaling based on network conditions.
    /// - Resolution scaling is applied both up and down, only when the recommendation changes.
    private static func processAndSendFrame(
        _ sampleBuffer: CMSampleBuffer,
        service: HostNetworkService,
        seq: FrameSequence,
        sizes: SizeTracker,
        windowID: CGWindowID,
        crossing: HostPointerCrossing,
        monitor: PerformanceMonitor,
        engine: CaptureEngine
    ) {
        // Record that a frame was produced (for FPS estimation)
        monitor.recordFrameProduced()

        // Apply adaptive capture parameters from the performance monitor
        let currentSkip = monitor.recommendedFrameSkip
        if engine.frameSkipFilter.divisor != currentSkip {
            engine.frameSkipFilter.divisor = currentSkip
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            logger.warning("Sample buffer has no image buffer")
            return
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            logger.warning("Could not get pixel buffer base address")
            return
        }

        // Refresh the window frame for pointer crossing edge detection
        if let currentFrame = InputInjector.fetchWindowFrame(for: windowID) {
            crossing.updateWindowFrame(currentFrame)
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dataSize = bytesPerRow * height

        // Check if dimensions changed and send resize message if so
        if sizes.checkAndUpdate(width: width, height: height) {
            let resizeMsg = ResizeMessage(width: CGFloat(width), height: CGFloat(height))
            var resizePacket = Data(capacity: 1 + 16)
            resizePacket.append(MessageType.resize.rawValue)
            resizePacket.append(resizeMsg.encode())
            service.send(data: resizePacket)
            logger.info("Sent resize message: \(width)x\(height)")
        }

        // Copy pixel data into a Data buffer
        let frameData = Data(bytes: baseAddress, count: dataSize)

        // Build the frame header
        let sequenceNumber = seq.next()
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestamp: UInt64
        if pts.isValid && pts != .invalid {
            timestamp = UInt64(pts.seconds * 1000) // milliseconds
        } else {
            timestamp = UInt64(Date().timeIntervalSince1970 * 1000)
        }

        let header = FrameHeader(
            sequenceNumber: sequenceNumber,
            timestamp: timestamp,
            width: UInt16(clamping: width),
            height: UInt16(clamping: height),
            dataSize: UInt32(clamping: dataSize)
        )

        // Assemble packet: [messageType][header][frameData]
        var packet = Data(capacity: 1 + 20 + dataSize)
        packet.append(MessageType.frame.rawValue)
        packet.append(header.encode())
        packet.append(frameData)

        // Send the frame. NWConnection.send is fire-and-forget, so true network
        // latency cannot be measured inline. We pass 0.0 for latency and use
        // the send queue depth (pending unconfirmed sends) as the primary
        // congestion signal for the adaptive capture algorithm.
        let packetSize = packet.count
        service.send(data: packet)

        let queueDepth = service.sendQueueDepth
        monitor.recordSend(bytes: packetSize, latency: 0.0, queueDepth: queueDepth)

        // Apply resolution scaling recommendation only when it actually changes,
        // to avoid excessive SCStream.updateConfiguration calls. Both scale-up
        // and scale-down are applied (not just scale-down).
        let scale = monitor.recommendedResolutionScale
        if scale != engine.appliedScale {
            engine.updateResolutionScale(scale)
        }
    }
}

// MARK: - UInt16/UInt32 Clamping Helpers

private extension UInt16 {
    init(clamping value: Int) {
        self = value > Int(UInt16.max) ? UInt16.max : UInt16(value)
    }
}

private extension UInt32 {
    init(clamping value: Int) {
        self = value > Int(UInt32.max) ? UInt32.max : UInt32(value)
    }
}
