import ScreenCaptureKit
import CoreMedia
import AppKit
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "ScreenCaptureEngine")

public enum ScreenCaptureError: Error, LocalizedError {
    case noDisplayAvailable
    case windowUnavailable

    public var errorDescription: String? {
        switch self {
        case .noDisplayAvailable:
            return "No display available for screen capture"
        case .windowUnavailable:
            return "所选窗口已不可用，请重新选择共享窗口。"
        }
    }
}

extension ShareableWindow {
    func matches(_ candidate: SCWindow) -> Bool {
        guard let owner = scWindow.owningApplication else { return false }
        return windowID == candidate.windowID && owner.processID == candidate.owningApplication?.processID
    }
}

/// Captures the primary display or a single window as BGRA `CMSampleBuffer`s.
public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {

    public var onFrame: ((CMSampleBuffer) -> Void)?
    public var onStopped: ((Error?) -> Void)?

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private let lock = NSLock()
    private var stream: SCStream?
    private var running = false
    private var generation: UInt64 = 0
    private var sourcePointSize: CGSize = .zero
    private var backingScale: CGFloat = 2
    private var currentFPS = 30
    private var currentScale = 1.0
    private var showsCursor = true
    private let sampleQueue = DispatchQueue(label: "com.macwindowshare.v2.capture")

    public override init() {
        super.init()
    }

    @MainActor
    public func start(fps: Int, scale: Double, showsCursor: Bool = true,
                      window: ShareableWindow? = nil) async throws {
        // Stop a previous stream if start() is called twice.
        let (previous, request) = takeStream()
        if let previous {
            try? await previous.stopCapture()
        }

        let content = try await SCShareableContent.current
        let source = try Self.resolveSource(window: window, windows: content.windows, displays: content.displays)
        let configuration = Self.makeConfiguration(fps: fps, scale: scale,
                                                   pointSize: source.pointSize,
                                                   backingScale: source.backingScale,
                                                   showsCursor: showsCursor)
        let stream = SCStream(filter: source.filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)

        // A stop or another source selection can supersede either await.
        try Task.checkCancellation()
        try lock.withLock {
            guard generation == request else { throw CancellationError() }
            sourcePointSize = source.pointSize
            backingScale = source.backingScale
            currentFPS = fps
            currentScale = scale
            self.showsCursor = showsCursor
            self.stream = stream
        }
        do {
            try await stream.startCapture()
            try Task.checkCancellation()
            try lock.withLock {
                guard self.stream === stream else { throw CancellationError() }
                running = true
            }
        } catch {
            lock.withLock {
                if self.stream === stream { self.stream = nil }
            }
            try? await stream.stopCapture()
            throw error
        }

        logger.info("Screen capture started at \(configuration.width)x\(configuration.height), \(fps)fps")
    }

    public func update(fps: Int, scale: Double) {
        lock.lock()
        let stream = self.stream
        let pointSize = sourcePointSize
        let scaleFactor = backingScale
        let cursorVisible = showsCursor
        currentFPS = fps
        currentScale = scale
        lock.unlock()

        guard let stream else { return }
        let configuration = Self.makeConfiguration(fps: fps, scale: scale,
                                                   pointSize: pointSize,
                                                   backingScale: scaleFactor,
                                                   showsCursor: cursorVisible)
        stream.updateConfiguration(configuration) { error in
            if let error {
                logger.error("Failed to update capture configuration: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func stop() async {
        guard let stream = takeStream().stream else { return }
        do {
            try await stream.stopCapture()
        } catch {
            logger.error("Error stopping screen capture: \(error.localizedDescription, privacy: .public)")
        }
    }

    struct Source {
        let filter: SCContentFilter
        let pointSize: CGSize
        let backingScale: CGFloat
    }

    @MainActor
    static func resolveSource(window: ShareableWindow?, windows: [SCWindow], displays: [SCDisplay]) throws -> Source {
        if let window {
            // Window IDs can be reused. Resolve against the original process and live frame.
            guard let live = windows.first(where: window.matches), WindowSelector.isShareable(live) else {
                throw ScreenCaptureError.windowUnavailable
            }
            let filter = SCContentFilter(desktopIndependentWindow: live)
            if #available(macOS 14.0, *), filter.pointPixelScale > 0 {
                return Source(filter: filter, pointSize: live.frame.size, backingScale: CGFloat(filter.pointPixelScale))
            }

            // SCDisplay and SCWindow use the same coordinate space, including stacked displays.
            func overlap(_ display: SCDisplay) -> CGFloat {
                let rect = display.frame.intersection(live.frame)
                return rect.width * rect.height
            }
            guard let display = displays.max(by: { overlap($0) < overlap($1) }),
                  overlap(display) > 0, let scale = backingScaleFactor(for: display.displayID) else {
                throw ScreenCaptureError.noDisplayAvailable
            }
            return Source(filter: filter, pointSize: live.frame.size, backingScale: scale)
        }

        guard let display = displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? displays.first else {
            throw ScreenCaptureError.noDisplayAvailable
        }
        return Source(filter: SCContentFilter(display: display, excludingWindows: []),
                      pointSize: CGSize(width: display.width, height: display.height),
                      backingScale: backingScaleFactor(for: display.displayID) ?? NSScreen.main?.backingScaleFactor ?? 2)
    }

    // MARK: - Private

    private func takeStream() -> (stream: SCStream?, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        let current = stream
        stream = nil
        running = false
        generation &+= 1
        return (current, generation)
    }

    @MainActor
    private static func backingScaleFactor(for displayID: CGDirectDisplayID) -> CGFloat? {
        for screen in NSScreen.screens {
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            if id == displayID {
                return screen.backingScaleFactor
            }
        }
        return nil
    }

    static func makeConfiguration(fps: Int, scale: Double,
                                  pointSize: CGSize,
                                  backingScale: CGFloat,
                                  showsCursor: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(fps, 1)))
        configuration.showsCursor = showsCursor
        configuration.width = max(Int((pointSize.width * backingScale * scale).rounded()), 1)
        configuration.height = max(Int((pointSize.height * backingScale * scale).rounded()), 1)
        return configuration
    }
}

// MARK: - SCStreamOutput

extension ScreenCaptureEngine: SCStreamOutput {
    public func stream(_ stream: SCStream,
                       didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                       of outputType: SCStreamOutputType) {
        guard outputType == .screen, sampleBuffer.isValid,
              lock.withLock({ self.stream === stream }) else { return }
        onFrame?(sampleBuffer)
    }
}

// MARK: - SCStreamDelegate

extension ScreenCaptureEngine: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let wasActive = lock.withLock {
            guard self.stream === stream else { return false }
            self.stream = nil
            running = false
            return true
        }
        guard wasActive else { return }
        logger.error("Screen capture stopped: \(error.localizedDescription, privacy: .public)")
        onStopped?(error)
    }
}
