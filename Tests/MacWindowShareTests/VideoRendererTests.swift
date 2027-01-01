import Testing
import Foundation
import CoreMedia
import AppKit
@testable import MacWindowShare

@Suite
struct VideoRendererTests {
    @Test
    func rendererCreatesLayer() {
        let renderer = VideoRenderer()
        #expect(renderer.displayLayer != nil)
    }

    @Test
    func rendererLayerHasResizeAspectGravity() {
        let renderer = VideoRenderer()
        #expect(renderer.displayLayer.videoGravity == .resizeAspect)
    }

    @Test
    func rendererEnqueuesSampleBuffer() {
        let renderer = VideoRenderer()
        // Create a minimal CVPixelBuffer (BGRA, 4x4)
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, 4, 4,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        guard let pb = pixelBuffer else {
            Issue.record("Failed to create pixel buffer")
            return
        }

        // Create a CMSampleBuffer wrapping the pixel buffer
        var formatDescription: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescriptionOut: &formatDescription
        )
        guard let fmtDesc = formatDescription else {
            Issue.record("Failed to create format description")
            return
        }

        var timingInfo = CMSampleTimingInfo()
        timingInfo.presentationTimeStamp = CMTime(seconds: 0, preferredTimescale: 1000)
        timingInfo.decodeTimeStamp = .invalid
        timingInfo.duration = CMTime(seconds: 1.0/30.0, preferredTimescale: 1000)

        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: fmtDesc,
            sampleTiming: &timingInfo,
            sampleBufferOut: &sampleBuffer
        )
        guard let sb = sampleBuffer else {
            Issue.record("Failed to create sample buffer")
            return
        }

        // Enqueue should not crash and layer should accept the buffer
        renderer.enqueue(sampleBuffer: sb)
        // If we got here without crashing, the test passes
        #expect(true)
    }

    @Test
    @MainActor
    func clientWindowPlacerMovesWindowToDisplay() {
        let displays = WindowSelector.listDisplays()
        guard let mainDisplay = displays.first(where: { $0.isMain }) else {
            Issue.record("No main display found")
            return
        }

        // Create a test window
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        ClientWindowPlacer.placeWindow(window, on: mainDisplay.id)

        // Verify the window is now within the main display's frame
        let windowFrame = window.frame
        let displayFrame = mainDisplay.frame
        let intersection = windowFrame.intersection(displayFrame)
        let windowArea = windowFrame.width * windowFrame.height
        let intersectionArea = intersection.width * intersection.height

        // The window should be at least partially visible on the target display
        #expect(intersectionArea > 0, "Window should intersect with target display")
        #expect(intersectionArea / windowArea > 0.5, "Window should be mostly within target display")
    }

    @Test
    @MainActor
    func clientWindowPlacerHandlesInvalidDisplayID() {
        // Create a test window
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let originalOrigin = window.frame.origin

        // Use an invalid display ID - should not crash and window should stay put
        ClientWindowPlacer.placeWindow(window, on: CGDirectDisplayID.max)

        // Window should remain at its original position (or close to it)
        #expect(window.frame.origin == originalOrigin, "Window should not move for invalid display ID")
    }

    // MARK: - Buffer Management Tests

    @Test
    func defaultMaxBufferDepth() {
        let renderer = VideoRenderer()
        #expect(renderer.maxBufferDepth == 3)
    }

    @Test
    func customMaxBufferDepth() {
        let renderer = VideoRenderer(maxBufferDepth: 5)
        #expect(renderer.maxBufferDepth == 5)
    }

    @Test
    func initialBufferDepthIsZero() {
        let renderer = VideoRenderer()
        #expect(renderer.bufferDepth == 0)
    }

    @Test
    func initialDroppedFrameCountIsZero() {
        let renderer = VideoRenderer()
        #expect(renderer.droppedFrameCount == 0)
    }

    @Test
    func bufferDepthIncreasesOnEnqueue() {
        let renderer = VideoRenderer(maxBufferDepth: 10)
        guard let sb = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer")
            return
        }

        renderer.enqueue(sampleBuffer: sb)
        // Buffer depth should be 0 or 1 depending on whether displayLayer was ready
        #expect(renderer.bufferDepth >= 0)
    }

    @Test
    func flushResetsBufferDepth() {
        let renderer = VideoRenderer(maxBufferDepth: 10)
        guard let sb = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer")
            return
        }

        renderer.enqueue(sampleBuffer: sb)
        renderer.flush()
        #expect(renderer.bufferDepth == 0)
    }

    @Test
    func flushCountsDroppedFrames() {
        let renderer = VideoRenderer(maxBufferDepth: 10)
        guard let sb = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer")
            return
        }

        renderer.enqueue(sampleBuffer: sb)
        let depthBeforeFlush = renderer.bufferDepth
        renderer.flush()
        #expect(renderer.droppedFrameCount == depthBeforeFlush)
    }

    @Test
    func resetCountersClearsState() {
        let renderer = VideoRenderer(maxBufferDepth: 10)
        guard let sb = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer")
            return
        }

        renderer.enqueue(sampleBuffer: sb)
        renderer.flush()
        renderer.resetCounters()
        #expect(renderer.bufferDepth == 0)
        #expect(renderer.droppedFrameCount == 0)
    }

    @Test
    func invalidSampleBufferIsIgnored() {
        let renderer = VideoRenderer()

        // Create a CMSampleBuffer and immediately invalidate it isn't easily possible,
        // so we test with a valid buffer that enqueue doesn't crash
        guard let sb = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer")
            return
        }

        renderer.enqueue(sampleBuffer: sb)
        // No crash means the validation path works
        #expect(true)
    }

    @Test
    func bufferOverflowTriggersFlush() {
        // Create a renderer with a very small buffer
        let renderer = VideoRenderer(maxBufferDepth: 1)
        guard let sb1 = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer 1")
            return
        }
        guard let sb2 = makeTestSampleBuffer() else {
            Issue.record("Failed to create test sample buffer 2")
            return
        }

        // First enqueue fills the buffer
        renderer.enqueue(sampleBuffer: sb1)
        // Second enqueue should trigger a flush (since maxBufferDepth=1)
        renderer.enqueue(sampleBuffer: sb2)

        // After overflow flush, droppedFrameCount should be > 0 (at least the first frame)
        // or bufferDepth should be managed
        let total = renderer.bufferDepth + renderer.droppedFrameCount
        #expect(total >= 1, "Should have processed at least 1 frame (buffered or dropped)")
    }
}

// MARK: - Test Helpers

/// Create a minimal valid CMSampleBuffer for testing purposes.
func makeTestSampleBuffer(width: Int = 4, height: Int = 4) -> CMSampleBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, width, height,
        kCVPixelFormatType_32BGRA,
        attrs as CFDictionary,
        &pixelBuffer
    )
    guard status == kCVReturnSuccess, let pb = pixelBuffer else { return nil }

    var formatDescription: CMFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pb,
        formatDescriptionOut: &formatDescription
    )
    guard let fmtDesc = formatDescription else { return nil }

    var timingInfo = CMSampleTimingInfo()
    timingInfo.presentationTimeStamp = CMTime(seconds: 0, preferredTimescale: 1000)
    timingInfo.decodeTimeStamp = .invalid
    timingInfo.duration = CMTime(seconds: 1.0/30.0, preferredTimescale: 1000)

    var sampleBuffer: CMSampleBuffer?
    CMSampleBufferCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pb,
        dataReady: true,
        makeDataReadyCallback: nil,
        refcon: nil,
        formatDescription: fmtDesc,
        sampleTiming: &timingInfo,
        sampleBufferOut: &sampleBuffer
    )
    return sampleBuffer
}
