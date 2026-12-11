import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware H.264 encoder tuned for live streaming: no B-frames, 2-second GOP (what YouTube asks for).
final class H264Encoder: @unchecked Sendable {
    var onEncoded: (@Sendable (CMSampleBuffer) -> Void)?

    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var fps = 30

    func configure(width: Int, height: Int, fps: Int, bitrate: Int) {
        lock.lock()
        defer { lock.unlock() }
        invalidateLocked()
        self.fps = fps
        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession)
        guard status == noErr, let s = newSession else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * 2) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2) as CFNumber)
        Self.applyBitrate(s, bitrate)
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
    }

    func setBitrate(_ bitrate: Int) {
        lock.lock()
        defer { lock.unlock() }
        if let s = session { Self.applyBitrate(s, bitrate) }
    }

    private static func applyBitrate(_ s: VTCompressionSession, _ bitrate: Int) {
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrate) as CFNumber)
        // Hard cap at 1.5× average over any 1-second window so spikes don't swamp the uplink.
        let limits = [NSNumber(value: bitrate / 8 * 3 / 2), NSNumber(value: 1)] as CFArray
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, forceKeyframe: Bool) {
        lock.lock()
        let s = session
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        lock.unlock()
        guard let s else { return }
        let props: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
            : nil
        VTCompressionSessionEncodeFrame(
            s, imageBuffer: pixelBuffer, presentationTimeStamp: pts, duration: duration,
            frameProperties: props, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard status == noErr, let sample else { return }
            self?.onEncoded?(sample)
        }
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        invalidateLocked()
    }

    private func invalidateLocked() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        session = nil
    }
}
