import Foundation
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "PerformanceMonitor")

// MARK: - PerformanceMonitor

/// Monitors network throughput and encoding pipeline health to make real-time
/// adjustments to capture parameters (resolution scale, frame skip divisor).
///
/// Usage:
/// - Call `recordSend(bytes:latency:)` after each frame send completes.
/// - Call `recordFrameProduced()` each time the capture engine produces a frame.
/// - Read `recommendedFrameSkip` and `recommendedResolutionScale` to apply changes.
public final class PerformanceMonitor: @unchecked Sendable {

    // MARK: - Configuration

    /// Target bitrate in bits per second. Default: 5 Mbps.
    public let targetBitrate: Double

    /// Latency threshold in seconds above which we scale down. Default: 100ms.
    public let latencyThreshold: Double

    /// Maximum frame skip divisor. 1 = no skip, 2 = skip every other, etc.
    public let maxFrameSkip: Int

    /// Minimum resolution scale factor. Must be > 0.
    public let minResolutionScale: Double

    /// How often (in samples) to re-evaluate adjustments.
    public let evaluationInterval: Int

    // MARK: - State

    private let lock = NSLock()

    /// Rolling window of recent send latencies (seconds).
    private var latencySamples: [Double] = []

    /// Rolling window of recent frame sizes (bytes).
    private var frameSizes: [Int] = []

    /// Rolling window of recent send queue depths (pending unconfirmed sends).
    private var queueDepthSamples: [Int] = []

    /// Timestamps of recently produced frames (for FPS calculation).
    private var frameTimestamps: [Date] = []

    /// Current recommended frame skip divisor (1 = all frames).
    private var _recommendedFrameSkip: Int = 1

    /// Current recommended resolution scale (1.0 = full, 0.5 = half).
    private var _recommendedResolutionScale: Double = 1.0

    /// Number of sends since last evaluation.
    private var samplesSinceEvaluation: Int = 0

    // MARK: - Public Read-Only Properties

    /// The current recommended frame skip divisor.
    /// 1 = send all frames, 2 = send every other frame, etc.
    public var recommendedFrameSkip: Int {
        lock.lock()
        defer { lock.unlock() }
        return _recommendedFrameSkip
    }

    /// The current recommended resolution scale factor (0.25...1.0).
    public var recommendedResolutionScale: Double {
        lock.lock()
        defer { lock.unlock() }
        return _recommendedResolutionScale
    }

    /// Average send latency over the recent window, in seconds.
    public var averageLatency: Double {
        lock.lock()
        defer { lock.unlock() }
        guard !latencySamples.isEmpty else { return 0 }
        return latencySamples.reduce(0, +) / Double(latencySamples.count)
    }

    /// Estimated current bitrate in bits per second.
    public var estimatedBitrate: Double {
        lock.lock()
        defer { lock.unlock() }
        guard frameTimestamps.count >= 2, frameSizes.count >= 2 else { return 0 }

        let recentFrames = min(frameTimestamps.count, frameSizes.count, 30)
        let startTime = frameTimestamps[frameTimestamps.count - recentFrames]
        let endTime = frameTimestamps[frameTimestamps.count - 1]
        let duration = endTime.timeIntervalSince(startTime)
        guard duration > 0 else { return 0 }

        let totalBytes = frameSizes.suffix(recentFrames).reduce(0, +)
        let totalBits = Double(totalBytes) * 8.0
        return totalBits / duration
    }

    // MARK: - Init

    public init(
        targetBitrate: Double = 5_000_000,
        latencyThreshold: Double = 0.1,
        maxFrameSkip: Int = 2,
        minResolutionScale: Double = 0.25,
        evaluationInterval: Int = 30
    ) {
        self.targetBitrate = targetBitrate
        self.latencyThreshold = latencyThreshold
        self.maxFrameSkip = maxFrameSkip
        self.minResolutionScale = minResolutionScale
        self.evaluationInterval = evaluationInterval
    }

    // MARK: - Recording

    /// Record a completed send with its metrics.
    /// - Parameters:
    ///   - bytes: Number of bytes sent (used for bitrate estimation).
    ///   - latency: Time from send initiation to completion, in seconds.
    ///     Pass 0.0 when true latency is not measurable (fire-and-forget sends);
    ///     the monitor will fall back to queue depth as the congestion signal.
    ///   - queueDepth: Number of sends pending network confirmation at the time
    ///     of this send. A growing depth indicates the network cannot keep up.
    public func recordSend(bytes: Int, latency: Double, queueDepth: Int = 0) {
        lock.lock()
        defer { lock.unlock() }

        latencySamples.append(latency)
        frameSizes.append(bytes)
        queueDepthSamples.append(queueDepth)

        // Keep rolling windows bounded
        if latencySamples.count > 120 {
            latencySamples.removeFirst(latencySamples.count - 120)
        }
        if frameSizes.count > 120 {
            frameSizes.removeFirst(frameSizes.count - 120)
        }
        if queueDepthSamples.count > 120 {
            queueDepthSamples.removeFirst(queueDepthSamples.count - 120)
        }

        samplesSinceEvaluation += 1
        if samplesSinceEvaluation >= evaluationInterval {
            evaluate()
            samplesSinceEvaluation = 0
        }
    }

    /// Record that a frame was produced by the capture engine.
    public func recordFrameProduced() {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        frameTimestamps.append(now)

        // Keep bounded
        if frameTimestamps.count > 120 {
            frameTimestamps.removeFirst(frameTimestamps.count - 120)
        }
    }

    /// Reset all metrics (call when a new session starts).
    public func reset() {
        lock.lock()
        defer { lock.unlock() }

        latencySamples.removeAll()
        frameSizes.removeAll()
        queueDepthSamples.removeAll()
        frameTimestamps.removeAll()
        _recommendedFrameSkip = 1
        _recommendedResolutionScale = 1.0
        samplesSinceEvaluation = 0
        logger.info("PerformanceMonitor reset")
    }

    // MARK: - Evaluation (must be called under lock)

    /// Evaluate current conditions and adjust capture parameters.
    /// Uses send queue depth as the primary congestion signal (since NWConnection's
    /// fire-and-forget send does not provide true latency). Falls back to latency
    /// when available (e.g., from measured or estimated sources).
    private func evaluate() {
        guard !frameSizes.isEmpty else { return }

        let avgLatency = latencySamples.isEmpty ? 0 :
            latencySamples.reduce(0, +) / Double(latencySamples.count)

        // Compute average queue depth over recent samples
        let avgQueueDepth: Double
        if !queueDepthSamples.isEmpty {
            avgQueueDepth = Double(queueDepthSamples.reduce(0, +)) / Double(queueDepthSamples.count)
        } else {
            avgQueueDepth = 0
        }

        // Calculate estimated bitrate
        var currentBitrate: Double = 0
        if frameTimestamps.count >= 2 {
            let recentCount = min(frameTimestamps.count, frameSizes.count, 30)
            if recentCount >= 2 {
                let start = frameTimestamps[frameTimestamps.count - recentCount]
                let end = frameTimestamps[frameTimestamps.count - 1]
                let duration = end.timeIntervalSince(start)
                if duration > 0 {
                    let totalBytes = frameSizes.suffix(recentCount).reduce(0, +)
                    currentBitrate = Double(totalBytes) * 8.0 / duration
                }
            }
        }

        let oldSkip = _recommendedFrameSkip
        let oldScale = _recommendedResolutionScale

        // Decision logic:
        // Congestion signals (any one triggers scale-down):
        //   1. Average send queue depth > 3 — network cannot keep up with production rate
        //   2. Average latency > threshold — fallback for when latency is measurable
        // Headroom signal (both must be true for scale-up):
        //   1. Queue depth is low (< 2) and latency is low (< threshold * 0.5)
        //   2. Bitrate is under target * 0.7

        let isCongested = avgQueueDepth > 3.0 || avgLatency > latencyThreshold
        let hasHeadroom = avgQueueDepth < 2.0
            && avgLatency < latencyThreshold * 0.5
            && currentBitrate < targetBitrate * 0.7

        if isCongested {
            // Network is congested — scale down
            if _recommendedFrameSkip < maxFrameSkip {
                _recommendedFrameSkip = min(_recommendedFrameSkip + 1, maxFrameSkip)
            } else if _recommendedResolutionScale > minResolutionScale {
                _recommendedResolutionScale = max(_recommendedResolutionScale * 0.75, minResolutionScale)
            }
            let skip = _recommendedFrameSkip
            let scale = _recommendedResolutionScale
            logger.info("Scale DOWN: avgQueueDepth=\(String(format: "%.1f", avgQueueDepth)), avgLatency=\(String(format: "%.3f", avgLatency))s, skip=\(skip), scale=\(String(format: "%.2f", scale))")
        } else if hasHeadroom {
            // Network has headroom — scale up
            if _recommendedResolutionScale < 1.0 {
                _recommendedResolutionScale = min(_recommendedResolutionScale * 1.25, 1.0)
            } else if _recommendedFrameSkip > 1 {
                _recommendedFrameSkip = max(_recommendedFrameSkip - 1, 1)
            }
            let skip = _recommendedFrameSkip
            let scale = _recommendedResolutionScale
            logger.info("Scale UP: avgQueueDepth=\(String(format: "%.1f", avgQueueDepth)), avgLatency=\(String(format: "%.3f", avgLatency))s, skip=\(skip), scale=\(String(format: "%.2f", scale))")
        }

        let newSkip = _recommendedFrameSkip
        let newScale = _recommendedResolutionScale
        if oldSkip != newSkip || oldScale != newScale {
            logger.info("Performance adjustment: frameSkip \(oldSkip) -> \(newSkip), resolutionScale \(String(format: "%.2f", oldScale)) -> \(String(format: "%.2f", newScale))")
        }
    }
}

// MARK: - FrameSkipFilter

/// A lightweight filter that drops frames based on a divisor.
/// Divisor 1 = pass all, 2 = pass every other, 3 = pass every third, etc.
public final class FrameSkipFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var counter: Int = 0

    /// The current skip divisor. 1 = no skipping.
    /// Thread-safe: reads and writes are serialized via the internal lock,
    /// which is the same lock used by `shouldPass()`.
    public var divisor: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _divisor
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _divisor = newValue
        }
    }

    private var _divisor: Int = 1

    /// Returns true if the current frame should be passed through.
    public func shouldPass() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = counter
        counter += 1
        if _divisor <= 1 { return true }
        return current % _divisor == 0
    }

    /// Reset the internal counter.
    public func reset() {
        lock.lock()
        counter = 0
        lock.unlock()
    }
}
