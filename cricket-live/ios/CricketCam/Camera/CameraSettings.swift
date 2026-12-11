import AVFoundation
import Foundation

enum LensKind: String, Codable, CaseIterable, Identifiable {
    case ultraWide, wide, telephoto

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: return .builtInUltraWideCamera
        case .wide: return .builtInWideAngleCamera
        case .telephoto: return .builtInTelephotoCamera
        }
    }

    var label: String {
        switch self {
        case .ultraWide: return "0.5× Ultra Wide"
        case .wide: return "1× Main"
        case .telephoto: return "3× Telephoto"
        }
    }

    var short: String {
        switch self {
        case .ultraWide: return "0.5×"
        case .wide: return "1×"
        case .telephoto: return "3×"
        }
    }
}

enum ControlMode: String, Codable, CaseIterable, Identifiable {
    case auto, locked, manual
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .locked: return "Lock"
        case .manual: return "Manual"
        }
    }
}

enum StabilizationChoice: String, Codable, CaseIterable, Identifiable {
    case off, standard, cinematic, cinematicExtended
    var id: String { rawValue }

    var mode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        case .cinematicExtended: return .cinematicExtended
        }
    }

    var label: String {
        switch self {
        case .off: return "Off (tripod)"
        case .standard: return "Standard"
        case .cinematic: return "Cinematic"
        case .cinematicExtended: return "Extended"
        }
    }
}

/// Everything the camera panel controls. Persisted, so the locked lens and settings survive restarts.
struct CameraSettings: Codable, Equatable {
    // Lens
    var lens: LensKind = .wide
    var lensLocked = false
    var zoom: Double = 1.0 // digital crop: removes vignetting from clip-on lenses
    var rotate180 = false
    var mirror = false

    // Exposure
    var exposureMode: ControlMode = .auto
    var exposureBias: Float = 0
    var iso: Float = 100
    var shutter: Int = 500 // denominator: 1/500 s

    // White balance
    var whiteBalanceMode: ControlMode = .auto
    var temperature: Float = 5500
    var tint: Float = 0

    // Focus
    var focusMode: ControlMode = .auto
    var lensPosition: Float = 1.0
    var farFocusOnly = true

    var stabilization: StabilizationChoice = .standard

    private static let key = "cameraSettings.v1"

    static func load() -> CameraSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(CameraSettings.self, from: data) else { return CameraSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// Live values read back from the camera, shown in the panel and used to seed manual mode.
struct CameraReadout: Equatable {
    var iso: Float = 0
    var shutterSeconds: Double = 0
    var temperature: Float = 0
    var tint: Float = 0
    var lensPosition: Float = 0
    var exposureOffset: Float = 0

    var shutterText: String {
        guard shutterSeconds > 0 else { return "–" }
        return shutterSeconds >= 1 ? String(format: "%.1fs", shutterSeconds) : "1/\(Int((1 / shutterSeconds).rounded()))"
    }
}

/// Ranges of the active camera, for the sliders.
struct CameraCapabilities: Equatable {
    var minISO: Float = 50
    var maxISO: Float = 3200
    var minShutterSeconds: Double = 1.0 / 8000
    var maxShutterSeconds: Double = 1.0 / 30
    var minBias: Float = -3
    var maxBias: Float = 3
    var maxZoom: Double = 5
    var manualFocus = true
    var stabilization: [StabilizationChoice] = [.off, .standard]
    var activeFormat = ""

    func shutterChoices(fps: Int) -> [Int] {
        [25, 30, 50, 60, 100, 120, 250, 500, 1000, 2000, 4000, 8000].filter { d in
            let s = 1.0 / Double(d)
            return d >= fps && s >= minShutterSeconds && s <= maxShutterSeconds
        }
    }
}

enum ConditionPreset: String, CaseIterable, Identifiable {
    case allAuto, sunny, overcast, goldenHour, flood50, flood60

    var id: String { rawValue }

    var label: String {
        switch self {
        case .allAuto: return "Full Auto"
        case .sunny: return "Bright Sun"
        case .overcast: return "Overcast"
        case .goldenHour: return "Golden Hour"
        case .flood50: return "Floodlights 50Hz"
        case .flood60: return "Floodlights 60Hz"
        }
    }

    var icon: String {
        switch self {
        case .allAuto: return "a.circle"
        case .sunny: return "sun.max"
        case .overcast: return "cloud"
        case .goldenHour: return "sunset"
        case .flood50, .flood60: return "lightbulb.max"
        }
    }

    var help: String {
        switch self {
        case .allAuto: return "Camera decides everything."
        case .sunny: return "Slightly darker exposure to keep whites (kits, ball) from blowing out; daylight colour."
        case .overcast: return "Brighter exposure, cooler colour lock."
        case .goldenHour: return "Locks colour so the warm light doesn't drift as the sun drops."
        case .flood50: return "Shutter locked at 1/100 s to stop flicker from lights on 50 Hz mains (Pakistan, UK, Europe, Australia). Use 25 or 50 fps."
        case .flood60: return "Shutter locked at 1/120 s to stop flicker on 60 Hz mains (USA, Canada…). Use 30 or 60 fps."
        }
    }

    func apply(to s: inout CameraSettings, readout: CameraReadout, caps: CameraCapabilities) {
        switch self {
        case .allAuto:
            s.exposureMode = .auto
            s.exposureBias = 0
            s.whiteBalanceMode = .auto
            s.focusMode = .auto
        case .sunny:
            s.exposureMode = .auto
            s.exposureBias = -0.3
            s.whiteBalanceMode = .manual
            s.temperature = 5600
            s.tint = 0
        case .overcast:
            s.exposureMode = .auto
            s.exposureBias = 0.3
            s.whiteBalanceMode = .manual
            s.temperature = 6500
            s.tint = 0
        case .goldenHour:
            s.exposureMode = .auto
            s.exposureBias = -0.3
            s.whiteBalanceMode = .manual
            s.temperature = 5200
            s.tint = 0
        case .flood50, .flood60:
            let denominator = self == .flood50 ? 100 : 120
            // Keep the same overall brightness: move the exposure into ISO.
            var iso = readout.iso
            if readout.shutterSeconds > 0 { iso = readout.iso * Float(readout.shutterSeconds * Double(denominator)) }
            s.exposureMode = .manual
            s.shutter = denominator
            s.iso = min(max(iso, caps.minISO), caps.maxISO)
            s.whiteBalanceMode = .manual
            s.temperature = 5000
            s.tint = 0
        }
    }
}
