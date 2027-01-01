import Foundation
import Network
import CoreMedia
import CoreVideo
import SwiftUI
import AppKit
import Shared

private let logger = Logger.shared

// MARK: - ClientViewModel

@MainActor
class ClientViewModel: ObservableObject {
    @Published var discoveredHosts: [NWEndpoint] = []
    @Published var isConnected: Bool = false
    @Published var isReconnecting: Bool = false
    @Published var statusMessage: String = "Idle"
    @Published var hasControl: Bool = false
    @Published var remoteWindowSize: CGSize?
    @Published var availableDisplays: [DisplayInfo] = []
    @Published var selectedDisplayID: CGDirectDisplayID?

    private let networkService = ClientNetworkService()
    let videoRenderer = VideoRenderer()
    private let inputCapture = InputCapture()
    private let pointerCrossing = ClientPointerCrossing()

    /// The NSView used for normalizing mouse coordinates during input capture.
    private weak var trackedView: NSView?

    /// Tracks the last presentation timestamp for calculating frame duration.
    private var lastPresentationTimeStamp: CMTime?

    // MARK: - Frame Reassembly Buffer

    /// Accumulates incoming TCP data for frame reassembly.
    /// Wire format: [MessageType: 1 byte] [FrameHeader: 20 bytes] [pixel data: N bytes]
    private var frameBuffer = Data()
    private let frameBufferLock = NSLock()

    // MARK: - Public API

    /// Enumerate available displays for client window placement.
    func loadDisplays() {
        availableDisplays = WindowSelector.listDisplays()
        // Default to the main display if no selection yet
        if selectedDisplayID == nil {
            selectedDisplayID = availableDisplays.first(where: { $0.isMain })?.id ?? availableDisplays.first?.id
        }
        logger.info("Loaded \(self.availableDisplays.count) display(s)")
    }

    /// Move the client window to the selected display.
    /// Call this after the window is on screen (e.g., onAppear or when selection changes).
    func moveWindowToSelectedDisplay(window: NSWindow?) {
        guard let window = window, let displayID = selectedDisplayID else { return }
        ClientWindowPlacer.placeWindowAnimated(window, on: displayID)
    }

    func startBrowsing() async throws {
        statusMessage = "Searching for hosts..."
        logger.info("Starting host discovery")

        networkService.onHostDiscovered = { [weak self] host in
            Task { @MainActor in
                guard let self = self else { return }
                // Refreshing must not append the same host twice.
                guard !self.discoveredHosts.contains(host) else { return }
                self.discoveredHosts.append(host)
                self.statusMessage = "Found \(self.discoveredHosts.count) host(s)"
                logger.info("Discovered host: \(String(describing: host), privacy: .public)")
            }
        }

        try await networkService.startBrowsing()
    }

    func connect(to host: NWEndpoint) async throws {
        statusMessage = "Connecting..."
        isReconnecting = false
        logger.info("Connecting to host: \(String(describing: host), privacy: .public)")

        // Set callbacks BEFORE connecting so no data is missed if the host sends immediately.
        networkService.onDataReceived = { [weak self] data in
            self?.handleData(data)
        }

        networkService.onDisconnected = { [weak self] in
            Task { @MainActor in
                self?.inputCapture.stop()
                self?.pointerCrossing.stop()
                self?.hasControl = false
                self?.videoRenderer.flush()
                self?.lastPresentationTimeStamp = nil
                CGDisplayShowCursor(CGMainDisplayID())
                logger.info("Disconnected from host")
            }
        }

        networkService.onReconnecting = { [weak self] isReconnecting in
            Task { @MainActor in
                guard let self = self else { return }
                self.isReconnecting = isReconnecting
                if isReconnecting {
                    self.isConnected = true
                    self.statusMessage = "Reconnecting..."
                } else {
                    self.isConnected = false
                    self.isReconnecting = false
                    self.statusMessage = "Disconnected"
                }
            }
        }

        try await networkService.connect(to: host)
        isConnected = true
        hasControl = false
        isReconnecting = false
        statusMessage = "Connected"
        videoRenderer.resetCounters()
    }

    /// Begin capturing local input events relative to the given video view.
    /// Call this once the video view is on screen (e.g., onAppear).
    /// Keep a reference to the video view as soon as it exists so a host-initiated
    /// pointer crossing can start input capture before the user has clicked.
    func attachVideoView(_ view: NSView) {
        trackedView = view
    }

    func startInputCapture(view: NSView) {
        guard isConnected else {
            logger.warning("Cannot start input capture: not connected")
            return
        }
        trackedView = view
        inputCapture.start(view: view, networkService: networkService)
    }

    func disconnect() {
        inputCapture.stop()
        pointerCrossing.stop()
        networkService.stop()
        isConnected = false
        isReconnecting = false
        hasControl = false
        remoteWindowSize = nil
        statusMessage = "Disconnected"
        frameBufferLock.lock()
        frameBuffer.removeAll()
        frameBufferLock.unlock()
        videoRenderer.flush()
        lastPresentationTimeStamp = nil
        // Ensure cursor is visible after disconnect
        CGDisplayShowCursor(CGMainDisplayID())
        logger.info("Client disconnected")
    }

    // MARK: - Control Switching

    /// Client requests to take control of the shared window.
    /// Sends a `.takeControl` message to the host and starts capturing input.
    func takeControl(view: NSView) {
        guard isConnected, !hasControl else { return }

        logger.info("Client requesting control takeover")

        // Send takeControl message to host
        var data = Data()
        data.append(MessageType.takeControl.rawValue)
        networkService.send(data: data)

        // Start capturing input and sending to host
        hasControl = true
        trackedView = view
        inputCapture.start(view: view, networkService: networkService)

        // Start pointer crossing detection for seamless return to Host
        pointerCrossing.onCrossing = { [weak self] normalizedY in
            Task { @MainActor in
                self?.handlePointerCrossingBack(normalizedY: normalizedY)
            }
        }
        pointerCrossing.start(view: view)

        statusMessage = "In Control"
        logger.info("Client took control")
    }

    /// Called when the host sends a `.releaseControl` message.
    /// Stops capturing input and returns control to the host.
    @MainActor
    func handleReleaseControl() {
        guard hasControl else { return }
        logger.info("Host requested control release")
        inputCapture.stop()
        pointerCrossing.stop()
        hasControl = false
        statusMessage = "Remote Control"
        // Ensure cursor is visible
        CGDisplayShowCursor(CGMainDisplayID())
        logger.info("Client released control")
    }

    /// Called when the host sends a `.bye` message (host is disconnecting gracefully).
    /// Cleans up the session and shows a "Host disconnected" message.
    @MainActor
    private func handleHostBye() {
        logger.info("Received .bye from host")
        inputCapture.stop()
        pointerCrossing.stop()
        isConnected = false
        isReconnecting = false
        hasControl = false
        remoteWindowSize = nil
        statusMessage = "Host disconnected"
        frameBufferLock.lock()
        frameBuffer.removeAll()
        frameBufferLock.unlock()
        videoRenderer.flush()
        CGDisplayShowCursor(CGMainDisplayID())

        // Stop the network service (the host will close the connection)
        networkService.stop()
        logger.info("Session ended: host sent .bye")
    }

    // MARK: - Pointer Crossing

    /// Handles a `.mouseEnter` message from the Host (mouse crossed from Host to Client).
    @MainActor
    private func handleMouseEnter(_ payload: Data) {
        guard isConnected else { return }

        guard let crossingMsg = CrossingMessage.decode(from: payload) else {
            logger.warning("Failed to decode mouseEnter message")
            return
        }

        logger.info("Received mouseEnter from host (Y: \(crossingMsg.normalizedY))")

        // Gain control
        hasControl = true

        // Start input capture if we have a tracked view
        if let view = trackedView {
            inputCapture.start(view: view, networkService: networkService)

            // Start pointer crossing detection for seamless return to Host
            pointerCrossing.onCrossing = { [weak self] normalizedY in
                Task { @MainActor in
                    self?.handlePointerCrossingBack(normalizedY: normalizedY)
                }
            }
            pointerCrossing.start(view: view)

            // Position the cursor inside the left edge of the video view. Stay clear
            // of the crossing band: landing on it would immediately hand control
            // back to the host.
            let viewBounds = view.bounds
            let cursorX = viewBounds.minX + 30
            let cursorY = viewBounds.minY + CGFloat(1.0 - crossingMsg.normalizedY) * viewBounds.height

            // Convert view coordinates to screen coordinates
            if let window = view.window {
                let windowPoint = view.convert(CGPoint(x: cursorX, y: cursorY), to: nil)
                let screenPoint = window.convertPoint(toScreen: windowPoint)
                CGWarpMouseCursorPosition(screenPoint)
            }
        }

        statusMessage = "In Control (Seamless)"
        logger.info("Client gained control via pointer crossing")
    }

    /// Called when the mouse crosses the left edge of the video view (returning to Host).
    @MainActor
    private func handlePointerCrossingBack(normalizedY: Double) {
        guard isConnected, hasControl else { return }

        logger.info("Pointer crossed left edge, returning control to host (Y: \(normalizedY))")

        // Send mouseExit message to host with the Y position
        let crossingMsg = CrossingMessage(normalizedY: normalizedY)
        var data = Data()
        data.append(MessageType.mouseExit.rawValue)
        data.append(crossingMsg.encode())
        networkService.send(data: data)

        // Stop input capture
        inputCapture.stop()

        // Stop pointer crossing detection
        pointerCrossing.stop()

        // Release control
        hasControl = false
        statusMessage = "Remote Control"
        logger.info("Control returned to host via pointer crossing")
    }

    // MARK: - Data Handling (called on network queue)

    /// Accumulates incoming data and processes complete frames.
    private func handleData(_ data: Data) {
        frameBufferLock.lock()
        frameBuffer.append(data)
        frameBufferLock.unlock()

        processFrames()
    }

    /// Extracts and enqueues complete frames from the buffer.
    /// Also handles control messages (single-byte) and resize messages from the host.
    private func processFrames() {
        frameBufferLock.lock()
        defer { frameBufferLock.unlock() }

        // Minimum frame packet size: 1 (type) + 20 (header) = 21 bytes
        while frameBuffer.count >= 1 {
            // Check message type
            let messageType = frameBuffer[0]

            // Handle control messages (single byte, no payload)
            if messageType == MessageType.releaseControl.rawValue {
                // NOTE: `removeFirst` leaves a non-zero Data.startIndex, which would
                // make the next `frameBuffer[0]` subscript trap. `removeSubrange`
                // re-bases the buffer to start at 0.
                frameBuffer.removeSubrange(0..<1)
                Task { @MainActor in
                    self.handleReleaseControl()
                }
                continue
            }

            // Handle .bye message (host is disconnecting gracefully)
            if messageType == MessageType.bye.rawValue {
                frameBuffer.removeSubrange(0..<1)
                Task { @MainActor in
                    self.handleHostBye()
                }
                continue
            }

            // Handle mouseEnter messages (1 byte type + 8 bytes payload = 9 bytes)
            if messageType == MessageType.mouseEnter.rawValue {
                guard frameBuffer.count >= 9 else {
                    break
                }
                let payload = frameBuffer.subdata(in: 1..<9)
                frameBuffer.removeSubrange(0..<9)
                Task { @MainActor in
                    self.handleMouseEnter(payload)
                }
                continue
            }

            // Handle resize messages (1 byte type + 16 bytes payload = 17 bytes)
            if messageType == MessageType.resize.rawValue {
                guard frameBuffer.count >= 17 else {
                    break
                }
                let payload = frameBuffer.subdata(in: 1..<17)
                frameBuffer.removeSubrange(0..<17)
                if let resizeMsg = ResizeMessage.decode(from: payload) {
                    let newSize = CGSize(width: resizeMsg.width, height: resizeMsg.height)
                    Task { @MainActor in
                        self.remoteWindowSize = newSize
                        logger.info("Received resize message: \(Int(resizeMsg.width))x\(Int(resizeMsg.height))")
                    }
                }
                continue
            }

            guard messageType == MessageType.frame.rawValue else {
                logger.warning("Unknown message type: \(messageType)")
                // Scan forward to find the next valid message type byte,
                // removing all invalid bytes in one O(n) pass instead of
                // calling removeFirst() per byte (O(n^2) for large buffers).
                let validTypes = [MessageType.frame.rawValue, MessageType.resize.rawValue, MessageType.releaseControl.rawValue, MessageType.mouseEnter.rawValue, MessageType.bye.rawValue]
                let skipCount = frameBuffer.firstIndex(where: { validTypes.contains($0) }) ?? frameBuffer.count
                if skipCount > 0 {
                    frameBuffer.removeSubrange(0..<skipCount)
                }
                continue
            }

            // Need at least 21 bytes for a frame message
            guard frameBuffer.count >= 21 else {
                break
            }

            // Parse header (bytes 1-20)
            guard let header = FrameHeader.decode(from: frameBuffer.subdata(in: 1..<21)) else {
                logger.warning("Failed to decode frame header")
                // Skip past this message type byte and scan for the next valid one.
                let validTypes = [MessageType.frame.rawValue, MessageType.resize.rawValue, MessageType.releaseControl.rawValue, MessageType.mouseEnter.rawValue, MessageType.bye.rawValue]
                let skipCount = frameBuffer.dropFirst().firstIndex(where: { validTypes.contains($0) })
                    .map({ $0 }) ?? frameBuffer.count
                if skipCount > 0 {
                    frameBuffer.removeSubrange(0..<skipCount)
                }
                continue
            }

            let totalPacketSize = 1 + 20 + Int(header.dataSize)
            guard frameBuffer.count >= totalPacketSize else {
                // Incomplete frame, wait for more data
                break
            }

            // Extract pixel data
            let pixelData = frameBuffer.subdata(in: 21..<totalPacketSize)
            frameBuffer.removeSubrange(0..<totalPacketSize)

            // Create sample buffer and enqueue on display layer
            if let sampleBuffer = createSampleBuffer(
                pixelData: pixelData,
                width: Int(header.width),
                height: Int(header.height),
                timestamp: header.timestamp
            ) {
                videoRenderer.enqueue(sampleBuffer: sampleBuffer)
            }
        }
    }

    /// Creates a CMSampleBuffer from raw BGRA pixel data.
    private func createSampleBuffer(
        pixelData: Data,
        width: Int,
        height: Int,
        timestamp: UInt64
    ) -> CMSampleBuffer? {
        // Create CVPixelBuffer from raw BGRA data
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            logger.warning("Failed to create pixel buffer: \(status)")
            return nil
        }

        // Lock and copy pixel data into the buffer
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pb) else {
            logger.warning("Failed to get pixel buffer base address")
            return nil
        }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let expectedSize = bytesPerRow * height

        // Copy pixel data (may need to handle row padding)
        if pixelData.count >= expectedSize {
            pixelData.copyBytes(to: baseAddress.assumingMemoryBound(to: UInt8.self), count: expectedSize)
        } else {
            logger.warning("Pixel data size mismatch: got \(pixelData.count), expected \(expectedSize)")
            return nil
        }

        // Create format description
        var formatDescription: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescriptionOut: &formatDescription
        )

        guard let fmtDesc = formatDescription else {
            logger.warning("Failed to create format description")
            return nil
        }

        // Create timing info
        let currentPTS = CMTime(
            seconds: Double(timestamp) / 1000.0,
            preferredTimescale: 1000
        )
        var timingInfo = CMSampleTimingInfo()
        timingInfo.presentationTimeStamp = currentPTS
        timingInfo.decodeTimeStamp = .invalid
        if let lastPTS = lastPresentationTimeStamp {
            timingInfo.duration = CMTimeSubtract(currentPTS, lastPTS)
        } else {
            timingInfo.duration = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 1000) // fallback
        }
        lastPresentationTimeStamp = currentPTS

        // Create sample buffer
        var sampleBuffer: CMSampleBuffer?
        let cmStatus = CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: fmtDesc,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )

        guard cmStatus == noErr, let sb = sampleBuffer else {
            logger.warning("Failed to create sample buffer: \(cmStatus)")
            return nil
        }

        return sb
    }
}
