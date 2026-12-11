import UIKit

/// Draws the broadcast scorebar onto a transparent 1920×1080 canvas.
/// Same layout as web/src/components/ScoreBar.tsx + styles.css (".sb-*"), so the scorer's preview matches the stream.
enum ScoreBarRenderer {
    static let canvas = CGSize(width: 1920, height: 1080)

    private static let barColor = UIColor(red: 11 / 255, green: 18 / 255, blue: 32 / 255, alpha: 0.94)
    private static let stripColor = UIColor(red: 11 / 255, green: 18 / 255, blue: 32 / 255, alpha: 0.92)
    private static let light = UIColor(red: 0.80, green: 0.84, blue: 0.88, alpha: 1) // #cbd5e1
    private static let muted = UIColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 1) // #94a3b8

    static func render(_ s: OverlayState, popup: OverlayState.Highlight?) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvas, format: format)
        let image = renderer.image { ctx in
            draw(s, popup: popup, in: ctx.cgContext)
        }
        return image.cgImage
    }

    private static func draw(_ s: OverlayState, popup: OverlayState.Highlight?, in cg: CGContext) {
        let bar = CGRect(x: 60, y: 940, width: 1800, height: 100)

        // Shadow + bar background
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: 8), blur: 30, color: UIColor.black.withAlphaComponent(0.35).cgColor)
        barColor.setFill()
        UIBezierPath(roundedRect: bar, cornerRadius: 14).fill()
        cg.restoreGState()

        cg.saveGState()
        UIBezierPath(roundedRect: bar, cornerRadius: 14).addClip()

        // 1. Team + score
        let team = CGRect(x: 60, y: 940, width: 300, height: 100)
        UIColor(hex: s.battingColor ?? "#0f766e").setFill()
        UIRectFill(team)
        text(s.battingShort ?? "", font: .systemFont(ofSize: 36, weight: .heavy), color: .white,
             in: team.insetBy(dx: 24, dy: 0), align: .left, kern: 1)
        text("\(s.runs ?? 0)-\(s.wickets ?? 0)", font: .monospacedDigitSystemFont(ofSize: 50, weight: .heavy), color: .white,
             in: team.insetBy(dx: 24, dy: 0), align: .right)

        // 2. Overs
        let overs = CGRect(x: 360, y: 940, width: 170, height: 100)
        UIColor.white.withAlphaComponent(0.06).setFill()
        UIRectFill(overs)
        text(s.overs ?? "0.0", font: .monospacedDigitSystemFont(ofSize: 40, weight: .heavy), color: .white,
             in: CGRect(x: 360, y: 952, width: 170, height: 46), align: .center)
        text("OVERS (\(s.oversLimit ?? 0))", font: .systemFont(ofSize: 17, weight: .semibold), color: light,
             in: CGRect(x: 360, y: 998, width: 170, height: 26), align: .center, kern: 1)

        // 3. Batters
        let batRows = [CGRect(x: 554, y: 952, width: 512, height: 36), CGRect(x: 554, y: 992, width: 512, height: 36)]
        for (i, b) in [s.striker, s.nonStriker].enumerated() {
            guard let b else { continue }
            let onStrike = i == 0
            let figs = figures(main: "\(b.runs)", sub: " (\(b.balls))", mainSize: 30, subSize: 22)
            let figsWidth = figs.size().width
            figs.draw(at: CGPoint(x: batRows[i].maxX - figsWidth, y: batRows[i].midY - figs.size().height / 2))
            let nameFont = UIFont.systemFont(ofSize: 30, weight: onStrike ? .bold : .regular)
            text((onStrike ? "▸ " : "") + b.name, font: nameFont, color: onStrike ? .white : light,
                 in: CGRect(x: batRows[i].minX, y: batRows[i].minY, width: min(360, batRows[i].width - figsWidth - 16), height: 36),
                 align: .left)
        }
        divider(x: 1090, cg: cg)

        // 4. Bowler + this over
        if let bw = s.bowler {
            let line = CGRect(x: 1110, y: 953, width: 430, height: 34)
            let figs = figures(main: bw.figures, sub: " (\(bw.overs))", mainSize: 28, subSize: 22)
            let fw = figs.size().width
            figs.draw(at: CGPoint(x: line.maxX - fw, y: line.midY - figs.size().height / 2))
            text(bw.name, font: .systemFont(ofSize: 28, weight: .regular), color: .white,
                 in: CGRect(x: line.minX, y: line.minY, width: line.width - fw - 12, height: line.height), align: .left)
        }
        var chipX: CGFloat = 1110
        for ball in (s.thisOver ?? []).suffix(8) {
            let label = ball == "0" ? "•" : ball
            let font = UIFont.systemFont(ofSize: 18, weight: .heavy)
            let w = max(34, (label as NSString).size(withAttributes: [.font: font]).width + 12)
            let chip = CGRect(x: chipX, y: 993, width: w, height: 34)
            ballColor(ball).setFill()
            UIBezierPath(roundedRect: chip, cornerRadius: 17).fill()
            text(label, font: font, color: ball == "0" ? light : .white, in: chip, align: .center)
            chipX += w + 6
        }
        divider(x: 1560, cg: cg)

        // 5. Info: vs / CRR / target
        UIColor(hex: s.bowlingColor ?? "#b91c1c").setFill()
        UIRectFill(CGRect(x: 1560, y: 940, width: 8, height: 100))
        let info = CGRect(x: 1568, y: 940, width: 292, height: 100)
        let showTarget = s.target != nil && s.innings == 2
        let top: CGFloat = showTarget ? 949 : 960
        text("vs \(s.bowlingShort ?? "")", font: .systemFont(ofSize: 17, weight: .semibold), color: light,
             in: CGRect(x: info.minX, y: top, width: info.width, height: 21), align: .center, kern: 1)
        text("CRR \(s.crr ?? "0.00")", font: .monospacedDigitSystemFont(ofSize: 30, weight: .heavy), color: .white,
             in: CGRect(x: info.minX, y: top + 23, width: info.width, height: 36), align: .center)
        if showTarget, let t = s.target {
            text("TARGET \(t)", font: .systemFont(ofSize: 17, weight: .semibold), color: light,
                 in: CGRect(x: info.minX, y: top + 61, width: info.width, height: 21), align: .center, kern: 1)
        }
        cg.restoreGState()

        // Strip above the bar: banner / result / chase equation (+ first-innings score)
        var main: String? = s.banner ?? s.result
        if main == nil, let eq = s.equation {
            main = [eq, s.rrr.map { "RRR \($0)" }].compactMap { $0 }.joined(separator: "  •  ")
        }
        let sub = (s.result == nil) ? s.firstInnings : nil
        if main != nil || sub != nil {
            let strip = NSMutableAttributedString()
            if let sub {
                strip.append(NSAttributedString(string: sub, attributes: [.font: UIFont.systemFont(ofSize: 25, weight: .semibold), .foregroundColor: muted]))
                if main != nil { strip.append(NSAttributedString(string: "   ", attributes: [.font: UIFont.systemFont(ofSize: 25)])) }
            }
            if let main {
                strip.append(NSAttributedString(string: main, attributes: [.font: UIFont.systemFont(ofSize: 25, weight: .bold), .foregroundColor: UIColor.white]))
            }
            let size = strip.size()
            let rect = CGRect(x: 60, y: 886, width: min(1800, size.width + 44), height: 46)
            stripColor.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
            strip.draw(at: CGPoint(x: rect.minX + 22, y: rect.midY - size.height / 2))
        }

        // Highlight popup (FOUR!, SIX!, WICKET!, milestones, result)
        if let popup {
            let font = UIFont.systemFont(ofSize: popup.kind == "wicket" ? 44 : 54, weight: .black)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
            let size = (popup.text as NSString).size(withAttributes: attrs)
            let width = min(1800, size.width + 88)
            let rect = CGRect(x: 960 - width / 2, y: 866 - (size.height + 24), width: width, height: size.height + 24)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 10), blur: 40, color: UIColor.black.withAlphaComponent(0.4).cgColor)
            popupColor(popup.kind).setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 16).fill()
            cg.restoreGState()
            text(popup.text, font: font, color: .white, in: rect.insetBy(dx: 44, dy: 0), align: .center)
        }
    }

    // MARK: - Helpers

    private static func divider(x: CGFloat, cg: CGContext) {
        UIColor.white.withAlphaComponent(0.1).setFill()
        UIRectFill(CGRect(x: x - 2, y: 940, width: 2, height: 100))
    }

    private static func figures(main: String, sub: String, mainSize: CGFloat, subSize: CGFloat) -> NSAttributedString {
        let s = NSMutableAttributedString(string: main, attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: mainSize, weight: .bold), .foregroundColor: UIColor.white,
        ])
        s.append(NSAttributedString(string: sub, attributes: [
            .font: UIFont.monospacedDigitSystemFont(ofSize: subSize, weight: .medium), .foregroundColor: muted,
        ]))
        return s
    }

    private static func text(_ string: String, font: UIFont, color: UIColor, in rect: CGRect, align: NSTextAlignment, kern: CGFloat = 0) {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if kern != 0 { attrs[.kern] = kern }
        let fitted = fit(string, attrs: attrs, width: rect.width)
        let size = (fitted as NSString).size(withAttributes: attrs)
        let x: CGFloat
        switch align {
        case .right: x = rect.maxX - size.width
        case .center: x = rect.midX - size.width / 2
        default: x = rect.minX
        }
        (fitted as NSString).draw(at: CGPoint(x: x, y: rect.midY - size.height / 2), withAttributes: attrs)
    }

    /// Truncates with "…" so long names never spill into the next box.
    private static func fit(_ string: String, attrs: [NSAttributedString.Key: Any], width: CGFloat) -> String {
        if (string as NSString).size(withAttributes: attrs).width <= width { return string }
        var chars = Array(string)
        while !chars.isEmpty {
            chars.removeLast()
            let candidate = String(chars).trimmingCharacters(in: .whitespaces) + "…"
            if (candidate as NSString).size(withAttributes: attrs).width <= width { return candidate }
        }
        return ""
    }

    private static func ballColor(_ b: String) -> UIColor {
        if b.contains("W") { return UIColor(hex: "#dc2626") }
        if b == "6" { return UIColor(hex: "#7c3aed") }
        if b == "4" { return UIColor(hex: "#16a34a") }
        if b.contains("wd") || b.contains("nb") || b.hasSuffix("b") { return UIColor(hex: "#d97706") }
        if b == "0" { return UIColor.white.withAlphaComponent(0.1) }
        return UIColor.white.withAlphaComponent(0.14)
    }

    private static func popupColor(_ kind: String) -> UIColor {
        switch kind {
        case "four": return UIColor(hex: "#16a34a")
        case "six": return UIColor(hex: "#7c3aed")
        case "wicket": return UIColor(hex: "#dc2626")
        default: return UIColor(hex: "#ca8a04")
        }
    }
}

extension UIColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }
}
