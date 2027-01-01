import Foundation
import AVFoundation
import AppKit
import SwiftUI
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "VideoRenderer")

// MARK: - VideoRenderer

/// Manages an AVSampleBufferDisplayLayer for rendering decoded video frames.
///
/// Buffer management:
/// - Tracks the number of frames enqueued since the last flush.
/// - When the buffer exceeds `maxBufferDepth`, the layer is flushed,
///   dropping all pending (oldest) frames so the display catches up to the latest.
/// - Exposes `bufferDepth` for external monitoring.
///
/// Wrap in VideoRendererRepresentable for SwiftUI integration.
public final class VideoRenderer: @unchecked Sendable {
    /// The display layer that renders video frames.
    public let displayLayer: AVSampleBufferDisplayLayer

    /// Maximum number of frames to buffer before flushing.
    /// When exceeded, all pending frames are dropped to catch up.
    public let maxBufferDepth: Int

    /// Number of frames dropped due to buffer overflow since last reset.
    public var droppedFrameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _droppedFrameCount
    }

    /// Current number of frames in the buffer (approximate).
    public var bufferDepth: Int {
        lock.lock()
        defer { lock.unlock() }
        return _enqueuedCount
    }

    // MARK: - Private State

    private let lock = NSLock()
    private var _enqueuedCount: Int = 0
    private var _droppedFrameCount: Int = 0

    // MARK: - Init

    public init(maxBufferDepth: Int = 3) {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        self.displayLayer = layer
        self.maxBufferDepth = maxBufferDepth
        logger.info("VideoRenderer initialized (maxBufferDepth: \(maxBufferDepth))")
    }

    /// Enqueue a CMSampleBuffer for display.
    ///
    /// If the buffer is full (enqueued count >= maxBufferDepth), the display layer
    /// is flushed first, dropping all pending frames. This prevents accumulation
    /// when the client cannot decode fast enough.
    ///
    /// The lock is held for the entire method to prevent TOCTOU races between
    /// the buffer-full check, the readyForMoreMediaData check, and the enqueue.
    ///
    /// - Parameter sampleBuffer: A valid CMSampleBuffer containing video frame data.
    public func enqueue(sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid else {
            logger.warning("Attempted to enqueue invalid sample buffer")
            return
        }

        lock.lock()
        defer { lock.unlock() }

        // If buffer is full, flush to drop oldest frames
        if _enqueuedCount >= maxBufferDepth {
            displayLayer.flush()
            _droppedFrameCount += _enqueuedCount
            _enqueuedCount = 0
            logger.warning("Buffer full — flushed to catch up")
        }

        // Check if the display layer is ready; if not, skip this frame
        if !displayLayer.isReadyForMoreMediaData {
            _droppedFrameCount += 1
            logger.debug("Display layer not ready — dropping frame")
            return
        }

        displayLayer.enqueue(sampleBuffer)
        _enqueuedCount += 1
    }

    /// Flush any pending frames from the display layer queue.
    public func flush() {
        displayLayer.flush()
        lock.lock()
        _droppedFrameCount += _enqueuedCount
        _enqueuedCount = 0
        lock.unlock()
    }

    /// Reset the dropped frame counter (call at session start).
    public func resetCounters() {
        lock.lock()
        _droppedFrameCount = 0
        _enqueuedCount = 0
        lock.unlock()
    }
}

// MARK: - VideoRendererView

/// NSView subclass that hosts the AVSampleBufferDisplayLayer.
public final class VideoRendererView: NSView {
    private let renderer: VideoRenderer

    public init(renderer: VideoRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layer = renderer.displayLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layout() {
        super.layout()
        renderer.displayLayer.frame = bounds
    }
}

// MARK: - ClientWindowSizer

/// Converts the remote frame size (pixels) into a client window size (points).
public enum ClientWindowSizer {
    /// The host captures at 2× on Retina, so the `.resize` message carries pixel
    /// dimensions. Using them directly as points would make the client window
    /// twice as large as the shared window.
    public static func pointSize(forPixelSize size: CGSize, backingScale: CGFloat) -> CGSize {
        let scale = backingScale > 0 ? backingScale : 1
        return CGSize(width: (size.width / scale).rounded(),
                      height: (size.height / scale).rounded())
    }
}

// MARK: - ClientWindowPlacer

/// Utility for placing the client window on a user-selected display.
public enum ClientWindowPlacer {
    /// Find the NSScreen corresponding to a given CGDirectDisplayID.
    private static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            let screenDisplayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            return screenDisplayID == displayID
        }
    }

    /// Move the given window to the center of the specified display.
    /// If the display is not found, the window is left unchanged.
    /// - Parameters:
    ///   - window: The NSWindow to reposition.
    ///   - displayID: The CGDirectDisplayID of the target display.
    public static func placeWindow(_ window: NSWindow, on displayID: CGDirectDisplayID) {
        guard let screen = screen(for: displayID) else {
            logger.warning("Could not find screen with displayID \(displayID)")
            return
        }

        let screenFrame = screen.visibleFrame
        let windowFrame = window.frame

        // Center the window on the target display's visible frame
        let x = screenFrame.midX - windowFrame.width / 2
        let y = screenFrame.midY - windowFrame.height / 2

        let newOrigin = NSPoint(x: x, y: y)
        window.setFrameOrigin(newOrigin)
        logger.info("Placed window on display \(displayID) at origin (\(newOrigin.x), \(newOrigin.y))")
    }

    /// Move the given window to the center of the specified display, animated.
    public static func placeWindowAnimated(_ window: NSWindow, on displayID: CGDirectDisplayID) {
        guard let screen = screen(for: displayID) else {
            logger.warning("Could not find screen with displayID \(displayID) for animated placement")
            return
        }

        let screenFrame = screen.visibleFrame
        let windowFrame = window.frame

        let x = screenFrame.midX - windowFrame.width / 2
        let y = screenFrame.midY - windowFrame.height / 2

        let newFrame = NSRect(origin: NSPoint(x: x, y: y), size: windowFrame.size)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            window.animator().setFrame(newFrame, display: true)
        }
    }
}

// MARK: - VideoRendererRepresentable

/// SwiftUI wrapper for VideoRendererView.
public struct VideoRendererRepresentable: NSViewRepresentable {
    let renderer: VideoRenderer

    public init(renderer: VideoRenderer) {
        self.renderer = renderer
    }

    public func makeNSView(context: Context) -> VideoRendererView {
        VideoRendererView(renderer: renderer)
    }

    public func updateNSView(_ nsView: VideoRendererView, context: Context) {
        // Layer frame is managed by VideoRendererView.layout()
    }
}
