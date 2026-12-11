import AVFoundation
import Foundation

/// Owns the AVCaptureSession. Always uses a single *physical* lens (never the virtual multi-camera),
/// so iOS can never silently switch lenses behind a clip-on telephoto — that's what "lens lock" relies on.
final class CameraController: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()

    var onVideo: (@Sendable (CMSampleBuffer) -> Void)?
    var onAudio: (@Sendable (CMSampleBuffer) -> Void)?
    var onCapabilities: (@Sendable (CameraCapabilities) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let videoQueue = DispatchQueue(label: "camera.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "camera.audio", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var fps = 30
    private var outputsAdded = false

    static func availableLenses() -> [LensKind] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: LensKind.allCases.map(\.deviceType), mediaType: .video, position: .back)
        let types = Set(discovery.devices.map(\.deviceType))
        return LensKind.allCases.filter { types.contains($0.deviceType) }
    }

    static func requestPermissions(_ done: @escaping @Sendable (Bool, Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { video in
            AVCaptureDevice.requestAccess(for: .audio) { audio in done(video, audio) }
        }
    }

    override init() {
        super.init()
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async { self.session.startRunning() }
        }
        nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.sessionQueue.async {
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    /// (Re)builds the session for a lens + frame rate, then applies the settings.
    func configure(lens: LensKind, fps: Int, settings: CameraSettings, audio: Bool) {
        sessionQueue.async { [self] in
            self.fps = fps
            session.beginConfiguration()
            session.sessionPreset = .inputPriority

            if let old = videoInput {
                session.removeInput(old)
                videoInput = nil
            }
            let chosen = AVCaptureDevice.default(lens.deviceType, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            guard let dev = chosen, let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
                session.commitConfiguration()
                onError?("Couldn't open the \(lens.label) camera")
                return
            }
            session.addInput(input)
            videoInput = input
            device = dev

            if audio, audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) {
                session.addInput(micInput)
                audioInput = micInput
            }

            if !outputsAdded {
                videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
                audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
                if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
                outputsAdded = true
            }
            session.commitConfiguration()

            do {
                try dev.lockForConfiguration()
                if let format = Self.bestFormat(dev, fps: fps) { dev.activeFormat = format }
                let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
                dev.activeVideoMinFrameDuration = frame
                dev.activeVideoMaxFrameDuration = frame
                dev.unlockForConfiguration()
            } catch {
                onError?("Couldn't configure the camera: \(error.localizedDescription)")
            }

            if let connection = videoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0 // landscape, Dynamic Island on the left
            }
            applyLocked(settings)
            publishCapabilities()
            if !session.isRunning { session.startRunning() }
        }
    }

    func apply(_ settings: CameraSettings) {
        sessionQueue.async { [self] in applyLocked(settings) }
    }

    /// Tap to focus / expose at a point (0…1 in the camera's landscape frame).
    func focus(at point: CGPoint, settings: CameraSettings) {
        sessionQueue.async { [self] in
            guard let dev = device, (try? dev.lockForConfiguration()) != nil else { return }
            defer { dev.unlockForConfiguration() }
            if settings.focusMode == .auto, dev.isFocusPointOfInterestSupported {
                dev.focusPointOfInterest = point
                dev.focusMode = dev.isFocusModeSupported(.continuousAutoFocus) ? .continuousAutoFocus : .autoFocus
            }
            if settings.exposureMode == .auto, dev.isExposurePointOfInterestSupported {
                dev.exposurePointOfInterest = point
                dev.exposureMode = .continuousAutoExposure
            }
        }
    }

    func readout(_ done: @escaping @Sendable (CameraReadout) -> Void) {
        sessionQueue.async { [self] in
            guard let dev = device else { return }
            let tt = dev.temperatureAndTintValues(for: dev.deviceWhiteBalanceGains)
            done(CameraReadout(
                iso: dev.iso,
                shutterSeconds: CMTimeGetSeconds(dev.exposureDuration),
                temperature: tt.temperature,
                tint: tt.tint,
                lensPosition: dev.lensPosition,
                exposureOffset: dev.exposureTargetOffset))
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    // MARK: - Private

    private func applyLocked(_ s: CameraSettings) {
        guard let dev = device else { return }
        do {
            try dev.lockForConfiguration()
        } catch {
            return
        }
        defer { dev.unlockForConfiguration() }
        let format = dev.activeFormat

        // Digital crop (also used to cut the dark corners of clip-on lenses).
        let maxZoom = min(Double(format.videoMaxZoomFactor), 10)
        dev.videoZoomFactor = CGFloat(min(max(s.zoom, 1), maxZoom))

        // Focus
        switch s.focusMode {
        case .auto:
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = true }
            if dev.isAutoFocusRangeRestrictionSupported { dev.autoFocusRangeRestriction = s.farFocusOnly ? .far : .none }
        case .locked:
            if dev.isFocusModeSupported(.locked) { dev.focusMode = .locked }
        case .manual:
            if dev.isLockingFocusWithCustomLensPositionSupported {
                dev.setFocusModeLocked(lensPosition: min(max(s.lensPosition, 0), 1), completionHandler: nil)
            }
        }

        // Exposure
        switch s.exposureMode {
        case .auto:
            dev.exposureMode = .continuousAutoExposure
            dev.setExposureTargetBias(min(max(s.exposureBias, dev.minExposureTargetBias), dev.maxExposureTargetBias), completionHandler: nil)
        case .locked:
            if dev.isExposureModeSupported(.locked) { dev.exposureMode = .locked }
        case .manual:
            if dev.isExposureModeSupported(.custom) {
                let frameSeconds = 1.0 / Double(fps)
                let wanted = 1.0 / Double(max(s.shutter, 1))
                let minS = CMTimeGetSeconds(format.minExposureDuration)
                let maxS = min(CMTimeGetSeconds(format.maxExposureDuration), frameSeconds)
                let seconds = min(max(wanted, minS), maxS)
                let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
                let iso = min(max(s.iso, format.minISO), format.maxISO)
                dev.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            }
        }

        // White balance
        switch s.whiteBalanceMode {
        case .auto:
            if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
        case .locked:
            if dev.isWhiteBalanceModeSupported(.locked) { dev.whiteBalanceMode = .locked }
        case .manual:
            if dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: s.temperature, tint: s.tint)
                var gains = dev.deviceWhiteBalanceGains(for: values)
                let maxGain = dev.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), maxGain)
                gains.greenGain = min(max(gains.greenGain, 1), maxGain)
                gains.blueGain = min(max(gains.blueGain, 1), maxGain)
                dev.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            }
        }

        // Stabilisation lives on the output connection.
        if let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported {
            let mode = format.isVideoStabilizationModeSupported(s.stabilization.mode) ? s.stabilization.mode : .standard
            connection.preferredVideoStabilizationMode = mode
        }
    }

    private func publishCapabilities() {
        guard let dev = device else { return }
        let f = dev.activeFormat
        let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let caps = CameraCapabilities(
            minISO: f.minISO,
            maxISO: f.maxISO,
            minShutterSeconds: CMTimeGetSeconds(f.minExposureDuration),
            maxShutterSeconds: min(CMTimeGetSeconds(f.maxExposureDuration), 1.0 / Double(fps)),
            minBias: dev.minExposureTargetBias,
            maxBias: dev.maxExposureTargetBias,
            maxZoom: min(Double(f.videoMaxZoomFactor), 10),
            manualFocus: dev.isLockingFocusWithCustomLensPositionSupported,
            stabilization: StabilizationChoice.allCases.filter { f.isVideoStabilizationModeSupported($0.mode) },
            activeFormat: "\(dims.width)×\(dims.height) @ \(fps)fps")
        onCapabilities?(caps)
    }

    /// Picks an 8-bit 1920×1080 format that supports the frame rate, preferring better stabilisation.
    private static func bestFormat(_ dev: AVCaptureDevice, fps: Int) -> AVCaptureDevice.Format? {
        let candidates = dev.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let eightBit = sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            return d.width == 1920 && d.height == 1080 && eightBit &&
                f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }
        }
        func score(_ f: AVCaptureDevice.Format) -> Int {
            var s = 0
            if f.isVideoStabilizationModeSupported(.cinematicExtended) { s += 4 }
            if f.isVideoStabilizationModeSupported(.cinematic) { s += 2 }
            if CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange { s += 1 }
            return s
        }
        return candidates.max { score($0) < score($1) }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            onVideo?(sampleBuffer)
        } else {
            onAudio?(sampleBuffer)
        }
    }
}
