import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum EncoderError: LocalizedError {
    case createFailed(OSStatus)
    var errorDescription: String? {
        switch self {
        case .createFailed(let s): return "Could not create the H.264 encoder (OSStatus \(s))."
        }
    }
}

/// Hardware H.264 encoder tuned for low latency.
/// Output is Annex-B (00 00 00 01 start codes), with SPS/PPS in front of every keyframe,
/// which is the format Android's MediaCodec expects.
final class H264Encoder: @unchecked Sendable {
    /// (annexB, isKeyframe, ptsMicros)
    var onEncoded: ((Data, Bool, UInt64) -> Void)?

    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var forceNextKeyframe = true

    init(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        // Low-latency rate control: no frame reordering, one frame in -> one frame out.
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
        ]
        var s: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &s
        )
        guard status == noErr, let s else { throw EncoderError.createFailed(status) }
        session = s

        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        // Hard cap: 1.5x the average over any 1-second window (bytes, seconds).
        let bytesPerSecond = Double(bitrate) * 1.5 / 8.0
        set(kVTCompressionPropertyKey_DataRateLimits, [bytesPerSecond, 1.0] as CFArray)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, (fps * 2) as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 2.0 as CFNumber)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)

        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    deinit { invalidate() }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        guard let s = session else { return }
        VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(s)
        session = nil
    }

    func requestKeyframe() {
        lock.lock(); forceNextKeyframe = true; lock.unlock()
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        lock.lock()
        let s = session
        let forceKey = forceNextKeyframe
        forceNextKeyframe = false
        lock.unlock()
        guard let s else { return }

        let props: CFDictionary? = forceKey
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            : nil

        let status = VTCompressionSessionEncodeFrame(
            s,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: props,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handle(sampleBuffer)
        }
        if status != noErr {
            NSLog("[TVExtend] encode failed: \(status)")
            if forceKey { requestKeyframe() }
        }
    }

    // MARK: - Private

    private func set(_ key: CFString, _ value: CFTypeRef?) {
        guard let s = session, let value else { return }
        let st = VTSessionSetProperty(s, key: key, value: value)
        if st != noErr { NSLog("[TVExtend] encoder property \(key) not applied (\(st))") }
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyframe = !notSync

        let startCode: [UInt8] = [0, 0, 0, 1]
        var out = Data()
        var nalLengthSize: Int32 = 4

        if let fmt = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalLengthSize)
            if isKeyframe {
                for i in 0..<count {
                    var ptr: UnsafePointer<UInt8>?
                    var size = 0
                    let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                        parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    if st == noErr, let ptr {
                        out.append(contentsOf: startCode)
                        out.append(ptr, count: size)
                    }
                }
            }
        }

        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let total = CMBlockBufferGetDataLength(block)
        var avcc = Data(count: total)
        let copyStatus = avcc.withUnsafeMutableBytes { raw -> OSStatus in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: raw.baseAddress!)
        }
        guard copyStatus == noErr else { return }

        // AVCC (length-prefixed NAL units) -> Annex-B (start-code-prefixed).
        let lenSize = Int(nalLengthSize)
        avcc.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var offset = 0
            while offset + lenSize <= total {
                var nalLen = 0
                for i in 0..<lenSize { nalLen = (nalLen << 8) | Int(p[offset + i]) }
                offset += lenSize
                guard nalLen > 0, offset + nalLen <= total else { break }
                out.append(contentsOf: startCode)
                out.append(p.baseAddress! + offset, count: nalLen)
                offset += nalLen
            }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsMicros = pts.isValid ? UInt64(max(0, pts.seconds * 1_000_000)) : 0
        onEncoded?(out, isKeyframe, ptsMicros)
    }
}
