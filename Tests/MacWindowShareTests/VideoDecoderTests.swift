import Testing
import Foundation
import CoreMedia
import CoreVideo
@testable import MacWindowShare

private final class EncodedSampleBox: @unchecked Sendable {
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

private final class EncoderParametersBox: @unchecked Sendable {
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

private final class DecodedFrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [CVPixelBuffer] = []
    var values: [CVPixelBuffer] {
        lock.lock(); defer { lock.unlock() }
        return _values
    }
    func append(_ value: CVPixelBuffer) {
        lock.lock(); _values.append(value); lock.unlock()
    }
}

@Suite struct VideoDecoderTests {

    @Test func decodesEncodedFramesAtSameSize() async throws {
        let encoder = VideoEncoder()
        let encoded = EncodedSampleBox()
        let parameters = EncoderParametersBox()
        encoder.onSample = { encoded.append($0) }
        encoder.onParameterSets = { parameters.set($0) }
        try encoder.configure(width: 320, height: 240, fps: 30, bitrate: 2_000_000)

        encoder.encode(try VideoEncoderTests.makeBGRA(width: 320, height: 240),
                       presentationTime: .zero)
        encoder.completeFrames()

        let sampleDeadline = Date().addingTimeInterval(5)
        while (encoded.values.isEmpty || parameters.value == nil) && Date() < sampleDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let sample = try #require(encoded.values.first, "encoder produced no sample")
        let parameterSets = try #require(parameters.value, "encoder produced no parameter sets")
        encoder.invalidate()

        let decoder = VideoDecoder()
        let frames = DecodedFrameBox()
        decoder.onFrame = { pixelBuffer, _ in frames.append(pixelBuffer) }
        try decoder.configure(sps: parameterSets.sps, pps: parameterSets.pps)
        decoder.decode(sample.data, ptsMicros: sample.ptsMicros, isKeyframe: sample.isKeyframe)

        let frameDeadline = Date().addingTimeInterval(5)
        while frames.values.isEmpty && Date() < frameDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let frame = try #require(frames.values.first, "decoder produced no frame")
        #expect(CVPixelBufferGetWidth(frame) == 320)
        #expect(CVPixelBufferGetHeight(frame) == 240)
        decoder.invalidate()
    }

    @Test func decodeBeforeConfigureIsIgnored() {
        let decoder = VideoDecoder()
        decoder.decode(Data([0, 0, 0, 1, 0x67]), ptsMicros: 0, isKeyframe: true)
        decoder.invalidate()
        #expect(true)
    }

    @Test func corruptSampleDoesNotCrash() {
        let decoder = VideoDecoder()
        // Unconfigured decoder must ignore garbage rather than trap.
        decoder.decode(Data([0x00, 0x00, 0x00, 0x01, 0xFF]), ptsMicros: 0, isKeyframe: true)
        #expect(true)
    }
}