import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Compresses frames to HEVC with the Mac's video hardware.
final class VideoEncoder: @unchecked Sendable {
    struct Output {
        let isKeyframe: Bool
        /// Present with every keyframe. The device needs these to decode.
        let parameterSets: [Data]?
        let data: Data
    }

    let width: Int
    let height: Int
    private let session: VTCompressionSession
    private let frameDuration: CMTime
    private let lock = NSLock()
    private var needsKeyframe = false
    /// A pause counts as no more than this. The encoder saves up data for the time between two pictures,
    /// and would send it all at once when a still picture starts to move. Long enough for films with 24 pictures a second.
    private static let longestPause = CMTime(value: 1, timescale: 20)
    private var lastFrameAt: CMTime?
    private var videoTime = CMTime.zero

    init(width: Int, height: Int, frameRate: Int, bitsPerSecond: Int) throws {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { throw CaptureError.encoder(status) }
        self.width = width
        self.height = height
        session = created
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))

        // Options that a given Mac does not support are ignored on purpose.
        let options: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue!),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse!),
            (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue!),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel),
            (kVTCompressionPropertyKey_ExpectedFrameRate, frameRate as CFNumber),
            (kVTCompressionPropertyKey_AverageBitRate, bitsPerSecond as CFNumber),
            // The cable loses nothing, so full frames are rarely needed.
            (kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10 as CFNumber),
            (kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2),
            (kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_ITU_R_709_2),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2),
        ]
        for (key, value) in options { VTSessionSetProperty(session, key: key, value: value) }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func forceKeyframe() {
        lock.lock()
        needsKeyframe = true
        lock.unlock()
    }

    /// `completion` runs exactly once, on any thread, with nil if the frame was lost.
    func encode(_ frame: CVPixelBuffer, completion: @escaping (Output?) -> Void) {
        lock.lock()
        let force = needsKeyframe
        needsKeyframe = false
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if let lastFrameAt { videoTime = videoTime + min(now - lastFrameAt, Self.longestPause) }
        lastFrameAt = now
        let time = videoTime
        lock.unlock()
        let properties = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame, presentationTimeStamp: time,
            duration: frameDuration, frameProperties: properties, infoFlagsOut: nil
        ) { status, _, sample in
            completion(status == noErr ? sample.flatMap(Self.output) : nil)
        }
        if status != noErr { completion(nil) }
    }

    private static func output(from sample: CMSampleBuffer) -> Output? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let data = try? block.dataBytes() else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var sets: [Data]?
        if isKeyframe {
            guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
            sets = parameterSets(of: format)
        }
        return Output(isKeyframe: isKeyframe, parameterSets: sets, data: data)
    }

    private static func parameterSets(of format: CMFormatDescription) -> [Data] {
        var count = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        return (0..<count).compactMap { index in
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer else { return nil }
            return Data(bytes: pointer, count: size)
        }
    }
}
