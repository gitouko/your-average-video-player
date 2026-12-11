import AVFoundation
import UIKit

/// Shows the video frame for the audible source position.
///
/// The audio engine is the master clock. While traversal is steady at a rate AVPlayer can play
/// itself, AVPlayer plays (muted) and is re-synchronised with setRate(_:time:atHostTime:) when
/// it drifts more than 40 ms. Freeze, LiveScrub, extreme rates and pauses use seek chasing:
/// one frame-accurate seek in flight at a time, always towards the latest target.
final class VideoPresenter {
    let player = AVPlayer()
    private(set) var hasVideo = false
    private(set) var transform = CGAffineTransform.identity
    private(set) var displaySize = CGSize.zero
    /// Most recent frame shown (BGRA), for recording.
    private(set) var latestPixelBuffer: CVPixelBuffer?

    /// Set false while the app is in the background.
    var isActive = true {
        didSet { if !isActive { player.rate = 0; rateMode = false } }
    }

    private var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var frameDuration = 1.0 / 30
    private var seekInFlight = false
    private var pendingTarget: Double?
    private var lastRequested = -1.0
    private var rateMode = false
    private var appliedRate: Double = 0
    private var lastResync: CFTimeInterval = 0

    init() {
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = true
    }

    func load(_ info: MediaInfo) async {
        clear()
        guard let track = info.videoTrack else { return }
        if let fps = try? await track.load(.nominalFrameRate), fps > 1 { frameDuration = 1 / Double(fps) }
        let item = AVPlayerItem(asset: info.asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        self.item = item
        self.output = output
        transform = info.videoTransform
        displaySize = info.displaySize
        hasVideo = true
        player.replaceCurrentItem(with: item)
    }

    func clear() {
        player.rate = 0
        player.replaceCurrentItem(with: nil)
        item = nil
        output = nil
        hasVideo = false
        latestPixelBuffer = nil
        seekInFlight = false
        pendingTarget = nil
        lastRequested = -1
        rateMode = false
    }

    /// Called every display frame with the audible source position (seconds).
    func update(position: Double, speed: Double, steady: Bool) {
        guard let item, isActive, item.status == .readyToPlay else { return }
        if steady && supports(speed, item) {
            let now = CACurrentMediaTime()
            let drift = player.currentTime().seconds - position
            let changedRate = !rateMode || appliedRate != speed
            if changedRate || (abs(drift) > 0.04 && now - lastResync > 0.5) {
                let lead = 0.05
                let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(seconds: lead, preferredTimescale: 1_000_000))
                let itemTime = CMTime(seconds: max(0, position + speed * lead), preferredTimescale: 600_000)
                player.setRate(Float(speed), time: itemTime, atHostTime: host)
                rateMode = true
                appliedRate = speed
                lastResync = now
            }
        } else {
            if rateMode || player.rate != 0 {
                player.rate = 0
                rateMode = false
            }
            chase(position)
        }
        grabFrame()
    }

    private func supports(_ speed: Double, _ item: AVPlayerItem) -> Bool {
        if speed > 0 {
            if speed < 1 { return item.canPlaySlowForward }
            if speed <= 2 { return true }
            return item.canPlayFastForward && speed <= 4
        }
        if speed < 0 {
            if speed == -1 { return item.canPlayReverse }
            if speed > -1 { return item.canPlaySlowReverse }
            return item.canPlayFastReverse && speed >= -2
        }
        return false
    }

    private func chase(_ target: Double) {
        if abs(target - lastRequested) < frameDuration / 2 { return }
        if seekInFlight { pendingTarget = target; return }
        // Fast-moving targets (flicks) accept a nearby frame; settling targets get the exact one.
        let tolerance = abs(target - lastRequested) > 0.5 ? CMTime(seconds: 0.1, preferredTimescale: 600) : .zero
        seekInFlight = true
        lastRequested = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600_000), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.seekInFlight = false
                if let next = self.pendingTarget {
                    self.pendingTarget = nil
                    self.chase(next)
                }
            }
        }
    }

    private func grabFrame() {
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time), let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            latestPixelBuffer = buffer
        }
    }
}

/// UIView backed by an AVPlayerLayer.
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
