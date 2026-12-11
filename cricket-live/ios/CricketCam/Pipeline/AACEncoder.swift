import AVFoundation
import CoreMedia
import Foundation

/// Microphone PCM → AAC-LC frames (1024 samples each), via AVAudioConverter.
/// Only used from the camera's audio queue.
final class AACEncoder: @unchecked Sendable {
    var onEncoded: (@Sendable (_ frame: [UInt8], _ pts: CMTime, _ config: [UInt8]) -> Void)?
    var bitrate = 128_000

    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var config: [UInt8] = []
    private var basePTS: CMTime?
    private var packetsOut: Int64 = 0
    private var sampleRate: Double = 48_000

    private(set) var channels = 1
    private(set) var currentSampleRate: Double = 48_000

    func reset() {
        converter = nil
        inputFormat = nil
        basePTS = nil
        packetsOut = 0
    }

    func encode(_ sample: CMSampleBuffer, muted: Bool) {
        guard let fd = CMSampleBufferGetFormatDescription(sample) else { return }
        let inFmt = AVAudioFormat(cmAudioFormatDescription: fd)
        if converter == nil || inputFormat != inFmt {
            setup(inFmt)
        }
        guard let converter, let outputFormat else { return }

        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: frames) else { return }
        pcm.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList)
        guard status == noErr else { return }
        if muted {
            for buffer in UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        if basePTS == nil {
            basePTS = pts
            packetsOut = 0
        }

        var supplied = false
        while true {
            let out = AVAudioCompressedBuffer(
                format: outputFormat, packetCapacity: 1,
                maximumPacketSize: max(converter.maximumOutputPacketSize, 2048))
            var error: NSError?
            let result = converter.convert(to: out, error: &error) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return pcm
            }
            guard result == .haveData, out.packetCount > 0, out.byteLength > 0 else { break }
            let bytes = [UInt8](UnsafeRawBufferPointer(start: out.data, count: Int(out.byteLength)))
            let framePTS = CMTimeAdd(basePTS!, CMTime(value: packetsOut * 1024, timescale: CMTimeScale(sampleRate)))
            packetsOut += 1
            onEncoded?(bytes, framePTS, config)
        }
    }

    private func setup(_ inFmt: AVAudioFormat) {
        inputFormat = inFmt
        sampleRate = inFmt.sampleRate
        currentSampleRate = sampleRate
        channels = min(Int(inFmt.channelCount), 2)
        var desc = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0)
        guard let outFmt = AVAudioFormat(streamDescription: &desc),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else {
            converter = nil
            return
        }
        conv.bitRate = bitrate
        outputFormat = outFmt
        converter = conv
        basePTS = nil
        config = Self.audioSpecificConfig(sampleRate: sampleRate, channels: channels)
    }

    /// 2-byte AudioSpecificConfig: object type (AAC-LC = 2), sampling-frequency index, channel config.
    static func audioSpecificConfig(sampleRate: Double, channels: Int) -> [UInt8] {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let index = UInt8(rates.firstIndex(of: sampleRate) ?? 3)
        let objectType: UInt8 = 2
        let ch = UInt8(channels)
        return [(objectType << 3) | (index >> 1), ((index & 1) << 7) | (ch << 3)]
    }
}
