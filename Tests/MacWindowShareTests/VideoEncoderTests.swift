import Testing
import Foundation
import CoreMedia
import CoreVideo
@testable import MacWindowShare

private final class EncoderSampleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [VideoEncoder.Sample] = []
    var values: [VideoEncoder.Sample] {
        lock.lock(); defer { lock.unlock() }
        return _values
    }
    func append(_ value: VideoEncoder.Sample) {
        lock.lock(); _values.append(value); lock.unlock()
    }
}

private final class ParameterSetsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: VideoEncoder.ParameterSets?
    var value: VideoEncoder.ParameterSets? {
        lock.lock(); defer { lock.unlock() }
        return _value
    }
    func set(_ value: VideoEncoder.ParameterSets) {
        lock.lock(); _value = value; lock.unlock()
    }
}

@Suite struct VideoEncoderTests {

    @Test func encodesFirstFrameAsKeyframeWithParameterSets() async throws {
        let encoder = VideoEncoder()
        let samples = EncoderSampleBox()
        let params = ParameterSetsBox()
        encoder.onSample = { samples.append($0) }
        encoder.onParameterSets = { params.set($0) }
        try encoder.configure(width: 320, height: 240, fps: 30, bitrate: 2_000_000)

        let buffer = try Self.makeBGRA(width: 320, height: 240)
        encoder.encode(buffer, presentationTime: CMTime(value: 0, timescale: 30))
        encoder.completeFrames()

        let deadline = Date().addingTimeInterval(5)
        while samples.values.isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let first = try #require(samples.values.first, "encoder produced no sample")
        #expect(first.isKeyframe, "first H.264 frame must be a keyframe")
        #expect(first.width == 320)
        #expect(first.height == 240)
        #expect(!first.data.isEmpty)

        let parameterSets = try #require(params.value, "SPS/PPS were never reported")
        #expect(!parameterSets.sps.isEmpty)
        #expect(!parameterSets.pps.isEmpty)

        encoder.invalidate()
    }

    @Test func updateBitrateDoesNotCrashWithoutSession() {
        let encoder = VideoEncoder()
        encoder.updateBitrate(1_000_000) // no session configured — must be a no-op
        #expect(true)
    }

    // MARK: - Helpers

    static func makeBGRA(width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &pixelBuffer)
        #expect(status == kCVReturnSuccess)
        return try #require(pixelBuffer)
    }
}