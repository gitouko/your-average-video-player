import AVFoundation
import YAVPCore

/// Drives the core player from an AVAudioEngine source node and handles the audio session:
/// background playback, interruptions, route changes and media-services resets.
final class AudioOutput {
    enum Event {
        case interruptionBegan
        case interruptionEnded(shouldResume: Bool)
        case outputDeviceRemoved
        case failed(String)
    }

    var onEvent: ((Event) -> Void)?

    private let player: CorePlayer
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []
    /// Whether the app wants sound. The session is only taken when something audible starts
    /// (play, scrub, record), so opening the app or a file does not stop other apps' audio.
    private var wanted = false

    /// True while the engine renders. The system stops it on interruptions and resets.
    var isRunning: Bool { engine.isRunning }

    /// Seconds per mach host-time tick.
    static let secondsPerHostTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    static func hostSecondsNow() -> Double { Double(mach_absolute_time()) * secondsPerHostTick }

    init(player: CorePlayer) {
        self.player = player
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            if reason == .oldDeviceUnavailable { self?.onEvent?(.outputDeviceRemoved) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            self?.rebuild()
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as? AVAudioEngine) === self.engine else { return }
            self.restartEngine()
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        engine.stop()
    }

    /// Takes the audio session and starts rendering. Cheap when already running.
    func start() {
        wanted = true
        guard !engine.isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try? session.setPreferredSampleRate(CoreSource.sampleRate)
            try? session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            if sourceNode == nil { attachSourceNode() }
            engine.prepare()
            try engine.start()
        } catch {
            wanted = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            onEvent?(.failed("Audio output could not start: \(error.localizedDescription)"))
        }
    }

    /// Stops rendering and gives the audio session back so other apps can resume and iOS can
    /// suspend this one in the background.
    func stop() {
        wanted = false
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Output latency of the device route in seconds (speaker, wired, Bluetooth...).
    var deviceLatency: Double {
        let s = AVAudioSession.sharedInstance()
        return s.outputLatency + s.ioBufferDuration
    }

    private func attachSourceNode() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: CoreSource.sampleRate, channels: 2) else { return }
        let handle = player.handle
        let tick = AudioOutput.secondsPerHostTick
        // Real-time context: no allocation, locking or Objective-C messaging beyond the C call.
        let node = AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            yavp_player_render(handle, left, right, Int32(frameCount), Double(timestamp.pointee.mHostTime) * tick)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        sourceNode = node
    }

    private func restartEngine() {
        guard wanted, !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            onEvent?(.failed("Audio output stopped: \(error.localizedDescription)"))
        }
    }

    private func rebuild() {
        engine.stop()
        if let node = sourceNode { engine.detach(node) }
        sourceNode = nil
        engine = AVAudioEngine()
        if wanted { start() }
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            wanted = false // the system has stopped the engine; don't restart it on route changes meanwhile
            onEvent?(.interruptionBegan)
        case .ended:
            // The engine stays stopped; `start()` re-activates the session when sound is next needed.
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            onEvent?(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
        @unknown default:
            break
        }
    }
}
