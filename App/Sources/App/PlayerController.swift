@preconcurrency import AVFoundation // AVAssetTrack is handed to the decode queue; it is only read there
import MediaPlayer
import Observation
import UIKit

/// High-frequency playback values for UIKit views that redraw every display frame. Not
/// observed by SwiftUI, so 120 Hz updates do not invalidate SwiftUI views.
final class PlaybackClock {
    var position: Double = 0      // audible source position, seconds
    var duration: Double = 0
    var speed: Double = 1
    var isScrubbing = false
    var isPlaying = false
}

struct Banner: Equatable, Identifiable {
    enum Kind { case info, error }
    let id = UUID()
    let kind: Kind
    let text: String
}

enum LoadState: Equatable {
    case empty
    case opening
    case ready
    case failed(String)
}

enum CaptionStatus: Equatable {
    case off, on
    case preparing(String)
    case failed(String)
}

enum RecordingState: Equatable {
    case idle
    case recording(SessionRecorder.Kind, started: Date)
    case finishing

    var isActive: Bool { if case .recording = self { return true } else { return false } }
}

@Observable
final class PlayerController {
    // MARK: Dependencies (not observed)
    let core = CorePlayer()
    let video = VideoPresenter()
    let clock = PlaybackClock()
    let library = MediaLibrary()
    @ObservationIgnored private(set) var audio: AudioOutput!
    @ObservationIgnored private var recorder: SessionRecorder!
    @ObservationIgnored private var transcriber = PreTranscriber()
    @ObservationIgnored private var captionEffects = CaptionEffects()
    @ObservationIgnored private var settingsSaveScheduled = false
    @ObservationIgnored private var accuracyCheckRunning = false
    @ObservationIgnored private(set) var source: CoreSource?
    @ObservationIgnored private(set) var info: MediaInfo?
    @ObservationIgnored private var resolved: ResolvedMedia?
    @ObservationIgnored private var decodeJob: AudioDecodeJob?
    @ObservationIgnored private var displayLink: CADisplayLink?
    @ObservationIgnored private var backgroundTimer: Timer?
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var keptAwake = false
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var lastEndedCount: UInt32 = 0
    @ObservationIgnored private var lastUIUpdate: Double = 0
    @ObservationIgnored private var lastCaptionPoll: Double = 0
    @ObservationIgnored private var lastMaintain: Double = 0
    @ObservationIgnored private var lastNowPlaying: Double = 0
    @ObservationIgnored private var lastSave: Double = 0
    @ObservationIgnored private var lastVideoFrame: Double = 0
    @ObservationIgnored private var stateDirty = false
    @ObservationIgnored private var linkBusy = true
    @ObservationIgnored private var speedBeforeFreeze: Double = 1
    @ObservationIgnored private var cacheKey: String?

    // MARK: Observed state
    var settings: AppSettings { didSet { settingsChanged(from: oldValue) } }
    var presets: [PlaybackPreset] { didSet { PresetStore.save(presets) } }
    var recentItems: [MediaItem] = []
    var current: MediaItem?
    var loadState = LoadState.empty
    var decodeProgress: Double = 1
    var hasVideo = false
    var videoSize = CGSize.zero
    var isPlaying = false
    var speed: Double = 1
    var pitch: Double = 0
    var pitchMode = PitchMode.independent
    var effectiveSemitones: Double = 0
    var position: Double = 0
    var duration: Double = 0
    var loopStart: Double?
    var loopEnd: Double?
    var loopEnabled = false
    var markers: [Marker] = []
    var channelMode = ChannelMode.stereo
    var audioTracks: [AudioTrackInfo] = []
    var audioTrackIndex = 0
    var captionBlocks: [String] = []
    var captionStatus = CaptionStatus.off
    /// Share of the soundtrack transcribed so far (0...1).
    var captionProgress: Double = 1
    var recording = RecordingState.idle
    var recordingElapsed: Double = 0
    var starving = false
    var banner: Banner?
    var exportProgress: Double?
    var exportedURL: URL?

    var isFrozen: Bool { isPlaying && speed == 0 }
    var title: String { current?.title ?? "Your average video player" }

    init() {
        settings = SettingsStore.load()
        presets = PresetStore.load()
        recentItems = library.items
        audio = AudioOutput(player: core)
        recorder = SessionRecorder(player: core)
        transcriber.onEvent = { [weak self] in self?.handleTranscriberEvent($0) }
        audio.onEvent = { [weak self] in self?.handleAudioEvent($0) }
        recorder.onFinish = { [weak self] in self?.recordingFinished($0) }
        core.setVolume(Float(settings.volume))
        Mishearing.shared.preload()
        configureRemoteCommands()
        startDisplayLink()
    }

    // MARK: - Opening media

    func open(_ reference: MediaReference, title: String) {
        Task { @MainActor in await self.openAsync(reference, title: title, existing: nil) }
    }

    func reopen(_ item: MediaItem) {
        Task { @MainActor in await self.openAsync(item.reference, title: item.title, existing: item) }
    }

    @MainActor
    private func openAsync(_ reference: MediaReference, title: String, existing: MediaItem?) async {
        if recording.isActive { stopRecording() }
        saveState()
        closeCurrent()
        loadState = .opening
        do {
            let resolved = try MediaResolver.resolve(reference)
            self.resolved = resolved
            let info = try await MediaInspector.inspect(url: resolved.url)
            var item = existing ?? library.existing(matching: reference, resolvedURL: resolved.url)
                ?? MediaItem(title: title, reference: reference, duration: info.duration, hasVideo: info.hasVideo)
            item.duration = info.duration
            item.hasVideo = info.hasVideo
            item.lastOpened = Date()
            var state = item.state
            if !settings.restoreMediaState || existing == nil && library.item(id: item.id) == nil {
                state = MediaState()
                state.speed = settings.defaultSpeed
                state.pitch = settings.defaultPitch
                state.pitchMode = settings.defaultPitchMode
            }
            state.validate(duration: info.duration)
            if state.audioTrackIndex >= info.audioTracks.count { state.audioTrackIndex = 0 }
            item.state = state
            library.upsert(item)
            recentItems = library.items

            self.info = info
            current = item
            duration = info.duration
            clock.duration = info.duration
            hasVideo = info.hasVideo
            videoSize = info.displaySize
            audioTracks = info.audioTracks
            try await loadAudio(trackIndex: state.audioTrackIndex)
            await video.load(info)
            apply(state)
            loadState = .ready
            updateNowPlaying(force: true)
        } catch {
            closeCurrent()
            loadState = .failed(error.localizedDescription)
            show(.error, error.localizedDescription)
        }
    }

    /// Prepares decoded audio for a track (reusing a finished cache) and hands it to the player.
    @MainActor
    private func loadAudio(trackIndex: Int) async throws {
        guard let info, let item = current else { return }
        decodeJob?.cancel()
        decodeJob = nil
        let key = AudioCacheStore.key(mediaID: item.id, track: trackIndex)
        cacheKey = key
        let path = AudioCacheStore.pcmURL(key).path

        guard trackIndex < info.audioAssetTracks.count else {
            // Video without sound: a silent source keeps every transport feature working.
            let silent = try CoreSource.createSilent(path: path, frames: Int64(info.duration * CoreSource.sampleRate))
            setSource(silent, trackIndex: trackIndex, captions: nil)
            decodeProgress = 1
            return
        }
        let channels = min(2, max(1, info.audioTracks[trackIndex].channels))
        let signature = AudioCacheStore.signature(of: info.url)
        if let meta = AudioCacheStore.completeMeta(key, signature: signature), meta.channels == channels {
            let cached = try await Task.detached(priority: .userInitiated) {
                try CoreSource.openComplete(path: path, channels: channels, frames: meta.frames)
            }.value
            setSource(cached, trackIndex: trackIndex, captions: (key, signature, info.duration))
            decodeProgress = 1
            return
        }

        AudioCacheStore.invalidate(key)
        let capacity = Int64((info.duration * CoreSource.sampleRate).rounded(.up)) + Int64(CoreSource.sampleRate)
        let needed = capacity * Int64(channels) * 2
        guard AppDirectories.freeSpace() > needed + 200_000_000 else {
            throw MediaInspector.Rejected(reason: "Not enough free storage: decoding this audio needs \(Format.bytes(needed)).")
        }
        let source = try CoreSource.create(path: path, channels: channels, capacityFrames: capacity)
        setSource(source, trackIndex: trackIndex, captions: (key, signature, info.duration))
        decodeProgress = 0
        let job = AudioDecodeJob()
        decodeJob = job
        let asset = info.asset, track = info.audioAssetTracks[trackIndex], duration = info.duration
        let owner = MainQueueRef(self)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try job.run(asset: asset, track: track, channels: channels, into: source, duration: duration) { p in
                    DispatchQueue.main.async { if let self = owner.object, self.decodeJob === job { self.decodeProgress = p } }
                }
                DispatchQueue.main.async {
                    guard let self = owner.object, self.decodeJob === job, source.isComplete else { return }
                    AudioCacheStore.markComplete(key, meta: .init(frames: source.lengthFrames, channels: channels, signature: signature))
                    AudioCacheStore.prune(current: key)
                    self.decodeProgress = 1
                    self.decodeJob = nil
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self = owner.object, self.decodeJob === job else { return }
                    self.decodeJob = nil
                    let decoded = Double(source.availableFrames) / CoreSource.sampleRate
                    self.show(.error, "\(error.localizedDescription) Only the first \(Format.time(decoded, tenths: false)) can be played.")
                }
            }
        }
    }

    /// `captions`: where to keep this soundtrack's transcript (nil for video without sound).
    private func setSource(_ newSource: CoreSource, trackIndex: Int, captions: (key: String, signature: String, duration: Double)?) {
        source = newSource
        audioTrackIndex = trackIndex
        core.setSource(newSource)
        captionEffects.reset()
        if let captions {
            transcriber.open(source: newSource, key: captions.key, signature: captions.signature, duration: captions.duration)
        } else {
            transcriber.close()
        }
        updateCaptioning()
    }

    func selectAudioTrack(_ index: Int) {
        guard index != audioTrackIndex, current != nil else { return }
        let wasPlaying = isPlaying
        let at = clock.position
        Task { @MainActor in
            do {
                try await loadAudio(trackIndex: index)
                core.seek(to: at)
                applyAudioParameters()
                if wasPlaying { core.setPlaying(true) }
                markDirty()
            } catch {
                show(.error, error.localizedDescription)
            }
        }
    }

    private func apply(_ state: MediaState) {
        speed = state.speed
        pitch = state.pitch
        pitchMode = state.pitchMode
        loopStart = state.loopStart
        loopEnd = state.loopEnd
        loopEnabled = state.loopEnabled
        markers = state.markers
        channelMode = state.channelMode
        if state.speed != 0 { speedBeforeFreeze = state.speed }
        applyAudioParameters()
        core.seek(to: state.position)
        position = state.position
        clock.position = state.position
        isPlaying = false
        core.setPlaying(false)
    }

    private func applyAudioParameters() {
        core.setSpeed(speed)
        core.setPitch(pitch)
        core.setPitchMode(pitchMode)
        core.setChannelMode(channelMode)
        applyLoop()
        clock.speed = speed
    }

    private func closeCurrent() {
        decodeJob?.cancel()
        decodeJob = nil
        core.setPlaying(false)
        core.setSource(nil)
        source = nil
        video.clear()
        resolved?.stopAccessing()
        resolved = nil
        info = nil
        current = nil
        isPlaying = false
        hasVideo = false
        transcriber.close()
        if !captionBlocks.isEmpty { captionBlocks = [] }
        captionProgress = 1
        duration = 0
        position = 0
        clock.position = 0
        clock.duration = 0
        markers = []
        loopStart = nil; loopEnd = nil; loopEnabled = false
        audioTracks = []
        loadState = .empty
    }

    func removeFromLibrary(_ item: MediaItem) {
        if item.id == current?.id { closeCurrent() }
        AudioCacheStore.remove(mediaID: item.id)
        library.remove(id: item.id)
        recentItems = library.items
    }

    // MARK: - Transport

    func togglePlay() {
        guard source != nil else { return }
        if !isPlaying, speed > 0, clock.position >= duration - 0.05 { seek(to: loopEnabled ? (loopStart ?? 0) : 0) }
        if !isPlaying, speed < 0, clock.position <= 0.05 { seek(to: loopEnabled ? (loopEnd ?? duration) : duration) }
        isPlaying.toggle()
        if isPlaying { audio.start() }
        core.setPlaying(isPlaying)
        clock.isPlaying = isPlaying
        if isPlaying, inBackground { scheduleBackgroundTicks() } // after setPlaying, or the first tick idles
        updateNowPlaying(force: true)
        markDirty()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        clock.isPlaying = false
        core.setPlaying(false)
        updateNowPlaying(force: true)
    }

    func setSpeed(_ value: Double) {
        guard value.isFinite else { return }
        let v = (value.clamped(to: -10...10) * 100).rounded() / 100
        speed = v
        clock.speed = v
        core.setSpeed(v)
        if v != 0 { speedBeforeFreeze = v }
        markDirty()
    }

    func setPitch(_ value: Double) {
        guard value.isFinite else { return }
        pitch = (value.clamped(to: -36...36) * 100).rounded() / 100
        core.setPitch(pitch)
        markDirty()
    }

    func setPitchMode(_ mode: PitchMode) {
        pitchMode = mode
        core.setPitchMode(mode)
        markDirty()
    }

    /// Zero-speed freeze keeps the sound of the current position; toggling restores the speed.
    func toggleFreeze() {
        guard source != nil else { return }
        if speed == 0 { setSpeed(speedBeforeFreeze == 0 ? 1 : speedBeforeFreeze) } else { setSpeed(0) }
        if !isPlaying { togglePlay() }
    }

    func toggleReverse() { setSpeed(speed == 0 ? -speedBeforeFreeze : -speed) }
    func resetSpeed() { setSpeed(1) }
    func resetPitch() { setPitch(0) }

    func seek(to seconds: Double) {
        guard source != nil else { return }
        let t = seconds.clamped(to: 0...max(0, duration))
        core.seek(to: t)
        clock.position = t
        position = t
        markDirty()
    }

    func skip(by seconds: Double) { seek(to: clock.position + seconds) }

    func beginScrub(at seconds: Double) {
        guard source != nil else { return }
        audio.start()
        clock.isScrubbing = true
        core.scrub(active: true, to: seconds.clamped(to: 0...duration))
    }

    func updateScrub(to seconds: Double) {
        guard clock.isScrubbing else { return }
        core.scrub(active: true, to: seconds.clamped(to: 0...duration))
    }

    func endScrub() {
        guard clock.isScrubbing else { return }
        clock.isScrubbing = false
        core.scrub(active: false, to: 0)
        markDirty()
    }

    func setVolume(_ v: Double) {
        settings.volume = v.clamped(to: 0...1)
    }

    func setChannelMode(_ mode: ChannelMode) {
        channelMode = mode
        core.setChannelMode(mode)
        markDirty()
    }

    // MARK: - Loop

    func setLoopStartHere() { setLoop(start: clock.position, end: loopEnd) }
    func setLoopEndHere() { setLoop(start: loopStart, end: clock.position) }

    func setLoop(start: Double?, end: Double?) {
        var a = start.map { $0.clamped(to: 0...duration) }
        var b = end.map { $0.clamped(to: 0...duration) }
        if let x = a, let y = b, y < x { swap(&a, &b) }
        loopStart = a
        loopEnd = b
        if let x = a, let y = b, y - x >= 0.05 { loopEnabled = true }
        applyLoop()
        markDirty()
    }

    func toggleLoop() {
        guard loopStart != nil, loopEnd != nil else { return }
        loopEnabled.toggle()
        applyLoop()
        markDirty()
    }

    func clearLoop() {
        loopStart = nil; loopEnd = nil; loopEnabled = false
        applyLoop()
        markDirty()
    }

    private func applyLoop() {
        if let a = loopStart, let b = loopEnd, loopEnabled, b - a >= 0.05 {
            core.setLoop(enabled: true, start: a, end: b)
        } else {
            core.setLoop(enabled: false, start: 0, end: 0)
        }
    }

    // MARK: - Markers

    func addMarker(at time: Double? = nil) {
        let t = (time ?? clock.position).clamped(to: 0...duration)
        var n = markers.count + 1
        while markers.contains(where: { $0.name == "Marker \(n)" }) { n += 1 }
        markers.append(Marker(time: t, name: "Marker \(n)"))
        markers.sort { $0.time < $1.time }
        markDirty()
    }

    func renameMarker(_ id: UUID, to name: String) {
        guard let i = markers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        markers[i].name = trimmed.isEmpty ? markers[i].name : String(trimmed.prefix(60))
        markDirty()
    }

    func moveMarker(_ id: UUID, to time: Double) {
        guard let i = markers.firstIndex(where: { $0.id == id }) else { return }
        markers[i].time = time.clamped(to: 0...duration)
        markers.sort { $0.time < $1.time }
        markDirty()
    }

    func deleteMarker(_ id: UUID) {
        markers.removeAll { $0.id == id }
        markDirty()
    }

    func jumpToNextMarker() {
        if let m = markers.first(where: { $0.time > clock.position + 0.05 }) { seek(to: m.time) }
    }

    func jumpToPreviousMarker() {
        if let m = markers.last(where: { $0.time < clock.position - 0.5 }) { seek(to: m.time) } else { seek(to: 0) }
    }

    // MARK: - Presets

    func saveCurrentAsPreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        presets.append(PlaybackPreset(name: trimmed.isEmpty ? "Preset \(presets.count + 1)" : trimmed, speed: speed, pitch: pitch, pitchMode: pitchMode))
    }

    func apply(_ preset: PlaybackPreset) {
        setPitchMode(preset.pitchMode)
        setSpeed(preset.speed)
        setPitch(preset.pitch)
    }

    func updatePreset(_ id: UUID) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].speed = speed
        presets[i].pitch = pitch
        presets[i].pitchMode = pitchMode
    }

    func renamePreset(_ id: UUID, to name: String) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { presets[i].name = trimmed }
    }

    func deletePresets(at offsets: IndexSet) { presets.remove(atOffsets: offsets) }

    // MARK: - Captions

    /// Captions are transcribed while they're switched on and a file is open; speech
    /// recognition permission is asked for the first time this happens.
    private func updateCaptioning() {
        transcriber.setEnabled(settings.captionsEnabled && source != nil)
        if !settings.captionsEnabled {
            captionStatus = .off
            if !captionBlocks.isEmpty { captionBlocks = [] }
        }
    }

    /// Transcription pauses while the accuracy check uses the recogniser.
    func setAccuracyCheckRunning(_ running: Bool) {
        transcriber.setPaused(running)
    }

    private func handleTranscriberEvent(_ event: PreTranscriber.Event) {
        switch event {
        case let .status(status):
            guard settings.captionsEnabled else { return }
            captionStatus = status
        case .changed:
            let progress = (transcriber.transcript.progress * 100).rounded(.down) / 100
            if progress != captionProgress { captionProgress = progress }
        }
    }

    /// Captions at the moment being heard: from the transcript, with the inaccuracy slider and,
    /// if switched on, effects (speed, pitch, freezes; backwards words in reverse).
    private func composeCaptions(at position: Double, semitones: Double) {
        guard settings.captionsEnabled else {
            if !captionBlocks.isEmpty { captionBlocks = [] }
            return
        }
        let inaccuracy = captionEffects.inaccuracy(slider: settings.captionInaccuracy, semitones: semitones,
                                                   enabled: settings.captionEffects)
        let blocks = CaptionTimeline.blocks(transcriber.transcript, at: position, reverse: captionEffects.reverse,
                                            mode: settings.captionMode, persistence: settings.captionStyle.persistence,
                                            backwards: settings.captionEffects, inaccuracy: inaccuracy,
                                            seed: settings.effectiveCaptionSeed)
        if blocks != captionBlocks { captionBlocks = blocks }
    }

    // MARK: - Recording

    var canRecordVideo: Bool { hasVideo && loadState == .ready }

    func startRecording(video wantsVideo: Bool) {
        guard source != nil, !recording.isActive, recording != .finishing else { return }
        let kind: SessionRecorder.Kind = wantsVideo && canRecordVideo ? .video(includeCaptions: settings.recordCaptions) : .audio(settings.recordingAudioFormat)
        do {
            let videoInfo = info.map { (size: $0.displaySize, transform: $0.videoTransform) }
            audio.start() // the recording is fed by the output render, so it has to run
            try recorder.start(kind: kind, title: title, video: videoInfo)
            recording = .recording(kind, started: Date())
            recordingElapsed = 0
        } catch {
            show(.error, error.localizedDescription)
        }
    }

    func stopRecording() {
        guard recording.isActive else { return }
        recording = .finishing
        recorder.stop()
    }

    private func recordingFinished(_ result: Result<URL, Error>) {
        recording = .idle
        switch result {
        case let .success(url): show(.info, "Saved “\(url.deletingPathExtension().lastPathComponent)” to Recordings.")
        case let .failure(error): show(.error, error.localizedDescription)
        }
    }

    // MARK: - Export

    @ObservationIgnored private var exportCancelled = false

    /// Exports the loop range (or the whole track) with the current speed, pitch and channels.
    func exportAudio(format: RecordingAudioFormat, loopOnly: Bool) {
        guard let source, exportProgress == nil else { return }
        guard source.isComplete else { show(.error, "Wait until the audio has finished preparing."); return }
        guard speed != 0 else { show(.error, "Export needs a speed other than zero."); return }
        let start = loopOnly ? (loopStart ?? 0) : 0
        let end = loopOnly ? (loopEnd ?? duration) : duration
        let request = AudioExporter.Request(source: source, start: start, end: end, speed: speed, pitch: pitch, mode: pitchMode,
                                            channels: channelMode, format: format, title: title)
        exportProgress = 0
        exportedURL = nil
        exportCancelled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let url = try AudioExporter.export(request, progress: { p in
                    DispatchQueue.main.async { if self?.exportProgress != nil { self?.exportProgress = p } }
                }, isCancelled: { self?.exportCancelled ?? true })
                DispatchQueue.main.async { self?.exportProgress = nil; self?.exportedURL = url }
            } catch is AudioExporter.Cancelled {
                DispatchQueue.main.async { self?.exportProgress = nil }
            } catch {
                DispatchQueue.main.async {
                    self?.exportProgress = nil
                    self?.show(.error, error.localizedDescription)
                }
            }
        }
    }

    func cancelExport() { exportCancelled = true }

    // MARK: - Display loop

    private final class DisplayLinkProxy: NSObject {
        weak var owner: PlayerController?
        init(_ owner: PlayerController) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.tick() }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// One display frame: audible position, video sync, recording frame, periodic UI updates.
    private func tick() {
        let status = core.status()
        let now = AudioOutput.hostSecondsNow()
        let sr = CoreSource.sampleRate
        var heardFrame = Double(status.outputFrame)
        var audible = status.position
        if audio.isRunning, status.callbackHostSeconds > 0, now - status.callbackHostSeconds < 0.5 {
            heardFrame = Double(status.callbackOutputFrame) + (now - status.callbackHostSeconds - audio.deviceLatency) * sr
            heardFrame = min(heardFrame, Double(status.outputFrame))
            audible = core.sourcePosition(atOutputFrame: heardFrame)
        }
        clock.position = audible

        if status.endedCount != lastEndedCount {
            lastEndedCount = status.endedCount
            isPlaying = false
            clock.isPlaying = false
            updateNowPlaying(force: true)
        }

        video.update(position: audible, speed: speed, steady: status.playing && !status.scrubbing && speed != 0)

        if case .recording(.video(_), _) = recording, now - lastVideoFrame >= 1.0 / 30, let frame = video.latestPixelBuffer {
            lastVideoFrame = now
            recorder.appendVideoFrame(frame, outputFrame: Int64(heardFrame), captions: settings.recordCaptions ? captionBlocks : [],
                                      style: settings.recordCaptions ? settings.captionStyle : nil)
        }

        captionEffects.update(position: audible, now: now, moving: status.playing || status.scrubbing)
        if now - lastCaptionPoll >= 1.0 / 30 {
            lastCaptionPoll = now
            composeCaptions(at: audible, semitones: status.effectiveSemitones)
            transcriber.playheadMoved(to: audible)
        }

        if now - lastUIUpdate >= 1.0 / 15 {
            lastUIUpdate = now
            if abs(position - audible) > 0.01 { position = audible }
            if effectiveSemitones != status.effectiveSemitones { effectiveSemitones = status.effectiveSemitones }
            if starving != status.starving { starving = status.starving }
            if case let .recording(_, started) = recording { recordingElapsed = Date().timeIntervalSince(started) }
        }
        if now - lastMaintain >= 0.1 {
            lastMaintain = now
            core.maintain()
        }
        updateNowPlaying(force: false)
        if stateDirty, now - lastSave > 2 { saveState() }
        if inBackground, !status.playing, !recording.isActive {
            idleInBackground()
            return
        }

        // Save power when nothing moves.
        let busy = status.playing || status.scrubbing || recording.isActive
        // AVPlayer only holds the screen awake while it plays itself; reverse, freeze and scrubbing
        // move the picture with AVPlayer paused, so keep the screen on whenever video is moving.
        let keepAwake = busy && hasVideo
        if keepAwake != keptAwake {
            keptAwake = keepAwake
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        if busy != linkBusy {
            linkBusy = busy
            displayLink?.preferredFrameRateRange = busy ? CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
                                                        : CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        }
    }

    // MARK: - Lifecycle

    func enteredBackground() {
        inBackground = true
        video.isActive = false
        displayLink?.isPaused = true
        if case .recording(.video(_), _) = recording { stopRecording() } // video recordings end with the picture
        saveState()
        SettingsStore.save(settings)
        scheduleBackgroundTicks()
    }

    func enteredForeground() {
        inBackground = false
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        video.isActive = true
        displayLink?.isPaused = false
        // Retry after a failure: permission or the network may have changed while away.
        if case .failed = captionStatus, settings.captionsEnabled, source != nil {
            transcriber.setEnabled(false)
            updateCaptioning()
        }
    }

    /// Slow ticks keep Now Playing, loop ends and saving going while audio plays in the background.
    private func scheduleBackgroundTicks() {
        guard backgroundTimer == nil else { return }
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    /// In the background with nothing playing or recording, release the audio session so iOS can
    /// suspend the app instead of keeping it alive rendering silence.
    private func idleInBackground() {
        backgroundTimer?.invalidate()
        backgroundTimer = nil
        if stateDirty { saveState() }
        audio.stop()
    }

    private func handleAudioEvent(_ event: AudioOutput.Event) {
        switch event {
        case .interruptionBegan:
            resumeAfterInterruption = isPlaying
            pause()
        case .outputDeviceRemoved:
            pause()
        case let .interruptionEnded(shouldResume):
            // Resume only what the interruption stopped, never something the user had paused.
            if shouldResume, resumeAfterInterruption, current != nil, !isPlaying { togglePlay() }
            resumeAfterInterruption = false
        case let .failed(message):
            show(.error, message)
        }
    }

    // MARK: - Persistence

    private func markDirty() { stateDirty = true }

    func saveState() {
        lastSave = AudioOutput.hostSecondsNow()
        stateDirty = false
        guard let item = current else { return }
        var state = item.state
        state.position = clock.position
        state.speed = speed
        state.pitch = pitch
        state.pitchMode = pitchMode
        state.loopStart = loopStart
        state.loopEnd = loopEnd
        state.loopEnabled = loopEnabled
        state.markers = markers
        state.audioTrackIndex = audioTrackIndex
        state.channelMode = channelMode
        current?.state = state
        library.updateState(id: item.id, state)
    }

    private func settingsChanged(from old: AppSettings) {
        // Controls keep values in range; stored settings are validated when loaded. Saving is
        // coalesced so dragging a slider doesn't write on every step.
        scheduleSettingsSave()
        if settings.volume != old.volume { core.setVolume(Float(settings.volume)) }
        if settings.captionsEnabled != old.captionsEnabled { updateCaptioning() }
        // Caption changes show at once (otherwise at the next display tick).
        if settings.captionMode != old.captionMode || settings.captionStyle.persistence != old.captionStyle.persistence
            || settings.captionsEnabled != old.captionsEnabled || settings.captionInaccuracy != old.captionInaccuracy
            || settings.captionEffects != old.captionEffects || settings.captionSeed != old.captionSeed {
            composeCaptions(at: clock.position, semitones: effectiveSemitones)
        }
    }

    private func scheduleSettingsSave() {
        guard !settingsSaveScheduled else { return }
        settingsSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.settingsSaveScheduled = false
            SettingsStore.save(self.settings)
        }
    }

    // MARK: - Banners

    func show(_ kind: Banner.Kind, _ text: String) {
        let banner = Banner(kind: kind, text: text)
        self.banner = banner
        DispatchQueue.main.asyncAfter(deadline: .now() + (kind == .error ? 7 : 4)) { [weak self] in
            if self?.banner == banner { self?.banner = nil }
        }
    }

    // MARK: - Now Playing and remote commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            guard let self, self.source != nil else { return .noActionableNowPlayingItem }
            if !self.isPlaying { self.togglePlay() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.pause()
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self, self.source != nil else { return .noActionableNowPlayingItem }
            self.togglePlay()
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: e.positionTime)
            return .success
        }
    }

    private func updateNowPlaying(force: Bool) {
        let now = AudioOutput.hostSecondsNow()
        guard force || now - lastNowPlaying >= 1 else { return }
        lastNowPlaying = now
        guard let item = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0,
            MPNowPlayingInfoPropertyMediaType: (hasVideo ? MPNowPlayingInfoMediaType.video : .audio).rawValue,
        ]
    }

    // MARK: - Storage

    struct StorageUsage {
        var imported: Int64 = 0, cache: Int64 = 0, recordings: Int64 = 0, exports: Int64 = 0
    }

    static func storageUsage() -> StorageUsage {
        StorageUsage(imported: AppDirectories.size(of: AppDirectories.imported), cache: AppDirectories.size(of: AppDirectories.audioCache),
                     recordings: AppDirectories.size(of: AppDirectories.recordings), exports: AppDirectories.size(of: AppDirectories.exports))
    }

    func clearAudioCache() { AudioCacheStore.removeAll(except: cacheKey) }
}

/// Carries a weak reference to a main-thread object through a background closure.
/// Only read `object` on the main queue.
struct MainQueueRef<Object: AnyObject>: @unchecked Sendable {
    private(set) weak var object: Object?
    init(_ object: Object) { self.object = object }
}
