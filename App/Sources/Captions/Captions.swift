import AVFoundation
import UIKit

/// Draws captions into a CGContext with UIKit (top-left origin) coordinates. Shared by the
/// on-screen overlay and the burned-in recording so both show the same layout.
enum CaptionRenderer {
    /// Font sizes are defined for a 400-point-tall picture and scale with the picture.
    static let referenceHeight: CGFloat = 400

    static func draw(blocks: [String], style: CaptionStyle, in rect: CGRect, context: CGContext) {
        guard !blocks.isEmpty, rect.width > 20, rect.height > 20 else { return }
        let scale = max(0.6, rect.height / referenceHeight)
        let font = style.uiFont(scale: scale)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.textColor.uiColor]
        let maxWidth = rect.width * 0.9
        var lines: [String] = []
        for block in blocks { lines.append(contentsOf: wrap(block, width: maxWidth, attributes: attributes)) }
        lines = Array(lines.suffix(style.maxLines))

        let padH = font.pointSize * 0.35, padV = font.pointSize * 0.12
        let lineHeight = ceil(font.lineHeight + padV * 2)
        let total = lineHeight * CGFloat(lines.count)
        let margin = rect.height * 0.06
        var y: CGFloat
        switch style.position {
        case .top: y = rect.minY + margin
        case .middle: y = rect.midY - total / 2
        case .bottom: y = rect.maxY - margin - total
        }
        let background = style.backgroundColor.uiColor.withAlphaComponent(CGFloat(style.backgroundOpacity))
        UIGraphicsPushContext(context)
        for line in lines {
            let size = (line as NSString).size(withAttributes: attributes)
            let box = CGRect(x: rect.midX - size.width / 2 - padH, y: y, width: size.width + padH * 2, height: lineHeight)
            if style.backgroundOpacity > 0 {
                context.setFillColor(background.cgColor)
                context.addPath(UIBezierPath(roundedRect: box, cornerRadius: font.pointSize * 0.2).cgPath)
                context.fillPath()
            }
            (line as NSString).draw(at: CGPoint(x: box.minX + padH, y: y + padV), withAttributes: attributes)
            y += lineHeight
        }
        UIGraphicsPopContext()
    }

    static func wrap(_ text: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if !current.isEmpty && (candidate as NSString).size(withAttributes: attributes).width > width {
                lines.append(current)
                current = String(word)
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Rectangle the picture occupies inside `bounds` (aspect fit), or `bounds` without video.
    static func pictureRect(displaySize: CGSize, in bounds: CGRect) -> CGRect {
        guard displaySize.width > 0, displaySize.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: displaySize, insideRect: bounds)
    }
}

/// Transparent overlay that draws the current captions over the picture.
final class CaptionOverlayView: UIView {
    var blocks: [String] = [] { didSet { if blocks != oldValue { setNeedsDisplay() } } }
    var style = CaptionStyle() { didSet { if style != oldValue { setNeedsDisplay() } } }
    var displaySize = CGSize.zero { didSet { if displaySize != oldValue { setNeedsDisplay() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        CaptionRenderer.draw(blocks: blocks, style: style, in: CaptionRenderer.pictureRect(displaySize: displaySize, in: bounds), context: context)
        accessibilityLabel = blocks.joined(separator: " ")
    }
}
