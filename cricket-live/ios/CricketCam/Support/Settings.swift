import CoreGraphics
import Foundation
import Security

enum Resolution: String, Codable, CaseIterable, Identifiable {
    case p1080, p720
    var id: String { rawValue }
    var size: CGSize { self == .p1080 ? CGSize(width: 1920, height: 1080) : CGSize(width: 1280, height: 720) }
    var label: String { self == .p1080 ? "1080p" : "720p" }
}

struct StreamConfig: Codable, Equatable {
    static let youtubeRTMPS = "rtmps://a.rtmps.youtube.com:443/live2"
    static let youtubeRTMP = "rtmp://a.rtmp.youtube.com/live2"

    var serverURL = StreamConfig.youtubeRTMPS
    var bitrateKbps = 6000
    var fps = 30
    var resolution: Resolution = .p1080
    var audioEnabled = true

    private static let key = "streamConfig.v1"

    static func load() -> StreamConfig {
        guard let d = UserDefaults.standard.data(forKey: key), let c = try? JSONDecoder().decode(StreamConfig.self, from: d) else {
            return StreamConfig()
        }
        return c
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

/// Where the phone reads the score from. Prefilled from Info.plist (SupabaseURL / SupabaseAnonKey) if set there.
struct FeedConfig: Codable, Equatable {
    var supabaseURL = ""
    var anonKey = ""
    var matchId: String?
    var matchTitle: String?

    private static let key = "feedConfig.v1"

    static func load() -> FeedConfig {
        if let d = UserDefaults.standard.data(forKey: key), let c = try? JSONDecoder().decode(FeedConfig.self, from: d) {
            return c
        }
        var c = FeedConfig()
        c.supabaseURL = (Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String) ?? ""
        c.anonKey = (Bundle.main.object(forInfoDictionaryKey: "SupabaseAnonKey") as? String) ?? ""
        return c
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

/// The YouTube stream key is a password — keep it in the Keychain, not UserDefaults.
enum Keychain {
    private static let service = "CricketCam"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
