import Foundation

/// Mirror of `OverlayState` in web/src/lib/types.ts — the snapshot the scorer publishes after every ball.
/// Every field is optional/defaulted so a newer scorer never breaks an older phone build.
struct OverlayState: Codable, Equatable {
    struct Batter: Codable, Equatable {
        var name: String
        var runs: Int
        var balls: Int
    }

    struct Bowler: Codable, Equatable {
        var name: String
        var figures: String
        var overs: String
    }

    struct Highlight: Codable, Equatable {
        var id: Double
        var kind: String
        var text: String
    }

    var title: String?
    var status: String?
    var showOverlay: Bool?
    var banner: String?
    var battingShort: String?
    var battingName: String?
    var battingColor: String?
    var bowlingShort: String?
    var bowlingName: String?
    var bowlingColor: String?
    var innings: Int?
    var runs: Int?
    var wickets: Int?
    var overs: String?
    var oversLimit: Int?
    var crr: String?
    var target: Int?
    var equation: String?
    var rrr: String?
    var firstInnings: String?
    var striker: Batter?
    var nonStriker: Batter?
    var bowler: Bowler?
    var thisOver: [String]?
    var partnership: String?
    var highlight: Highlight?
    var result: String?
    var updatedAt: String?

    var scoreLine: String {
        "\(battingShort ?? "") \(runs ?? 0)/\(wickets ?? 0) (\(overs ?? "0.0"))"
    }
}

struct MatchSummary: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var status: String
    var updated_at: String?
    var state: OverlayState?
}
