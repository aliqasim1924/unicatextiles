import CoreMedia
import Foundation

struct StreamStats: Equatable {
    var kbps = 0
    var fps = 0
    var dropped = 0
    var bitrateTargetKbps = 0
    var backlogMs = 0
    var liveSince: Date?
}

struct StreamMetadata {
    var width: Int
    var height: Int
    var fps: Int
    var videoKbps: Int
    var audioKbps: Int
    var audioSampleRate: Double
    var audioChannels: Int
}

/// Sits on top of RTMPConnection: turns encoded H.264 / AAC into FLV tags, keeps the stream alive
/// (auto-reconnect with back-off) and adapts the bitrate to the network.
final class RTMPPublisher: @unchecked Sendable {
    enum State: Equatable {
        case idle
        case connecting
        case live
        case reconnecting(attempt: Int, reason: String)
    }

    var onState: (@Sendable (State) -> Void)?
    var onStats: (@Sendable (StreamStats) -> Void)?
    /// Asks the video encoder for a new bitrate (bps). Called on the publisher queue.
    var onBitrateChange: (@Sendable (Int) -> Void)?
    /// Asks the encoder for an immediate key frame. Called on the publisher queue.
    var onKeyframeNeeded: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "rtmp.publisher", qos: .userInitiated)
    private var conn: RTMPConnection?
    private var url = ""
    private var key = ""
    private var meta: StreamMetadata?
    private var wantLive = false
    private var isPublishing = false
    private var attempt = 0
    private var generation = 0

    private var basePTS: CMTime?
    private var waitingForKeyframe = true
    private var avcConfig: [UInt8]?
    private var audioConfig: [UInt8]?
    private var sentVideoHeader = false
    private var sentAudioHeader = false
    private var lastVideoTs: UInt32 = 0
    private var lastAudioTs: UInt32 = 0

    private var targetBitrate = 6_000_000
    private var currentBitrate = 6_000_000
    private let minBitrate = 1_000_000
    private var congestedThisTick = false
    private var calmTicks = 0

    private var bytesThisTick = 0
    private var framesThisTick = 0
    private var dropped = 0
    private var liveSince: Date?
    private var timer: DispatchSourceTimer?

    func start(url: String, key: String, metadata: StreamMetadata) {
        queue.async {
            self.url = url
            self.key = key
            self.meta = metadata
            self.targetBitrate = metadata.videoKbps * 1000
            self.currentBitrate = self.targetBitrate
            self.wantLive = true
            self.attempt = 0
            self.dropped = 0
            self.liveSince = nil
            self.startTimer()
            self.connect()
        }
    }

    func stop() {
        queue.async {
            self.wantLive = false
            self.generation += 1
            self.conn?.close()
            self.conn = nil
            self.isPublishing = false
            self.liveSince = nil
            self.timer?.cancel()
            self.timer = nil
            self.onStats?(StreamStats())
            self.onState?(.idle)
        }
    }

    private func connect() {
        generation += 1
        let gen = generation
        let c = RTMPConnection(queue: queue)
        conn = c
        isPublishing = false
        basePTS = nil
        waitingForKeyframe = true
        sentVideoHeader = false
        sentAudioHeader = false
        lastVideoTs = 0
        lastAudioTs = 0
        if attempt == 0 { onState?(.connecting) }
        c.onEvent = { [weak self] event in
            guard let self, gen == self.generation else { return }
            switch event {
            case .publishing:
                self.isPublishing = true
                self.attempt = 0
                if self.liveSince == nil { self.liveSince = Date() }
                if let m = self.meta { self.conn?.sendMetadata(Self.metadataProps(m, bitrate: self.currentBitrate)) }
                self.onKeyframeNeeded?()
                self.onState?(.live)
            case .failed(let reason):
                self.conn = nil
                self.isPublishing = false
                guard self.wantLive else { return }
                self.attempt += 1
                let delay = min(10.0, pow(2.0, Double(self.attempt - 1)))
                self.onState?(.reconnecting(attempt: self.attempt, reason: reason))
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.wantLive, self.conn == nil else { return }
                    self.connect()
                }
            }
        }
        c.connect(url: url, key: key)
    }

    // MARK: - Media input (any thread)

    func sendVideo(_ sample: CMSampleBuffer) {
        queue.async { self.handleVideo(sample) }
    }

    func sendAudio(_ frame: [UInt8], pts: CMTime, config: [UInt8]) {
        queue.async { self.handleAudio(frame, pts: pts, config: config) }
    }

    private func handleVideo(_ sample: CMSampleBuffer) {
        if let fmt = CMSampleBufferGetFormatDescription(sample), let cfg = Self.avcDecoderConfig(fmt), cfg != avcConfig {
            avcConfig = cfg
            sentVideoHeader = false
        }
        guard isPublishing, let conn, let avcConfig else { return }
        let keyframe = Self.isKeyframe(sample)
        if waitingForKeyframe {
            guard keyframe else { return }
            waitingForKeyframe = false
        }
        // Network can't keep up: drop until the next key frame rather than build an ever-growing delay.
        let maxBacklog = max(targetBitrate / 8 * 2, 500_000)
        if conn.bytesInFlight > maxBacklog {
            dropped += 1
            congestedThisTick = true
            waitingForKeyframe = true
            onKeyframeNeeded?()
            return
        }
        guard let data = Self.sampleData(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        if basePTS == nil { basePTS = pts }
        var ts = timestamp(pts)
        if ts < lastVideoTs { ts = lastVideoTs }
        lastVideoTs = ts

        if !sentVideoHeader {
            conn.sendVideo([0x17, 0x00, 0x00, 0x00, 0x00] + avcConfig, timestamp: ts)
            sentVideoHeader = true
        }
        var payload: [UInt8] = [keyframe ? 0x17 : 0x27, 0x01, 0x00, 0x00, 0x00]
        payload.append(contentsOf: data)
        conn.sendVideo(payload, timestamp: ts)
        bytesThisTick += payload.count
        framesThisTick += 1
    }

    private func handleAudio(_ frame: [UInt8], pts: CMTime, config: [UInt8]) {
        if config != audioConfig {
            audioConfig = config
            sentAudioHeader = false
        }
        // Audio starts once video has set the clock, so both share the same timeline.
        guard isPublishing, let conn, let base = basePTS, CMTimeCompare(pts, base) >= 0 else { return }
        var ts = timestamp(pts)
        if ts < lastAudioTs { ts = lastAudioTs }
        lastAudioTs = ts
        if !sentAudioHeader {
            conn.sendAudio([0xAF, 0x00] + config, timestamp: ts)
            sentAudioHeader = true
        }
        conn.sendAudio([0xAF, 0x01] + frame, timestamp: ts)
        bytesThisTick += frame.count + 2
    }

    private func timestamp(_ pts: CMTime) -> UInt32 {
        guard let base = basePTS else { return 0 }
        let seconds = CMTimeGetSeconds(CMTimeSubtract(pts, base))
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt32(min(seconds * 1000, Double(UInt32.max - 1)))
    }

    // MARK: - Adaptive bitrate + stats (1 Hz)

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let backlog = conn?.bytesInFlight ?? 0
        let bytesPerSecond = max(1, currentBitrate / 8)
        if isPublishing {
            if congestedThisTick || backlog > bytesPerSecond / 2 {
                calmTicks = 0
                let next = max(minBitrate, Int(Double(currentBitrate) * 0.75))
                if next != currentBitrate {
                    currentBitrate = next
                    onBitrateChange?(next)
                }
            } else if backlog < bytesPerSecond / 10 {
                calmTicks += 1
                if calmTicks >= 8, currentBitrate < targetBitrate {
                    calmTicks = 0
                    currentBitrate = min(targetBitrate, Int(Double(currentBitrate) * 1.15))
                    onBitrateChange?(currentBitrate)
                }
            }
        }
        congestedThisTick = false
        let stats = StreamStats(
            kbps: bytesThisTick * 8 / 1000,
            fps: framesThisTick,
            dropped: dropped,
            bitrateTargetKbps: currentBitrate / 1000,
            backlogMs: backlog * 1000 / bytesPerSecond,
            liveSince: liveSince
        )
        bytesThisTick = 0
        framesThisTick = 0
        onStats?(stats)
    }

    // MARK: - FLV / AVC helpers

    private static func metadataProps(_ m: StreamMetadata, bitrate: Int) -> [(String, AMF0Value)] {
        [
            ("duration", .number(0)),
            ("width", .number(Double(m.width))),
            ("height", .number(Double(m.height))),
            ("videodatarate", .number(Double(bitrate / 1000))),
            ("framerate", .number(Double(m.fps))),
            ("videocodecid", .number(7)),
            ("audiodatarate", .number(Double(m.audioKbps))),
            ("audiosamplerate", .number(m.audioSampleRate)),
            ("audiosamplesize", .number(16)),
            ("stereo", .bool(m.audioChannels > 1)),
            ("audiocodecid", .number(10)),
            ("encoder", .string("CricketCam")),
        ]
    }

    static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
    }

    static func sampleData(_ sample: CMSampleBuffer) -> [UInt8]? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        let status = bytes.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        return status == noErr ? bytes : nil
    }

    /// Builds an AVCDecoderConfigurationRecord (the "avcC" box) from the encoder's SPS/PPS.
    static func avcDecoderConfig(_ fmt: CMFormatDescription) -> [UInt8]? {
        func parameterSet(_ index: Int) -> [UInt8]? {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer, size > 0 else { return nil }
            return Array(UnsafeBufferPointer(start: pointer, count: size))
        }
        guard let sps = parameterSet(0), let pps = parameterSet(1), sps.count >= 4 else { return nil }
        var out: [UInt8] = [0x01, sps[1], sps[2], sps[3], 0xFF, 0xE1]
        out += [UInt8(sps.count >> 8), UInt8(sps.count & 0xFF)] + sps
        out += [0x01, UInt8(pps.count >> 8), UInt8(pps.count & 0xFF)] + pps
        return out
    }
}
