import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo
import os.log

private let logger = Logger(subsystem: "com.macwindowshare", category: "VideoDecoder")

public enum VideoDecoderError: Error, LocalizedError {
    case emptyParameterSets
    case formatCreationFailed(OSStatus)
    case sessionCreationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .emptyParameterSets:
            return "H.264 parameter sets are empty"
        case .formatCreationFailed(let status):
            return "Could not create the H.264 format description (status \(status))"
        case .sessionCreationFailed(let status):
            return "Could not create the H.264 decoder (status \(status))"
        }
    }
}

/// H.264 decoder built on VideoToolbox. Outputs BGRA `CVPixelBuffer`s.
public final class VideoDecoder {

    public var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    public var onDecodeFailure: (() -> Void)?

    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?

    public init() {}

    public func configure(sps: Data, pps: Data) throws {
        invalidate()
        guard !sps.isEmpty, !pps.isEmpty else { throw VideoDecoderError.emptyParameterSets }

        var format: CMFormatDescription?
        let status = sps.withUnsafeBytes { spsBuffer -> OSStatus in
            pps.withUnsafeBytes { ppsBuffer -> OSStatus in
                guard let spsBase = spsBuffer.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return OSStatus(-1)
                }
                let pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                let sizes: [Int] = [sps.count, pps.count]
                return pointers.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: pointerBuffer.baseAddress!,
                            parameterSetSizes: sizeBuffer.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &format
                        )
                    }
                }
            }
        }
        guard status == noErr, let format else {
            throw VideoDecoderError.formatCreationFailed(status)
        }

        var created: VTDecompressionSession?
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard createStatus == noErr, let created else {
            throw VideoDecoderError.sessionCreationFailed(createStatus)
        }

        lock.lock()
        session = created
        formatDescription = format
        lock.unlock()
    }

    public func decode(_ avcc: Data, ptsMicros: UInt64, isKeyframe: Bool) {
        lock.lock()
        let session = self.session
        let format = self.formatDescription
        lock.unlock()
        guard let session, let format, !avcc.isEmpty else { return }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return }

        let replaceStatus = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer,
                                                 offsetIntoDestination: 0,
                                                 dataLength: avcc.count)
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(ptsMicros), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return }

        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            infoFlagsOut: nil
        ) { [weak self] status, _, imageBuffer, presentationTime, _ in
            guard status == noErr, let imageBuffer else { return }
            self?.onFrame?(imageBuffer, presentationTime)
        }
        if decodeStatus != noErr {
            logger.error("H.264 decode failed: \(decodeStatus)")
            onDecodeFailure?()
        }
    }

    public func invalidate() {
        lock.lock()
        let session = self.session
        self.session = nil
        formatDescription = nil
        lock.unlock()
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
    }
}