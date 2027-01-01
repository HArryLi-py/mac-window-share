import Testing
import Foundation
import CoreMedia
@testable import MacWindowShare

@Suite struct ScreenCaptureEngineTests {

    @Test func capturesPrimaryDisplayFrames() async throws {
        let engine = ScreenCaptureEngine()
        let counter = FrameCounter()
        engine.onFrame = { _ in counter.increment() }

        try await engine.start(fps: 30, scale: 1.0)
        let deadline = Date().addingTimeInterval(5)
        while counter.count == 0 && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await engine.stop()

        #expect(counter.count > 0, "should capture at least one frame from the primary display")
    }

    @Test func stopHaltsFrames() async throws {
        let engine = ScreenCaptureEngine()
        let counter = FrameCounter()
        engine.onFrame = { _ in counter.increment() }

        try await engine.start(fps: 30, scale: 1.0)
        try await Task.sleep(nanoseconds: 500_000_000)
        await engine.stop()
        let countAtStop = counter.count

        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(counter.count == countAtStop, "no frames should arrive after stop()")
    }

    @Test func isRunningReflectsLifecycle() async throws {
        let engine = ScreenCaptureEngine()
        #expect(!engine.isRunning)
        try await engine.start(fps: 15, scale: 0.5)
        #expect(engine.isRunning)
        await engine.stop()
        #expect(!engine.isRunning)
    }
}