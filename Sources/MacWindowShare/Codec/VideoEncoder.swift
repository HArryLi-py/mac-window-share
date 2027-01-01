import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "VideoEncoder")

public enum VideoEncoderError: Error, LocalizedError {
    case sessionCreationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "Could not create the H.264 encoder (status \(status))"
        }
    }
}

/// Low-latency H.264 encoder built on VideoToolbox.
public final class VideoEncoder {

    public struct Sample {
        public let data: Data
        public let isKeyframe: Bool
        public let ptsMicros: UInt64
        public let width: Int
        public let height: Int
    }

    public struct ParameterSets: Equatable {
        public let sps: Data
        public let pps: Data
    }

    public var onSample: ((Sample) -> Void)?
    public var onParameterSets: ((ParameterSets) -> Void)?

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var width = 0
    private var height = 0
    private var lastParameterSets: ParameterSets?
    private var forceNextKeyframe = false

    public init() {}

    public func configure(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        invalidate()

        var created: VTCompressionSession?
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            throw VideoEncoderError.sessionCreationFailed(status)
        }

        Self.set(created, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        Self.set(created, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        Self.set(created, kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: 60))
        Self.set(created, kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
        Self.set(created, kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps))
        Self.set(created, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)

        VTCompressionSessionPrepareToEncodeFrames(created)

        lock.lock()
        session = created
        self.width = width
        self.height = height
        lastParameterSets = nil
        lock.unlock()
    }

    public func encode(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        lock.lock()
        let session = self.session
        let forceKeyframe = forceNextKeyframe
        if forceKeyframe { forceNextKeyframe = false }
        lock.unlock()
        guard let session else { return }

        let frameProperties: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil

        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: .invalid,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer else { return }
            self?.handleEncoded(sampleBuffer)
        }
        if status != noErr {
            logger.error("H.264 encode failed: \(status)")
        }
    }

    public func completeFrames() {
        lock.lock()
        let session = self.session
        lock.unlock()
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    public func requestKeyframe() {
        lock.lock()
        forceNextKeyframe = true
        lock.unlock()
    }

    public func updateBitrate(_ bitsPerSecond: Int) {
        lock.lock()
        let session = self.session
        lock.unlock()
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: NSNumber(value: bitsPerSecond))
    }

    public func invalidate() {
        lock.lock()
        let session = self.session
        self.session = nil
        lastParameterSets = nil
        lock.unlock()
        if let session {
            VTCompressionSessionInvalidate(session)
        }
    }

    // MARK: - Private

    private func handleEncoded(_ sampleBuffer: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }

        if let parameterSets = Self.parameterSets(from: format) {
            lock.lock()
            let changed = lastParameterSets != parameterSets
            if changed { lastParameterSets = parameterSets }
            lock.unlock()
            if changed { onParameterSets?(parameterSets) }
        }

        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }

        var data = Data(count: length)
        let copyStatus: OSStatus = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let micros = UInt64(max(CMTimeGetSeconds(pts), 0) * 1_000_000)

        lock.lock()
        let sampleWidth = width
        let sampleHeight = height
        lock.unlock()

        onSample?(Sample(data: data, isKeyframe: !notSync, ptsMicros: micros,
                         width: sampleWidth, height: sampleHeight))
    }

    private static func parameterSets(from format: CMFormatDescription) -> ParameterSets? {
        var spsPointer: UnsafePointer<UInt8>?
        var spsSize = 0
        var count = 0
        var nalLength: Int32 = 0

        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 0,
            parameterSetPointerOut: &spsPointer,
            parameterSetSizeOut: &spsSize,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &nalLength
        ) == noErr, let spsPointer, count >= 2 else { return nil }

        var ppsPointer: UnsafePointer<UInt8>?
        var ppsSize = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format,
            parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPointer,
            parameterSetSizeOut: &ppsSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        ) == noErr, let ppsPointer else { return nil }

        return ParameterSets(sps: Data(bytes: spsPointer, count: spsSize),
                             pps: Data(bytes: ppsPointer, count: ppsSize))
    }

    private static func set(_ session: VTCompressionSession, _ key: CFString, _ value: CFTypeRef) {
        let status = VTSessionSetProperty(session, key: key, value: value)
        if status != noErr {
            logger.warning("VTSessionSetProperty \(key) failed: \(status)")
        }
    }
}