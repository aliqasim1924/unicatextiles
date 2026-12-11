import AVFoundation
import Combine
import SwiftUI

/// The app's single source of truth for the UI. Published properties are only mutated on the main thread;
/// the camera, encoders, network and score feed all run on their own queues.
final class AppModel: ObservableObject, @unchecked Sendable {
    @Published private(set) var camera = CameraSettings.load()
    @Published private(set) var stream = StreamConfig.load()
    @Published private(set) var feedConfig = FeedConfig.load()
    @Published var streamKey = Keychain.get("youtubeStreamKey") ?? "" {
        didSet { Keychain.set(streamKey, for: "youtubeStreamKey") }
    }

    @Published private(set) var publishState: RTMPPublisher.State = .idle
    @Published private(set) var stats = StreamStats()
    @Published private(set) var caps = CameraCapabilities()
    @Published private(set) var readout = CameraReadout()
    @Published private(set) var lenses: [LensKind] = []
    @Published private(set) var score: OverlayState?
    @Published private(set) var feedStatus: FeedStatus = .noMatch
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    @Published var muted = false {
        didSet { engine.setMuted(muted) }
    }
    @Published var overlayHidden = false {
        didSet { overlay.setHidden(overlayHidden) }
    }
    @Published var alert: String?
    @Published var permissionDenied = false

    let cameraController = CameraController()
    let engine = StreamEngine()
    let feed = ScoreFeed()
    let overlay = OverlayController()

    private var started = false
    private var freshFeed = true
    private var readoutTimer: Timer?
    private var thermalObserver: NSObjectProtocol?

    var isStreaming: Bool { publishState != .idle }

    init() {
        let engine = self.engine
        cameraController.onVideo = { sample in engine.handleVideo(sample) }
        cameraController.onAudio = { sample in engine.handleAudio(sample) }
        overlay.onImage = { image in engine.compositor.setOverlay(image) }

        cameraController.onCapabilities = { [weak self] caps in
            guard let self else { return }
            DispatchQueue.main.async { self.caps = caps }
        }
        cameraController.onError = { [weak self] message in
            guard let self else { return }
            DispatchQueue.main.async { self.alert = message }
        }
        engine.publisher.onState = { [weak self] state in
            guard let self else { return }
            DispatchQueue.main.async { self.publishState = state }
        }
        engine.publisher.onStats = { [weak self] stats in
            guard let self else { return }
            DispatchQueue.main.async { self.stats = stats }
        }
        engine.onAudioLevel = { [weak self] level in
            guard let self else { return }
            DispatchQueue.main.async { self.audioLevel = level }
        }
        feed.onStatus = { [weak self] status in
            guard let self else { return }
            DispatchQueue.main.async { self.feedStatus = status }
        }
        feed.onState = { [weak self] state in
            guard let self else { return }
            DispatchQueue.main.async {
                let fresh = self.freshFeed
                self.freshFeed = false
                self.score = state
                self.overlay.update(state, fresh: fresh)
            }
        }
    }

    /// Called once when the UI appears.
    func start() {
        guard !started else { return }
        started = true

        lenses = CameraController.availableLenses()
        if !lenses.contains(camera.lens) {
            camera.lens = lenses.contains(.wide) ? .wide : (lenses.first ?? .wide)
        }
        engine.compositor.setOrientation(rotate180: camera.rotate180, mirror: camera.mirror)
        engine.compositor.setOutputSize(stream.resolution.size)

        CameraController.requestPermissions { [weak self] video, audio in
            guard let self else { return }
            DispatchQueue.main.async {
                guard video else {
                    self.permissionDenied = true
                    return
                }
                self.cameraController.configure(lens: self.camera.lens, fps: self.stream.fps, settings: self.camera, audio: audio)
            }
        }

        feed.configure(url: feedConfig.supabaseURL, anonKey: feedConfig.anonKey)
        feed.follow(matchId: feedConfig.matchId)

        readoutTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshReadout()
        }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.thermal = ProcessInfo.processInfo.thermalState
        }
    }

    private func refreshReadout() {
        cameraController.readout { [weak self] r in
            guard let self else { return }
            DispatchQueue.main.async { self.readout = r }
        }
    }

    // MARK: - Camera

    func updateCamera(_ change: (inout CameraSettings) -> Void) {
        var next = camera
        change(&next)
        guard next != camera else { return }
        let lensChanged = next.lens != camera.lens
        camera = next
        next.save()
        engine.compositor.setOrientation(rotate180: next.rotate180, mirror: next.mirror)
        if lensChanged {
            cameraController.configure(lens: next.lens, fps: stream.fps, settings: next, audio: true)
        } else {
            cameraController.apply(next)
        }
    }

    func binding<T>(_ keyPath: WritableKeyPath<CameraSettings, T>) -> Binding<T> {
        Binding(get: { self.camera[keyPath: keyPath] }, set: { value in self.updateCamera { $0[keyPath: keyPath] = value } })
    }

    /// Switching to Manual starts from what Auto is currently doing, so the picture doesn't jump.
    func setExposureMode(_ mode: ControlMode) {
        updateCamera { s in
            if mode == .manual, s.exposureMode != .manual, readout.iso > 0 {
                s.iso = readout.iso
                let current = readout.shutterSeconds > 0 ? 1 / readout.shutterSeconds : 500
                let choices = caps.shutterChoices(fps: stream.fps)
                s.shutter = choices.min { abs(Double($0) - current) < abs(Double($1) - current) } ?? s.shutter
            }
            s.exposureMode = mode
        }
    }

    func setWhiteBalanceMode(_ mode: ControlMode) {
        updateCamera { s in
            if mode == .manual, s.whiteBalanceMode != .manual, readout.temperature > 0 {
                s.temperature = min(max(readout.temperature, 2500), 9000)
                s.tint = min(max(readout.tint, -50), 50)
            }
            s.whiteBalanceMode = mode
        }
    }

    func setFocusMode(_ mode: ControlMode) {
        updateCamera { s in
            if mode == .manual, s.focusMode != .manual { s.lensPosition = readout.lensPosition }
            s.focusMode = mode
        }
    }

    func applyPreset(_ preset: ConditionPreset) {
        updateCamera { preset.apply(to: &$0, readout: readout, caps: caps) }
    }

    /// `point` is 0…1 within the visible (composited) picture.
    func focus(atVisible point: CGPoint) {
        // Only acts while focus/exposure are on Auto (checked in CameraController).
        var p = point
        if camera.rotate180 { p = CGPoint(x: 1 - p.x, y: 1 - p.y) }
        if camera.mirror { p.x = 1 - p.x }
        // Undo the digital crop: the point of interest is in full-sensor coordinates.
        let z = max(camera.zoom, 1)
        p = CGPoint(x: 0.5 + (p.x - 0.5) / z, y: 0.5 + (p.y - 0.5) / z)
        cameraController.focus(at: p, settings: camera)
    }

    // MARK: - Streaming

    func goLive() {
        guard !streamKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            alert = "Add your YouTube stream key in Settings first."
            return
        }
        publishState = .connecting
        engine.startStreaming(url: stream.serverURL, key: streamKey, config: stream)
    }

    func stopLive() {
        engine.stopStreaming()
    }

    func updateStream(_ change: (inout StreamConfig) -> Void) {
        var next = stream
        change(&next)
        guard next != stream else { return }
        let fpsChanged = next.fps != stream.fps
        stream = next
        next.save()
        engine.compositor.setOutputSize(next.resolution.size)
        if fpsChanged {
            cameraController.configure(lens: camera.lens, fps: next.fps, settings: camera, audio: true)
        }
    }

    // MARK: - Score feed

    func updateFeed(url: String, anonKey: String) {
        feedConfig.supabaseURL = url
        feedConfig.anonKey = anonKey
        feedConfig.save()
        feed.configure(url: url, anonKey: anonKey)
        freshFeed = true
        feed.follow(matchId: feedConfig.matchId)
    }

    func selectMatch(id: String?, title: String?) {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        feedConfig.matchId = (trimmed?.isEmpty ?? true) ? nil : trimmed
        feedConfig.matchTitle = title
        feedConfig.save()
        freshFeed = true
        score = nil
        overlay.update(nil, fresh: true)
        feed.follow(matchId: feedConfig.matchId)
    }
}
