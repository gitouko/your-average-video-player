import SwiftUI
import UIKit

/// Waveform strip: a whole-media overview on top and a zoomable detail view below, with the
/// playhead fixed in the middle. Dragging the detail is LiveScrub (audible while dragging,
/// holding still freezes); pinch zooms; long-press adds a marker; dragging near a loop edge
/// moves that edge; tapping or dragging the overview jumps.
struct WaveformPanel: UIViewRepresentable {
    @Environment(PlayerController.self) private var controller

    func makeUIView(context: Context) -> WaveformCanvas {
        let view = WaveformCanvas()
        view.controller = controller
        view.span = controller.settings.waveformSpan
        return view
    }

    func updateUIView(_ view: WaveformCanvas, context: Context) {
        // Read observed values so SwiftUI refreshes the view when they change.
        view.loop = (controller.loopStart, controller.loopEnd, controller.loopEnabled)
        view.markers = controller.markers
        view.channel = controller.channelMode
        view.decodedFraction = controller.decodeProgress
        view.mediaID = controller.current?.id
        // Redraw only when one of these changed: this runs whenever any setting changes.
        let signature = WaveformCanvas.Signature(loopStart: controller.loopStart, loopEnd: controller.loopEnd,
                                                 loopEnabled: controller.loopEnabled, markers: controller.markers,
                                                 channel: controller.channelMode, decoded: controller.decodeProgress,
                                                 media: controller.current?.id)
        if signature != view.lastSignature {
            view.lastSignature = signature
            view.setNeedsDisplay()
        }
    }
}

final class WaveformCanvas: UIView {
    struct Signature: Equatable {
        var loopStart: Double?, loopEnd: Double?, loopEnabled: Bool
        var markers: [Marker]
        var channel: ChannelMode
        var decoded: Double
        var media: UUID?
    }

    weak var controller: PlayerController?
    var lastSignature: Signature?
    var span: Double = 8
    var loop: (Double?, Double?, Bool) = (nil, nil, false)
    var markers: [Marker] = []
    var channel = ChannelMode.stereo
    var decodedFraction: Double = 1
    var mediaID: UUID? { didSet { if mediaID != oldValue { overviewCache = nil } } }

    private let overviewHeight: CGFloat = 22
    private var link: CADisplayLink?
    private var mins: [Float] = [], maxs: [Float] = []
    private var overviewCache: (width: Int, decoded: Double, mins: [Float], maxs: [Float])?
    private var lastDrawn: (position: Double, span: Double) = (-1, -1)

    private enum Drag { case none, scrub(start: Double), loopStart, loopEnd, overview }
    private var drag = Drag.none
    private var pinchStartSpan: Double = 8

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = Theme.surfaceUI
        contentMode = .redraw
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:))))
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        press.minimumPressDuration = 0.6
        addGestureRecognizer(press)
        isAccessibilityElement = true
        accessibilityLabel = "Waveform"
        accessibilityHint = "Drag to scrub through the audio. Swipe up or down to move 5 seconds."
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let proxy = LinkProxy(self)
        let l = CADisplayLink(target: proxy, selector: #selector(LinkProxy.tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private final class LinkProxy: NSObject {
        weak var view: WaveformCanvas?
        init(_ view: WaveformCanvas) { self.view = view }
        @objc func tick() { view?.frameTick() }
    }

    private func frameTick() {
        guard let clock = controller?.clock else { return }
        if abs(clock.position - lastDrawn.position) > 0.0005 || span != lastDrawn.span || decodedFraction < 1 { setNeedsDisplay() }
    }

    // MARK: Geometry

    private var detailRect: CGRect { CGRect(x: 0, y: overviewHeight + 4, width: bounds.width, height: bounds.height - overviewHeight - 4) }
    private var secondsPerPoint: Double { span / Double(max(1, bounds.width)) }

    private func detailTime(atX x: CGFloat) -> Double {
        (controller?.clock.position ?? 0) + Double(x - bounds.width / 2) * secondsPerPoint
    }

    private func detailX(for time: Double) -> CGFloat {
        bounds.width / 2 + CGFloat((time - (controller?.clock.position ?? 0)) / secondsPerPoint)
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let controller, let source = controller.source else {
            drawEmpty()
            return
        }
        let clock = controller.clock
        let position = clock.position, duration = max(clock.duration, 0.001)
        lastDrawn = (position, span)
        let channelIndex = channel == .left ? 0 : channel == .right ? 1 : -1
        let ch = source.channels == 1 ? 0 : channelIndex

        // Overview.
        let ov = CGRect(x: 0, y: 0, width: bounds.width, height: overviewHeight)
        let cols = max(1, Int(ov.width))
        if overviewCache == nil || overviewCache!.width != cols || overviewCache!.decoded != decodedFraction {
            var mn: [Float] = [], mx: [Float] = []
            source.waveform(channel: ch, start: 0, end: duration, columns: cols, mins: &mn, maxs: &mx)
            overviewCache = (cols, decodedFraction, mn, mx)
        }
        Theme.hairlineUI.setFill()
        ctx.fill(ov)
        drawColumns(ctx, rect: ov, mins: overviewCache!.mins, maxs: overviewCache!.maxs, count: cols, splitX: CGFloat(position / duration) * ov.width)
        if case let (a?, b?, enabled) = loop {
            Theme.signalUI.withAlphaComponent(enabled ? 0.3 : 0.12).setFill()
            ctx.fill(CGRect(x: CGFloat(a / duration) * ov.width, y: 0, width: CGFloat((b - a) / duration) * ov.width, height: ov.height))
        }
        Theme.markerUI.setFill()
        for m in markers { ctx.fill(CGRect(x: CGFloat(m.time / duration) * ov.width - 0.5, y: 0, width: 1, height: ov.height)) }
        let viewport = CGRect(x: CGFloat((position - span / 2) / duration) * ov.width, y: 0.5, width: max(2, CGFloat(span / duration) * ov.width), height: ov.height - 1)
        ctx.setStrokeColor(Theme.inkUI.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(viewport)

        // Detail.
        let d = detailRect
        let start = position - span / 2
        let columns = max(1, Int(d.width / 2))
        source.waveform(channel: ch, start: start, end: start + span, columns: columns, mins: &mins, maxs: &maxs)
        if case let (a?, b?, enabled) = loop {
            let x0 = detailX(for: a), x1 = detailX(for: b)
            Theme.signalUI.withAlphaComponent(enabled ? 0.2 : 0.08).setFill()
            ctx.fill(CGRect(x: x0, y: d.minY, width: x1 - x0, height: d.height))
            for x in [x0, x1] {
                ctx.setFillColor(Theme.signalUI.cgColor)
                ctx.fill(CGRect(x: x - 1, y: d.minY, width: 2, height: d.height))
                ctx.fill(CGRect(x: x - 6, y: d.minY, width: 12, height: 8))
            }
        }
        drawColumns(ctx, rect: d, mins: mins, maxs: maxs, count: columns, splitX: d.width / 2)

        // Time ticks.
        let tickStep = Format.tickStep(for: span)
        let font = UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.waveformUI]
        var t = (start / tickStep).rounded(.up) * tickStep
        while t < start + span {
            if t >= 0 && t <= duration {
                let x = detailX(for: t)
                ctx.setFillColor(Theme.waveformUI.withAlphaComponent(0.5).cgColor)
                ctx.fill(CGRect(x: x, y: d.maxY - 5, width: 1, height: 5))
                (Format.time(t, tenths: tickStep < 1) as NSString).draw(at: CGPoint(x: x + 2, y: d.maxY - 13), withAttributes: attrs)
            }
            t += tickStep
        }

        // Markers.
        let markerAttrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: Theme.markerUI]
        for m in markers where m.time >= start && m.time <= start + span {
            let x = detailX(for: m.time)
            ctx.setFillColor(Theme.markerUI.cgColor)
            ctx.fill(CGRect(x: x - 0.75, y: d.minY, width: 1.5, height: d.height))
            (m.name as NSString).draw(at: CGPoint(x: x + 3, y: d.minY + 2), withAttributes: markerAttrs)
        }

        // Media bounds and playhead.
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.25).cgColor)
        if start < 0 { ctx.fill(CGRect(x: 0, y: d.minY, width: detailX(for: 0), height: d.height)) }
        if start + span > duration { let x = detailX(for: duration); ctx.fill(CGRect(x: x, y: d.minY, width: d.maxX - x, height: d.height)) }
        let headColor = clock.isScrubbing ? Theme.signalUI : (controller.isFrozen ? Theme.freezeUI : Theme.inkUI)
        ctx.setFillColor(headColor.cgColor)
        ctx.fill(CGRect(x: d.midX - 1, y: d.minY, width: 2, height: d.height))
        accessibilityValue = "\(Format.time(position)) of \(Format.time(duration))"
    }

    private func drawColumns(_ ctx: CGContext, rect: CGRect, mins: [Float], maxs: [Float], count: Int, splitX: CGFloat) {
        let w = rect.width / CGFloat(count), mid = rect.midY, half = rect.height / 2 * 0.95
        for (color, left) in [(Theme.playedWaveformUI, true), (Theme.waveformUI, false)] {
            ctx.setFillColor(color.cgColor)
            for i in 0..<min(count, mins.count, maxs.count) {
                let x = rect.minX + CGFloat(i) * w
                if (x < splitX) != left { continue }
                let top = mid - CGFloat(maxs[i]) * half, bottom = mid - CGFloat(mins[i]) * half
                ctx.fill(CGRect(x: x, y: top, width: max(1, w - 0.5), height: max(0.5, bottom - top)))
            }
        }
    }

    private func drawEmpty() {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        Theme.hairlineUI.setFill()
        ctx.fill(CGRect(x: 0, y: bounds.midY, width: bounds.width, height: 1))
    }

    // MARK: Gestures

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let controller, controller.source != nil else { return }
        let p = g.location(in: self)
        switch g.state {
        case .began:
            let start = g.location(in: self).applying(CGAffineTransform(translationX: -g.translation(in: self).x, y: -g.translation(in: self).y))
            if start.y < overviewHeight + 2 {
                drag = .overview
                controller.seek(to: Double(p.x / bounds.width) * controller.duration)
            } else if case let (a?, _?, _) = loop, abs(start.x - detailX(for: a)) < 22 {
                drag = .loopStart
            } else if case let (_?, b?, _) = loop, abs(start.x - detailX(for: b)) < 22 {
                drag = .loopEnd
            } else {
                drag = .scrub(start: controller.clock.position)
                controller.beginScrub(at: controller.clock.position)
            }
        case .changed:
            switch drag {
            case let .scrub(start):
                // Moving the tape: dragging left brings later audio under the playhead.
                controller.updateScrub(to: start - Double(g.translation(in: self).x) * secondsPerPoint)
            case .loopStart: controller.setLoop(start: detailTime(atX: p.x), end: controller.loopEnd)
            case .loopEnd: controller.setLoop(start: controller.loopStart, end: detailTime(atX: p.x))
            case .overview: controller.seek(to: Double(min(max(p.x, 0), bounds.width) / bounds.width) * controller.duration)
            case .none: break
            }
        default:
            if case .scrub = drag { controller.endScrub() }
            drag = .none
        }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let controller else { return }
        switch g.state {
        case .began: pinchStartSpan = span
        case .changed:
            span = (pinchStartSpan / Double(max(g.scale, 0.01))).clamped(to: 0.25...max(1, controller.duration))
            setNeedsDisplay()
        case .ended: controller.settings.waveformSpan = span.clamped(to: 0.5...120)
        default: break
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard let controller, controller.source != nil else { return }
        let p = g.location(in: self)
        if p.y < overviewHeight + 2 { controller.seek(to: Double(p.x / bounds.width) * controller.duration) }
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let controller, controller.source != nil else { return }
        let p = g.location(in: self)
        guard p.y > overviewHeight else { return }
        controller.addMarker(at: detailTime(atX: p.x))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    override func accessibilityIncrement() { controller?.skip(by: 5) }
    override func accessibilityDecrement() { controller?.skip(by: -5) }
}
