import AVFoundation
import CoreMedia
import Foundation

/// Camera frames → compositor (scorebar) → preview + H.264 → RTMP.  Microphone → AAC → RTMP.
/// Runs entirely off the main thread.
final class StreamEngine: @unchecked Sendable {
    let compositor = VideoCompositor()
    let videoEncoder = H264Encoder()
    let audioEncoder = AACEncoder()
    let publisher = RTMPPublisher()

    /// Audio level 0…1 for the on-screen meter. Called on the audio queue.
    var onAudioLevel: (@Sendable (Float) -> Void)?

    private let lock = NSLock()
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var streaming = false
    private var muted = false
    private var audioEnabled = true
    private var keyframeRequested = false
    private var lastLevelReport = Date.distantPast

    init() {
        videoEncoder.onEncoded = { [weak self] sample in self?.publisher.sendVideo(sample) }
        audioEncoder.onEncoded = { [weak self] frame, pts, config in self?.publisher.sendAudio(frame, pts: pts, config: config) }
        publisher.onBitrateChange = { [weak self] bps in self?.videoEncoder.setBitrate(bps) }
        publisher.onKeyframeNeeded = { [weak self] in self?.requestKeyframe() }
    }

    func attach(displayLayer: AVSampleBufferDisplayLayer) {
        lock.lock()
        self.displayLayer = displayLayer
        lock.unlock()
    }

    func setMuted(_ value: Bool) {
        lock.lock()
        muted = value
        lock.unlock()
    }

    func startStreaming(url: String, key: String, config: StreamConfig) {
        let size = config.resolution.size
        compositor.setOutputSize(size)
        videoEncoder.configure(width: Int(size.width), height: Int(size.height), fps: config.fps, bitrate: config.bitrateKbps * 1000)
        audioEncoder.reset()
        lock.lock()
        streaming = true
        audioEnabled = config.audioEnabled
        keyframeRequested = true
        lock.unlock()
        publisher.start(url: url, key: key, metadata: StreamMetadata(
            width: Int(size.width), height: Int(size.height), fps: config.fps,
            videoKbps: config.bitrateKbps, audioKbps: config.audioEnabled ? 128 : 0,
            audioSampleRate: audioEncoder.currentSampleRate, audioChannels: audioEncoder.channels))
    }

    func stopStreaming() {
        lock.lock()
        streaming = false
        lock.unlock()
        publisher.stop()
        videoEncoder.invalidate()
    }

    private func requestKeyframe() {
        lock.lock()
        keyframeRequested = true
        lock.unlock()
    }

    // MARK: - Capture callbacks

    func handleVideo(_ sample: CMSampleBuffer) {
        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard let frame = compositor.process(pixels) else { return }

        lock.lock()
        let layer = displayLayer
        let live = streaming
        let forceKey = keyframeRequested
        if live { keyframeRequested = false }
        lock.unlock()

        if let layer { Self.display(frame, pts: pts, on: layer) }
        if live { videoEncoder.encode(frame, pts: pts, forceKeyframe: forceKey) }
    }

    func handleAudio(_ sample: CMSampleBuffer) {
        lock.lock()
        let live = streaming && audioEnabled
        let mute = muted
        lock.unlock()
        reportLevel(sample, muted: mute)
        if live { audioEncoder.encode(sample, muted: mute) }
    }

    private func reportLevel(_ sample: CMSampleBuffer, muted: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelReport) > 0.1 else { return }
        lastLevelReport = now
        guard !muted else {
            onAudioLevel?(0)
            return
        }
        // Peak level of 16-bit PCM — good enough for a "is the mic working" meter.
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer, length >= 2 else { return }
        var isFloat = false
        if let fd = CMSampleBufferGetFormatDescription(sample),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
            isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 && asbd.mBitsPerChannel == 32
        }
        let level: Float
        if isFloat {
            let count = length / 4
            level = pointer.withMemoryRebound(to: Float.self, capacity: count) { samples in
                var peak: Float = 0
                var i = 0
                while i < count {
                    peak = max(peak, abs(samples[i]))
                    i += 4
                }
                return peak
            }
        } else {
            let count = length / 2
            level = pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
                var peak: Int32 = 0
                var i = 0
                while i < count {
                    peak = max(peak, abs(Int32(samples[i])))
                    i += 4
                }
                return Float(peak) / Float(Int16.max)
            }
        }
        onAudioLevel?(min(1, level))
    }

    private static func display(_ buffer: CVPixelBuffer, pts: CMTime, on layer: AVSampleBufferDisplayLayer) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sample)
    }
}
