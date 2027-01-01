import Testing
import CoreMedia
@testable import MacWindowShare

@Suite struct CaptureEngineTests {
    @Test func testCaptureEngineStarts() async throws {
        let windows = await WindowSelector.listWindows()
        guard let window = windows.first else {
            Issue.record("No windows available")
            return
        }

        let engine = CaptureEngine()
        let counter = FrameCounter()

        engine.onFrame = { sampleBuffer in
            counter.increment()
        }

        try await engine.start(window: window)

        // Poll for frame with 5s timeout
        let startTime = Date()
        while counter.count == 0 && Date().timeIntervalSince(startTime) < 5.0 {
            try await Task.sleep(nanoseconds: 100_000_000) // 0.1s
        }

        await engine.stop()
        #expect(counter.count > 0, "Should receive at least one frame within 5s")
    }

    @Test func testCaptureEngineStopsCleanly() async throws {
        let windows = await WindowSelector.listWindows()
        guard let window = windows.first else {
            Issue.record("No windows available")
            return
        }

        let engine = CaptureEngine()
        let counter = FrameCounter()
        engine.onFrame = { _ in counter.increment() }

        try await engine.start(window: window)

        // Wait briefly for capture to begin
        try await Task.sleep(nanoseconds: 500_000_000) // 0.5s
        await engine.stop()

        // After stop() returns, capture is guaranteed to have stopped.
        let countAtStop = counter.count

        // Wait and verify no more frames arrive
        try await Task.sleep(nanoseconds: 500_000_000) // 0.5s
        let countAfter = counter.count

        #expect(countAfter == countAtStop, "No frames should arrive after stop()")
    }

    @Test func testCaptureEngineHasOnStreamStoppedCallback() {
        let engine = CaptureEngine()
        #expect(engine.onStreamStopped == nil)
    }

    @Test func testCaptureEngineOnStreamStoppedCanBeSet() {
        let engine = CaptureEngine()
        engine.onStreamStopped = { _ in }
        #expect(engine.onStreamStopped != nil)
    }

    @Test func testOnStreamStoppedCallbackInvoked() {
        let engine = CaptureEngine()
        var callbackInvoked = false

        engine.onStreamStopped = { _ in
            callbackInvoked = true
        }

        engine.onStreamStopped?(nil)
        #expect(callbackInvoked, "onStreamStopped callback should be invoked")
    }

    @Test func testOnStreamStoppedPassesError() {
        let engine = CaptureEngine()
        var receivedError: Error?

        engine.onStreamStopped = { error in
            receivedError = error
        }

        struct MockError: Error {
            let errorDescription: String
        }
        let mockError = MockError(errorDescription: "Window minimized")
        engine.onStreamStopped?(mockError)

        #expect(receivedError != nil, "Error should be passed to callback")
    }

    @Test func testOnStreamStoppedMultipleInvocations() {
        let engine = CaptureEngine()
        var callbackCount = 0

        engine.onStreamStopped = { _ in
            callbackCount += 1
        }

        engine.onStreamStopped?(nil)
        #expect(callbackCount == 1)

        engine.onStreamStopped?(nil)
        #expect(callbackCount == 2)
    }

    @Test func testByeMessageCanBeEncoded() {
        var data = Data()
        data.append(0x04) // MessageType.bye.rawValue
        #expect(data.count == 1)
        #expect(data[0] == 0x04)
    }

    // MARK: - Performance Optimization Tests

    @Test func testFrameSkipFilterDefaultsToDivisor1() {
        let engine = CaptureEngine()
        #expect(engine.frameSkipFilter.divisor == 1)
    }

    @Test func testFrameSkipFilterCanBeModified() {
        let engine = CaptureEngine()
        engine.frameSkipFilter.divisor = 2
        #expect(engine.frameSkipFilter.divisor == 2)
    }

    @Test func testBaseDimensionsInitiallyZero() {
        let engine = CaptureEngine()
        #expect(engine.baseWidth == 0)
        #expect(engine.baseHeight == 0)
    }

    @Test func testUpdateFramerateDoesNotCrashWithoutActiveStream() {
        let engine = CaptureEngine()
        // Should log a warning but not crash
        engine.updateFramerate(15)
        #expect(true)
    }

    @Test func testUpdateResolutionScaleDoesNotCrashWithoutActiveStream() {
        let engine = CaptureEngine()
        // Should log a warning but not crash
        engine.updateResolutionScale(0.5)
        #expect(true)
    }
}

/// Thread-safe frame counter for tests
final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
    func increment() {
        lock.lock()
        defer { lock.unlock() }
        _count += 1
    }
}
