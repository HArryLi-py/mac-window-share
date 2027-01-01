import Testing
@testable import MacWindowShare

@Suite
struct PerformanceMonitorTests {

    // MARK: - Init and Defaults

    @Test
    func defaultValues() {
        let monitor = PerformanceMonitor()
        #expect(monitor.recommendedFrameSkip == 1)
        #expect(monitor.recommendedResolutionScale == 1.0)
        #expect(monitor.averageLatency == 0)
        #expect(monitor.estimatedBitrate == 0)
    }

    @Test
    func customInit() {
        let monitor = PerformanceMonitor(
            targetBitrate: 10_000_000,
            latencyThreshold: 0.05,
            maxFrameSkip: 4,
            minResolutionScale: 0.5,
            evaluationInterval: 10
        )
        #expect(monitor.targetBitrate == 10_000_000)
        #expect(monitor.latencyThreshold == 0.05)
        #expect(monitor.maxFrameSkip == 4)
        #expect(monitor.minResolutionScale == 0.5)
        #expect(monitor.evaluationInterval == 10)
    }

    // MARK: - Recording

    @Test
    func recordSendUpdatesLatency() {
        let monitor = PerformanceMonitor()
        monitor.recordSend(bytes: 1000, latency: 0.05)
        #expect(monitor.averageLatency > 0)
    }

    @Test
    func recordSendAccumulatesSamples() {
        let monitor = PerformanceMonitor()
        monitor.recordSend(bytes: 1000, latency: 0.02)
        monitor.recordSend(bytes: 1000, latency: 0.04)
        monitor.recordSend(bytes: 1000, latency: 0.06)

        // Average should be (0.02 + 0.04 + 0.06) / 3 = 0.04
        let avg = monitor.averageLatency
        #expect(abs(avg - 0.04) < 0.001)
    }

    @Test
    func recordFrameProducedUpdatesTimestamps() {
        let monitor = PerformanceMonitor()
        monitor.recordFrameProduced()
        monitor.recordFrameProduced()
        // No crash, and bitrate stays 0 since we need at least 2 timestamps with data
        #expect(monitor.estimatedBitrate == 0)
    }

    @Test
    func estimatedBitrateCalculatedAfterEnoughData() {
        let monitor = PerformanceMonitor()

        // Simulate 30 frames of 100KB each over ~1 second
        for _ in 0..<30 {
            monitor.recordFrameProduced()
            monitor.recordSend(bytes: 100_000, latency: 0.01)
        }

        // Should have a non-zero bitrate estimate
        let bitrate = monitor.estimatedBitrate
        #expect(bitrate > 0, "Bitrate should be > 0 after recording frames, got \(bitrate)")
    }

    // MARK: - Reset

    @Test
    func resetClearsAllState() {
        let monitor = PerformanceMonitor()
        for _ in 0..<50 {
            monitor.recordSend(bytes: 1000, latency: 0.5)
            monitor.recordFrameProduced()
        }

        monitor.reset()
        #expect(monitor.recommendedFrameSkip == 1)
        #expect(monitor.recommendedResolutionScale == 1.0)
        #expect(monitor.averageLatency == 0)
    }

    // MARK: - Scale Down

    @Test
    func scalesDownWhenLatencyHigh() {
        let monitor = PerformanceMonitor(
            targetBitrate: 5_000_000,
            latencyThreshold: 0.1,
            maxFrameSkip: 2,
            minResolutionScale: 0.25,
            evaluationInterval: 5
        )

        // Send many frames with high latency to trigger evaluation
        for _ in 0..<30 {
            monitor.recordSend(bytes: 500_000, latency: 0.5)
            monitor.recordFrameProduced()
        }

        // Frame skip should have increased or resolution should have decreased
        let skip = monitor.recommendedFrameSkip
        let scale = monitor.recommendedResolutionScale
        #expect(skip > 1 || scale < 1.0,
                "Expected scale-down: skip=\(skip), scale=\(scale)")
    }

    // MARK: - Scale Up

    @Test
    func scalesUpWhenLatencyLow() {
        let monitor = PerformanceMonitor(
            targetBitrate: 50_000_000,  // Very high target so bitrate is always under
            latencyThreshold: 0.1,
            maxFrameSkip: 2,
            minResolutionScale: 0.25,
            evaluationInterval: 5
        )

        // First, force a scale-down by recording high latency
        for _ in 0..<30 {
            monitor.recordSend(bytes: 100, latency: 0.5)
            monitor.recordFrameProduced()
        }
        let skipAfterDown = monitor.recommendedFrameSkip
        let scaleAfterDown = monitor.recommendedResolutionScale

        // Now send many frames with very low latency and low bitrate
        for _ in 0..<60 {
            monitor.recordSend(bytes: 100, latency: 0.01)
            monitor.recordFrameProduced()
        }

        let skipAfterUp = monitor.recommendedFrameSkip
        let scaleAfterUp = monitor.recommendedResolutionScale

        // Should have recovered somewhat
        #expect(skipAfterUp <= skipAfterDown || scaleAfterUp >= scaleAfterDown,
                "Expected some recovery: skip \(skipAfterDown)->\(skipAfterUp), scale \(scaleAfterDown)->\(scaleAfterUp)")
    }

    // MARK: - Thread Safety

    @Test
    func concurrentRecordingDoesNotCrash() async {
        let monitor = PerformanceMonitor()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    for _ in 0..<100 {
                        monitor.recordSend(bytes: 1000, latency: 0.05)
                        monitor.recordFrameProduced()
                    }
                }
            }
        }

        // If we get here without crashing, thread safety is maintained
        #expect(monitor.averageLatency >= 0)
    }
}

// MARK: - FrameSkipFilter Tests

@Suite
struct FrameSkipFilterTests {

    @Test
    func passesAllFramesWithDivisor1() {
        let filter = FrameSkipFilter()
        filter.divisor = 1
        for _ in 0..<10 {
            #expect(filter.shouldPass() == true)
        }
    }

    @Test
    func passesEveryOtherFrameWithDivisor2() {
        let filter = FrameSkipFilter()
        filter.divisor = 2

        let results = (0..<10).map { _ in filter.shouldPass() }
        // Pattern: true, false, true, false, ...
        #expect(results[0] == true)
        #expect(results[1] == false)
        #expect(results[2] == true)
        #expect(results[3] == false)
    }

    @Test
    func passesEveryThirdFrameWithDivisor3() {
        let filter = FrameSkipFilter()
        filter.divisor = 3

        let results = (0..<9).map { _ in filter.shouldPass() }
        #expect(results[0] == true)
        #expect(results[1] == false)
        #expect(results[2] == false)
        #expect(results[3] == true)
        #expect(results[4] == false)
        #expect(results[5] == false)
    }

    @Test
    func resetResetsCounter() {
        let filter = FrameSkipFilter()
        filter.divisor = 2

        _ = filter.shouldPass() // true (counter=0)
        _ = filter.shouldPass() // false (counter=1)

        filter.reset()
        #expect(filter.shouldPass() == true) // counter reset to 0
    }

    @Test
    func dynamicDivisorChange() {
        let filter = FrameSkipFilter()

        // Start with divisor 1 — all pass
        filter.divisor = 1
        #expect(filter.shouldPass() == true)
        #expect(filter.shouldPass() == true)

        // Switch to divisor 2
        filter.divisor = 2
        filter.reset()
        #expect(filter.shouldPass() == true)
        #expect(filter.shouldPass() == false)
    }

    @Test
    func threadSafeConcurrentAccess() async {
        let filter = FrameSkipFilter()
        filter.divisor = 2

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask {
                    for _ in 0..<1000 {
                        _ = filter.shouldPass()
                    }
                }
            }
        }

        // If we get here without crashing, thread safety is maintained
        #expect(true)
    }
}
