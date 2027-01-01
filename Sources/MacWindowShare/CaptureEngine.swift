import ScreenCaptureKit
import CoreMedia
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "CaptureEngine")

/// Screen capture engine using ScreenCaptureKit's SCStream API.
/// Captures window content as CMSampleBuffer frames for downstream encoding.
///
/// Supports dynamic performance adjustments via a unified configuration method:
/// - `updateCaptureConfig(fps:scale:)` — atomically change both FPS and resolution scale.
/// - `updateFramerate(_:)` — convenience wrapper that preserves current resolution scale.
/// - `updateResolutionScale(_:)` — convenience wrapper that preserves current framerate.
/// - `frameSkipFilter` — skip frames when encoding pipeline backs up.
public final class CaptureEngine: NSObject, @unchecked Sendable {
    // MARK: - Public

    /// Callback invoked on the sample handler queue each time a new frame is captured.
    /// Note: frames may be skipped by the frameSkipFilter; only passing frames trigger this callback.
    public var onFrame: ((CMSampleBuffer) -> Void)?

    /// Callback invoked when the stream stops unexpectedly (e.g., window minimized, closed, or app quit).
    /// The error parameter is nil if the stream stopped without an error.
    public var onStreamStopped: ((Error?) -> Void)?

    /// Filter that controls frame dropping. Set `divisor` to 1 for all frames,
    /// 2 to pass every other frame, etc.
    public let frameSkipFilter = FrameSkipFilter()

    /// The base capture dimensions (full resolution of the target window at 2x Retina).
    /// Used as the reference for resolution scaling.
    public private(set) var baseWidth: Int = 0
    public private(set) var baseHeight: Int = 0

    /// The resolution scale factor currently applied to the capture stream.
    /// Read this to decide whether a new recommendation would be a change.
    public var appliedScale: Double {
        stateLock.withLock { self.currentScale }
    }

    /// The framerate currently applied to the capture stream.
    public var appliedFPS: Int {
        stateLock.withLock { self.currentFPS }
    }

    /// Start capturing the specified window.
    /// - Parameter window: The ShareableWindow to capture.
    /// - Throws: Errors from SCShareableContent or SCStream startCapture.
    public func start(window: ShareableWindow) async throws {
        logger.info("Starting capture for window: \(window.title, privacy: .public) (ID: \(window.windowID))")

        // Obtain current shareable content and build a filter that includes only the target window.
        let content = try await SCShareableContent.current

        // Sanity check: window capture still requires an attached display.
        guard !content.displays.isEmpty else {
            throw CaptureError.noDisplayAvailable
        }

        let filter = Self.makeFilter(for: window.scWindow)

        // Configure the stream for BGRA capture at 30fps.
        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(30))
        config.showsCursor = false

        // Set capture dimensions based on the target window.
        // Use 2x scaling for Retina displays.
        let scale: CGFloat = 2.0
        let width = max(Int(window.frame.width * scale), 1)
        let height = max(Int(window.frame.height * scale), 1)
        config.width = width
        config.height = height

        // Store base dimensions for resolution scaling
        stateLock.withLock {
            self.baseWidth = width
            self.baseHeight = height
            self.contentFilter = filter
            self.currentFPS = 30
            self.currentScale = 1.0
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleHandlerQueue)
        try await stream.startCapture()

        stateLock.withLock { self.stream = stream }

        // Reset frame skip filter for new session
        frameSkipFilter.reset()

        logger.info("Capture started successfully for window: \(window.title, privacy: .public) at \(width)x\(height)")
    }

    /// Stop the current capture session and wait for it to complete.
    public func stop() async {
        let currentStream = stateLock.withLock { () -> SCStream? in
            let s = self.stream
            self.stream = nil
            self.contentFilter = nil
            return s
        }

        guard let stream = currentStream else {
            logger.warning("stop() called but no active stream")
            return
        }

        logger.info("Stopping capture")
        do {
            try await stream.stopCapture()
            logger.info("Capture stopped")
        } catch {
            logger.error("Error stopping capture: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Update both capture framerate and resolution scale atomically.
    /// This is the single source of truth for SCStream configuration updates,
    /// ensuring that changing one parameter does not clobber the other.
    /// - Parameters:
    ///   - fps: Target frames per second (e.g., 15 or 30).
    ///   - scale: Scale factor relative to base resolution (0.25...1.0).
    public func updateCaptureConfig(fps: Int, scale: Double) {
        let (currentStream, baseW, baseH) = stateLock.withLock { (self.stream, self.baseWidth, self.baseHeight) }
        guard let stream = currentStream else {
            logger.warning("updateCaptureConfig called with no active stream")
            return
        }

        let clampedScale = max(0.25, min(1.0, scale))
        let newWidth = max(Int(Double(baseW) * clampedScale), 1)
        let newHeight = max(Int(Double(baseH) * clampedScale), 1)

        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.showsCursor = false
        config.width = newWidth
        config.height = newHeight

        // Store the applied values so subsequent partial updates preserve them
        stateLock.withLock {
            self.currentFPS = fps
            self.currentScale = clampedScale
        }

        stream.updateConfiguration(config) { error in
            if let error = error {
                logger.error("Failed to update capture config (fps=\(fps), scale=\(String(format: "%.2f", clampedScale))): \(error.localizedDescription, privacy: .public)")
            } else {
                logger.info("Capture config updated: \(fps)fps, \(newWidth)x\(newHeight) (scale: \(String(format: "%.2f", clampedScale)))")
            }
        }
    }

    /// Update the capture framerate at runtime without restarting the stream.
    /// Preserves the current resolution scale.
    /// - Parameter fps: Target frames per second (e.g., 15 or 30).
    public func updateFramerate(_ fps: Int) {
        let scale = stateLock.withLock { self.currentScale }
        updateCaptureConfig(fps: fps, scale: scale)
    }

    /// Update the capture resolution at runtime without restarting the stream.
    /// Preserves the current framerate.
    /// - Parameter scale: Scale factor relative to base resolution (0.25...1.0).
    ///   A scale of 1.0 uses the original full-resolution dimensions.
    public func updateResolutionScale(_ scale: Double) {
        let fps = stateLock.withLock { self.currentFPS }
        updateCaptureConfig(fps: fps, scale: scale)
    }

    /// Build the content filter used for capturing the given window.
    ///
    /// Uses `desktopIndependentWindow` so the stream contains only the selected
    /// window. The display-based filter captures the entire display (desktop
    /// background and dock included), which would not match the window-frame
    /// coordinates used for input injection.
    static func makeFilter(for window: SCWindow) -> SCContentFilter {
        SCContentFilter(desktopIndependentWindow: window)
    }

    // MARK: - Errors

    private enum CaptureError: Error, LocalizedError {
        case noDisplayAvailable
        var errorDescription: String? {
            switch self {
            case .noDisplayAvailable:
                return "No display available for screen capture"
            }
        }
    }

    // MARK: - Private

    private let stateLock = UnfairLock()
    private var stream: SCStream?
    private var contentFilter: SCContentFilter?
    private var currentFPS: Int = 30
    private var currentScale: Double = 1.0
    private let sampleHandlerQueue = DispatchQueue(label: "com.macwindowshare.capture.sampleHandler")
}

// MARK: - SCStreamDelegate

extension CaptureEngine: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        logger.error("Stream stopped with error: \(error.localizedDescription, privacy: .public)")
        stateLock.withLock { self.stream = nil }

        // Notify the host that the stream stopped (window minimized, closed, etc.)
        onStreamStopped?(error)
    }
}

// MARK: - SCStreamOutput

extension CaptureEngine: SCStreamOutput {
    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard sampleBuffer.isValid else {
            logger.warning("Received invalid sample buffer")
            return
        }

        switch outputType {
        case .screen:
            // Apply frame skip filter — only pass frames that survive the divisor
            if frameSkipFilter.shouldPass() {
                onFrame?(sampleBuffer)
            }
        case .audio:
            break
        case .microphone:
            break
        @unknown default:
            break
        }
    }
}

// MARK: - UnfairLock

/// A lightweight wrapper around os_unfair_lock, safe for use in async contexts.
private final class UnfairLock: @unchecked Sendable {
    private var _lock = os_unfair_lock_s()

    init() {
        _lock = os_unfair_lock_s()
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        os_unfair_lock_lock(&_lock)
        defer { os_unfair_lock_unlock(&_lock) }
        return try body()
    }
}
