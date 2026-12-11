import SwiftUI

/// Slide-in camera controls: lens + lock, condition presets, exposure, white balance, focus, stabilisation.
struct CameraPanel: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void

    var body: some View {
        let s = model.camera
        let caps = model.caps
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Camera").font(.title3.bold())
                    Spacer()
                    Text(caps.activeFormat).font(.caption2).foregroundStyle(.secondary)
                    Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }

                lensSection(s, caps)
                presetSection
                exposureSection(s, caps)
                whiteBalanceSection(s)
                focusSection(s, caps)

                section("Stabilisation") {
                    Picker("", selection: model.binding(\.stabilization)) {
                        ForEach(caps.stabilization) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    hint("Tripod: Off. Handheld or windy: Standard/Cinematic (adds a little delay).")
                }
            }
            .padding(16)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: Lens

    private func lensSection(_ s: CameraSettings, _ caps: CameraCapabilities) -> some View {
        section("Lens") {
            Picker("", selection: Binding(get: { s.lens }, set: { lens in model.updateCamera { $0.lens = lens } })) {
                ForEach(model.lenses) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(s.lensLocked || model.isStreaming)

            Toggle(isOn: model.binding(\.lensLocked)) {
                Label(s.lensLocked ? "Lens locked" : "Lock this lens", systemImage: s.lensLocked ? "lock.fill" : "lock.open")
                    .font(.subheadline.bold())
            }
            .tint(.yellow)
            hint("Uses one physical camera only — iOS can never auto-switch lenses behind your clip-on telephoto. Locked settings are remembered.")

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Crop / zoom")
                    Spacer()
                    Text(String(format: "%.2f×", s.zoom)).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: model.binding(\.zoom), in: 1...max(1.01, caps.maxZoom))
                    .disabled(s.lensLocked)
                hint("Clip-on lens shows dark corners? Crop in until they disappear (1.2–1.6× is typical).")
            }

            HStack {
                Toggle("Rotate 180°", isOn: model.binding(\.rotate180)).disabled(s.lensLocked)
                Toggle("Mirror", isOn: model.binding(\.mirror)).disabled(s.lensLocked)
            }
            .font(.subheadline)
            hint("Some telephoto clip-ons flip the picture — fix it here.")
        }
    }

    // MARK: Presets

    private var presetSection: some View {
        section("Conditions") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(ConditionPreset.allCases) { preset in
                    Button {
                        model.applyPreset(preset)
                    } label: {
                        Label(preset.label, systemImage: preset.icon)
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            hint("Starting points — fine-tune below. Floodlights: pick 25/50 fps (50 Hz) or 30/60 fps (60 Hz) in Settings too.")
        }
    }

    // MARK: Exposure

    private func exposureSection(_ s: CameraSettings, _ caps: CameraCapabilities) -> some View {
        section("Exposure") {
            modePicker(s.exposureMode, set: model.setExposureMode)
            switch s.exposureMode {
            case .auto:
                labeledSlider("Brightness (EV)", value: String(format: "%+.1f", s.exposureBias)) {
                    Slider(value: model.binding(\.exposureBias), in: max(-3, caps.minBias)...min(3, caps.maxBias), step: 0.1)
                }
                hint("Bright sun on white kits: −0.3 to −0.7 keeps detail.")
            case .locked:
                hint("Exposure frozen at ISO \(Int(model.readout.iso)), \(model.readout.shutterText).")
            case .manual:
                labeledSlider("ISO", value: "\(Int(s.iso))") {
                    Slider(value: model.binding(\.iso), in: caps.minISO...max(caps.minISO + 1, caps.maxISO))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shutter")
                    Picker("", selection: model.binding(\.shutter)) {
                        ForEach(caps.shutterChoices(fps: model.stream.fps), id: \.self) { Text("1/\($0)").tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                hint("1/250–1/500 freezes bat and ball; keep ISO low for a clean picture. Meter: \(String(format: "%+.1f", model.readout.exposureOffset)) EV")
            }
        }
    }

    // MARK: White balance

    private func whiteBalanceSection(_ s: CameraSettings) -> some View {
        section("White balance") {
            modePicker(s.whiteBalanceMode, set: model.setWhiteBalanceMode)
            if s.whiteBalanceMode == .manual {
                labeledSlider("Temperature", value: "\(Int(s.temperature))K") {
                    Slider(value: model.binding(\.temperature), in: 2500...9000, step: 50)
                }
                labeledSlider("Tint", value: String(format: "%+.0f", s.tint)) {
                    Slider(value: model.binding(\.tint), in: -50...50, step: 1)
                }
                HStack {
                    ForEach([3200, 4500, 5600, 6500], id: \.self) { k in
                        Button(Self.kelvinName(k)) { model.updateCamera { $0.temperature = Float(k); $0.tint = 0 } }
                            .font(.caption.bold())
                            .buttonStyle(.bordered)
                    }
                }
            } else {
                hint("Now: \(Int(model.readout.temperature))K. Lock it once the grass looks right so colours don't shift between shots.")
            }
        }
    }

    // MARK: Focus

    private func focusSection(_ s: CameraSettings, _ caps: CameraCapabilities) -> some View {
        section("Focus") {
            modePicker(s.focusMode, set: model.setFocusMode)
            switch s.focusMode {
            case .auto:
                Toggle("Far subjects only", isOn: model.binding(\.farFocusOnly)).font(.subheadline)
                hint("Tap the picture to focus/expose there. Far-only stops hunting on things close to the lens.")
            case .locked:
                hint("Focus frozen. Tap won't refocus.")
            case .manual:
                labeledSlider("Distance", value: String(format: "%.2f", s.lensPosition)) {
                    Slider(value: model.binding(\.lensPosition), in: 0...1)
                }
                HStack {
                    Button("Infinity") { model.updateCamera { $0.lensPosition = 1 } }
                    Button("Use current") { model.updateCamera { $0.lensPosition = model.readout.lensPosition } }
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)
                .disabled(!caps.manualFocus)
                hint("With a 22× clip-on the action is far away: set near 1.0, check focus on the stumps, then leave it.")
            }
        }
    }

    // MARK: Helpers

    private static func kelvinName(_ k: Int) -> String {
        switch k {
        case 3200: return "Tungsten"
        case 4500: return "Flood"
        case 5600: return "Sun"
        default: return "Cloud"
        }
    }

    private func modePicker(_ mode: ControlMode, set: @escaping (ControlMode) -> Void) -> some View {
        Picker("", selection: Binding(get: { mode }, set: set)) {
            ForEach(ControlMode.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func labeledSlider<S: View>(_ label: String, value: String, @ViewBuilder slider: () -> S) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            slider()
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
