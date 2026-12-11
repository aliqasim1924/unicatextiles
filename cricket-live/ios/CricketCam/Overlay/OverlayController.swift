import CoreGraphics
import Foundation

/// Turns score snapshots into the overlay image the compositor burns into the video,
/// and shows each highlight popup (FOUR!, WICKET!…) for a few seconds, exactly once.
final class OverlayController: @unchecked Sendable {
    var onImage: (@Sendable (CGImage?) -> Void)?

    private let queue = DispatchQueue(label: "overlay.render", qos: .userInitiated)
    private var state: OverlayState?
    private var lastHighlightId: Double?
    private var popup: OverlayState.Highlight?
    private var popupGeneration = 0
    private var hiddenLocally = false
    private static let popupSeconds = 5.0

    /// `fresh` = first snapshot after picking a match: don't replay an old popup.
    func update(_ s: OverlayState?, fresh: Bool) {
        queue.async {
            self.state = s
            if let h = s?.highlight {
                if fresh {
                    self.lastHighlightId = h.id
                } else if self.lastHighlightId == nil || h.id > self.lastHighlightId! {
                    self.lastHighlightId = h.id
                    self.popup = h
                    self.popupGeneration += 1
                    let gen = self.popupGeneration
                    self.queue.asyncAfter(deadline: .now() + Self.popupSeconds) {
                        guard gen == self.popupGeneration else { return }
                        self.popup = nil
                        self.render()
                    }
                }
            }
            self.render()
        }
    }

    /// Lets the camera operator hide the bar on the phone (e.g. for a pitch-side shot) without the scorer.
    func setHidden(_ hidden: Bool) {
        queue.async {
            self.hiddenLocally = hidden
            self.render()
        }
    }

    private func render() {
        guard let s = state, s.showOverlay ?? true, !hiddenLocally else {
            onImage?(nil)
            return
        }
        onImage?(ScoreBarRenderer.render(s, popup: popup))
    }
}
