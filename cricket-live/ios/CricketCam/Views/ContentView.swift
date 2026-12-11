import AVFoundation
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showCameraPanel = false
    @State private var showSettings = false
    @State private var showMatches = false
    @State private var confirmStop = false
    @State private var focusMarker: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let full = CGRect(origin: .zero, size: geo.size)
            let video = AVMakeRect(aspectRatio: CGSize(width: 16, height: 9), insideRect: full)
            ZStack(alignment: .topLeading) {
                Color.black
                PreviewView(engine: model.engine)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { value in
                        tap(at: value.location, video: video)
                    })

                if let p = focusMarker {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.yellow, lineWidth: 2)
                        .frame(width: 70, height: 70)
                        .position(p)
                        .allowsHitTesting(false)
                }

                topBar(video: video)

                // Controls live in the black bar to the right of the 16:9 picture.
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showCameraPanel {
                        CameraPanel(close: { withAnimation { showCameraPanel = false } })
                            .frame(width: 370)
                            .transition(.move(edge: .trailing))
                    }
                    toolbar
                        .frame(width: max(76, geo.size.width - video.maxX))
                }
            }
        }
        .ignoresSafeArea()
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(model) }
        .sheet(isPresented: $showMatches) { MatchPickerView().environmentObject(model) }
        .confirmationDialog("End the live stream?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop streaming", role: .destructive) { model.stopLive() }
        }
        .alert("CricketCam", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
        .overlay {
            if model.permissionDenied {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash").font(.largeTitle)
                    Text("Camera access is off").font(.headline)
                    Text("Settings → Privacy & Security → Camera → turn on CricketCam (and Microphone).")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                .padding(30)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    // MARK: - Tap to focus

    private func tap(at location: CGPoint, video: CGRect) {
        guard video.contains(location), !showCameraPanel else {
            if showCameraPanel { withAnimation { showCameraPanel = false } }
            return
        }
        let p = CGPoint(x: (location.x - video.minX) / video.width, y: (location.y - video.minY) / video.height)
        model.focus(atVisible: p)
        focusMarker = location
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if focusMarker == location { focusMarker = nil }
        }
    }

    // MARK: - HUD

    private func topBar(video: CGRect) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                LiveBadge(state: model.publishState, stats: model.stats)
                cameraInfo
                if model.thermal == .serious || model.thermal == .critical {
                    Label(model.thermal == .critical ? "Phone overheating — shade it or lower bitrate" : "Phone getting hot",
                          systemImage: "thermometer.sun.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.orange.opacity(0.9), in: Capsule())
                }
            }
            Spacer()
            Button { showMatches = true } label: {
                HStack(spacing: 6) {
                    Circle().fill(feedColor).frame(width: 8, height: 8)
                    Text(model.score.map(\.scoreLine) ?? model.feedStatus.label)
                        .font(.caption.monospacedDigit().bold())
                        .lineLimit(1)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(width: video.width)
        .offset(x: video.minX, y: video.minY)
    }

    private var cameraInfo: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: model.camera.lensLocked ? "lock.fill" : "camera.aperture")
                Text(model.camera.lens.short)
                if model.camera.zoom > 1.01 { Text(String(format: "· crop %.1f×", model.camera.zoom)) }
            }
            Text("ISO \(Int(model.readout.iso)) · \(model.readout.shutterText) · \(Int(model.readout.temperature))K")
                .monospacedDigit()
            AudioMeter(level: model.audioLevel, muted: model.muted)
        }
        .font(.caption2.bold())
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.black.opacity(0.5), in: Capsule())
    }

    private var feedColor: Color {
        switch model.feedStatus {
        case .live: return .green
        case .polling: return .yellow
        case .connecting: return .blue
        default: return .red
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        VStack(spacing: 16) {
            ToolButton(icon: "slider.horizontal.3", label: "Camera", active: showCameraPanel) {
                withAnimation(.easeOut(duration: 0.2)) { showCameraPanel.toggle() }
            }
            ToolButton(icon: "sportscourt", label: "Match") { showMatches = true }
            Spacer(minLength: 0)
            GoLiveButton(state: model.publishState) {
                if model.isStreaming { confirmStop = true } else { model.goLive() }
            }
            Spacer(minLength: 0)
            ToolButton(icon: model.muted ? "mic.slash.fill" : "mic.fill", label: model.muted ? "Muted" : "Mic", active: model.muted) {
                model.muted.toggle()
            }
            ToolButton(icon: model.overlayHidden ? "rectangle.slash" : "rectangle.bottomthird.inset.filled",
                       label: model.overlayHidden ? "Bar off" : "Bar", active: model.overlayHidden) {
                model.overlayHidden.toggle()
            }
            ToolButton(icon: "gearshape", label: "Settings") { showSettings = true }
        }
        .padding(.vertical, 14)
        .frame(maxHeight: .infinity)
        .background(Color.black)
    }
}

// MARK: - Small components

struct ToolButton: View {
    let icon: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                Text(label).font(.system(size: 9, weight: .semibold))
            }
            .frame(width: 56, height: 46)
            .foregroundStyle(active ? Color.yellow : Color.white)
        }
        .buttonStyle(.plain)
    }
}

struct GoLiveButton: View {
    let state: RTMPPublisher.State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(Color.white, lineWidth: 3).frame(width: 62, height: 62)
                if state == .idle {
                    Circle().fill(Color.red).frame(width: 50, height: 50)
                    Text("GO\nLIVE").font(.system(size: 11, weight: .heavy)).multilineTextAlignment(.center)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 26, height: 26)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct LiveBadge: View {
    let state: RTMPPublisher.State
    let stats: StreamStats

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .idle:
                pill("PREVIEW", color: .gray)
            case .connecting:
                pill("CONNECTING…", color: .blue)
            case .live:
                pill("● LIVE", color: .red)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(elapsed(now: ctx.date)).monospacedDigit()
                }
                Text("\(String(format: "%.1f", Double(stats.kbps) / 1000)) Mbps · \(stats.fps) fps")
                    .monospacedDigit()
                if stats.dropped > 0 { Text("drop \(stats.dropped)").foregroundStyle(.orange) }
            case .reconnecting(let attempt, let reason):
                pill("RECONNECTING (\(attempt))", color: .orange)
                Text(reason).lineLimit(1).frame(maxWidth: 320, alignment: .leading)
            }
        }
        .font(.caption.bold())
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.black.opacity(0.55), in: Capsule())
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color, in: Capsule())
    }

    private func elapsed(now: Date) -> String {
        guard let since = stats.liveSince else { return "00:00" }
        let s = Int(now.timeIntervalSince(since))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

struct AudioMeter: View {
    let level: Float
    let muted: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.2))
            Capsule().fill(muted ? Color.gray : (level > 0.9 ? Color.red : Color.green))
                .frame(width: CGFloat(min(1, muted ? 0 : level)) * 44)
        }
        .frame(width: 44, height: 5)
    }
}
