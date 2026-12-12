import AVFoundation
import UIKit

/// Caption phrases at one moment (times are output seconds: what you heard, in hearing order).
struct CaptionSnapshot: Equatable {
    struct Word: Equatable {
        let text: String
        let stable: Bool
    }

    struct Segment: Equatable {
        let id: UInt64
        let final: Bool
        let updated: Double
        let words: [Word]
    }

    let segments: [Segment]

    static let empty = CaptionSnapshot(segments: [])
}

/// Recogniser results as caption phrases. Final results become finished phrases; the latest
/// tentative result is the phrase in progress. A word of the phrase in progress is revealed once
/// it has stopped changing for `stableSeconds` (after the words before it), and stays revealed,
/// with its latest spelling, so word-by-word captions grow without flickering.
struct CaptionTranscript {
    static let stableSeconds = 0.25
    /// Finished phrases are kept this long (the longest "phrases stay for" setting is 15 s).
    static let keepSeconds = 20.0

    private(set) var finals: [CaptionSnapshot.Segment] = []
    private var words: [String] = []
    private var changedAt: [Double] = []
    private var revealed = 0
    private var nextID: UInt64 = 1

    var isEmpty: Bool { finals.isEmpty && words.isEmpty }

    mutating func apply(text: String, isFinal: Bool, now: Double) {
        let incoming = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if isFinal {
            if !incoming.isEmpty {
                finals.append(CaptionSnapshot.Segment(id: nextID, final: true, updated: now,
                                                      words: incoming.map { .init(text: $0, stable: true) }))
                nextID += 1
            }
            // A final result can cover only the start of the phrase in progress: keep the rest.
            let shared = Self.sharedPrefix(incoming, words)
            if shared == incoming.count {
                words.removeFirst(shared)
                changedAt.removeFirst(shared)
                revealed = max(0, revealed - shared)
            } else {
                words = []
                changedAt = []
                revealed = 0
            }
        } else {
            changedAt = incoming.indices.map { i in
                i < words.count && Self.key(words[i]) == Self.key(incoming[i]) ? changedAt[i] : now
            }
            words = incoming
            revealed = min(revealed, words.count)
        }
        advance(now: now)
    }

    /// Reveals words of the phrase in progress that have settled, and drops old phrases.
    mutating func advance(now: Double) {
        while revealed < words.count, now - changedAt[revealed] >= Self.stableSeconds { revealed += 1 }
        finals.removeAll { now - $0.updated > Self.keepSeconds }
        if finals.count > 40 { finals.removeFirst(finals.count - 40) }
    }

    mutating func clear() {
        finals = []
        words = []
        changedAt = []
        revealed = 0
    }

    var snapshot: CaptionSnapshot {
        var segments = finals
        if !words.isEmpty {
            segments.append(CaptionSnapshot.Segment(id: nextID, final: false, updated: changedAt.max() ?? 0,
                                                    words: words.indices.map { .init(text: words[$0], stable: $0 < revealed) }))
        }
        return CaptionSnapshot(segments: segments)
    }

    /// Comparison key: case and punctuation don't count as a change ("hello" -> "Hello,").
    static func key(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }

    private static func sharedPrefix(_ a: [String], _ b: [String]) -> Int {
        var n = 0
        while n < a.count, n < b.count, key(a[n]) == key(b[n]) { n += 1 }
        return n
    }
}

/// Chooses what to show: finished phrases stay for `persistence` seconds; in word-by-word mode
/// the phrase being recognised shows each word once it has stopped changing. Caption inaccuracy
/// (0...1) then turns that share of words into sound-alikes (see `Mishearing`).
enum CaptionComposer {
    static func blocks(_ snapshot: CaptionSnapshot, mode: CaptionMode, persistence: Double, now: Double,
                       inaccuracy: Double = 0) -> [String] {
        var out: [String] = []
        for segment in snapshot.segments {
            let words: [String]
            if segment.final {
                guard now - segment.updated <= persistence else { continue }
                words = segment.words.map(\.text)
            } else {
                guard mode == .wordByWord else { continue }
                words = Array(segment.words.prefix { $0.stable }.map(\.text))
            }
            if !words.isEmpty {
                let phrase = words.joined(separator: " ")
                out.append(inaccuracy > 0 ? Mishearing.shared.phrase(phrase, inaccuracy: inaccuracy) : phrase)
            }
        }
        return out
    }
}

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
