import AVFoundation
import SwiftUI
import UIKit

/// Shows the *composited* frames — exactly what YouTube receives, scorebar included.
struct PreviewView: UIViewRepresentable {
    let engine: StreamEngine

    func makeUIView(context: Context) -> DisplayView {
        let view = DisplayView()
        view.backgroundColor = .black
        view.displayLayer.videoGravity = .resizeAspect
        engine.attach(displayLayer: view.displayLayer)
        return view
    }

    func updateUIView(_ uiView: DisplayView, context: Context) {}
}

final class DisplayView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}
