import AVFoundation
import SwiftUI
import UIKit

/// Picture (or an audio-only placeholder) with the caption overlay on top.
struct VideoArea: UIViewRepresentable {
    @Environment(PlayerController.self) private var controller

    func makeUIView(context: Context) -> VideoContainerView {
        let view = VideoContainerView()
        view.playerView.playerLayer.player = controller.video.player
        return view
    }

    func updateUIView(_ view: VideoContainerView, context: Context) {
        view.hasVideo = controller.hasVideo
        view.captions.blocks = controller.settings.captionsEnabled ? controller.captionBlocks : []
        view.captions.style = controller.settings.captionStyle
        view.captions.displaySize = controller.hasVideo ? controller.videoSize : .zero
        view.placeholderTitle = controller.current?.title ?? ""
    }
}

final class VideoContainerView: UIView {
    let playerView = PlayerLayerView()
    let captions = CaptionOverlayView()
    private let placeholder = UILabel()
    private let icon = UIImageView(image: UIImage(systemName: "waveform"))

    var hasVideo = false { didSet { updatePlaceholder() } }
    var placeholderTitle = "" { didSet { placeholder.text = placeholderTitle } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false // taps are handled by SwiftUI (show controls, full screen)
        playerView.playerLayer.videoGravity = .resizeAspect
        playerView.isAccessibilityElement = true
        playerView.accessibilityLabel = "Video"
        placeholder.textColor = UIColor(white: 0.75, alpha: 1)
        placeholder.font = .preferredFont(forTextStyle: .headline)
        placeholder.textAlignment = .center
        placeholder.numberOfLines = 2
        icon.tintColor = Theme.signalUI
        icon.contentMode = .scaleAspectFit
        for v in [playerView, icon, placeholder, captions] as [UIView] { addSubview(v) }
        updatePlaceholder()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerView.frame = bounds
        captions.frame = bounds
        let side = min(bounds.width, bounds.height) * 0.22
        icon.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side * 0.9, width: side, height: side)
        placeholder.frame = CGRect(x: 16, y: icon.frame.maxY + 8, width: bounds.width - 32, height: 48)
    }

    private func updatePlaceholder() {
        playerView.isHidden = !hasVideo
        icon.isHidden = hasVideo
        placeholder.isHidden = hasVideo
    }
}
