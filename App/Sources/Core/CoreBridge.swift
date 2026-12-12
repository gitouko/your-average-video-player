import Foundation
import YAVPCore

/// Errors reported by the C++ core.
struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func withErrorBuffer<T>(_ body: (UnsafeMutablePointer<CChar>, Int32) -> T?) throws -> T {
    var buffer = [CChar](repeating: 0, count: 512)
    let result = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!, Int32($0.count)) }
    guard let result else { throw CoreError(message: String(cString: buffer)) }
    return result
}

/// Decoded 48 kHz audio of one media item: a file-backed PCM cache plus its waveform.
/// Safe to share between threads: the C core allows one writer (the decoder) and any number of
/// readers, publishing decoded frames through an atomic watermark; the Swift properties are constants.
final class CoreSource: @unchecked Sendable {
    static let sampleRate = Double(YAVP_SAMPLE_RATE)

    let handle: OpaquePointer
    let channels: Int

    private init(handle: OpaquePointer, channels: Int) {
        self.handle = handle
        self.channels = channels
    }

    deinit { yavp_source_release(handle) }

    static func create(path: String, channels: Int, capacityFrames: Int64) throws -> CoreSource {
        let h = try withErrorBuffer { yavp_source_create(path, Int32(channels), capacityFrames, $0, $1) }
        return CoreSource(handle: h, channels: channels)
    }

    static func openComplete(path: String, channels: Int, frames: Int64) throws -> CoreSource {
        let h = try withErrorBuffer { yavp_source_open_complete(path, Int32(channels), frames, $0, $1) }
        return CoreSource(handle: h, channels: channels)
    }

    /// Silent source of a given length for media without audio (sparse file, no disk use).
    static func createSilent(path: String, frames: Int64) throws -> CoreSource {
        let h = try withErrorBuffer { yavp_source_create_silent(path, frames, $0, $1) }
        return CoreSource(handle: h, channels: 1)
    }

    func append(_ interleaved: UnsafePointer<Int16>, frames: Int) -> Bool {
        yavp_source_append(handle, interleaved, Int64(frames))
    }

    func finish(complete: Bool) { yavp_source_finish(handle, complete) }

    var writeError: String {
        var buffer = [CChar](repeating: 0, count: 256)
        _ = yavp_source_write_error(handle, &buffer, Int32(buffer.count))
        return String(cString: buffer)
    }

    var availableFrames: Int64 { yavp_source_available_frames(handle) }
    var lengthFrames: Int64 { yavp_source_length_frames(handle) }
    var isComplete: Bool { yavp_source_is_complete(handle) }

    /// Min/max per column over [start, end) seconds. channel -1 combines channels.
    func waveform(channel: Int, start: Double, end: Double, columns: Int, mins: inout [Float], maxs: inout [Float]) {
        guard columns > 0 else { return }
        if mins.count < columns { mins = [Float](repeating: 0, count: columns) }
        if maxs.count < columns { maxs = [Float](repeating: 0, count: columns) }
        let sr = CoreSource.sampleRate
        mins.withUnsafeMutableBufferPointer { mn in
            maxs.withUnsafeMutableBufferPointer { mx in
                yavp_source_waveform(handle, Int32(channel), start * sr, end * sr, Int32(columns), mn.baseAddress, mx.baseAddress)
            }
        }
    }
}

enum PitchMode: Int, Codable, CaseIterable {
    case independent = 0
    case varispeed = 1
}

enum ChannelMode: Int, Codable, CaseIterable {
    case stereo = 0, left = 1, right = 2, mono = 3

    var label: String {
        switch self {
        case .stereo: return "Stereo"
        case .left: return "Left"
        case .right: return "Right"
        case .mono: return "Mono mix"
        }
    }
}

/// The real-time player. Setters are cheap and thread-safe; render is called by AudioOutput.
/// The C core is safe to call from any thread except where `yavp_core.h` says otherwise (the
/// recognition feed has one reader: the captioner's feed task).
final class CorePlayer: @unchecked Sendable {
    let handle: OpaquePointer
    static let maxFramesPerRender = 4096

    init() {
        handle = yavp_player_create(Int32(CorePlayer.maxFramesPerRender))
    }

    deinit { yavp_player_destroy(handle) }

    func setSource(_ source: CoreSource?) { yavp_player_set_source(handle, source?.handle) }
    func setPlaying(_ playing: Bool) { yavp_player_set_playing(handle, playing) }
    func setSpeed(_ speed: Double) { yavp_player_set_speed(handle, speed) }
    func setPitch(_ semitones: Double) { yavp_player_set_pitch(handle, semitones) }
    func setPitchMode(_ mode: PitchMode) { yavp_player_set_pitch_mode(handle, Int32(mode.rawValue)) }
    func setChannelMode(_ mode: ChannelMode) { yavp_player_set_channel_mode(handle, Int32(mode.rawValue)) }
    func setVolume(_ gain: Float) { yavp_player_set_volume(handle, gain) }
    func setLoop(enabled: Bool, start: Double, end: Double) {
        yavp_player_set_loop(handle, enabled, start * CoreSource.sampleRate, end * CoreSource.sampleRate)
    }
    func seek(to seconds: Double) { yavp_player_seek(handle, seconds * CoreSource.sampleRate) }
    func scrub(active: Bool, to seconds: Double) { yavp_player_scrub(handle, active, seconds * CoreSource.sampleRate) }
    func maintain() { yavp_player_maintain(handle) }

    /// Renders directly. The app renders from AudioOutput's real-time callback; tests use this.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        yavp_player_render(handle, left, right, Int32(frames), 0)
    }

    struct Status {
        var position: Double            // seconds, at processing time
        var effectiveSemitones: Double
        var playing: Bool
        var scrubbing: Bool
        var starving: Bool
        var endedCount: UInt32
        var outputFrame: Int64
        var callbackHostSeconds: Double
        var callbackOutputFrame: Int64
        var outputLatencyFrames: Int
    }

    func status() -> Status {
        var s = yavp_player_status()
        yavp_player_get_status(handle, &s)
        return Status(position: s.position_frame / CoreSource.sampleRate, effectiveSemitones: s.effective_semitones,
                      playing: s.playing, scrubbing: s.scrubbing, starving: s.starving, endedCount: s.ended_count,
                      outputFrame: s.output_frame, callbackHostSeconds: s.callback_host_seconds,
                      callbackOutputFrame: s.callback_output_frame, outputLatencyFrames: Int(s.output_latency_frames))
    }

    /// Source position (seconds) heard at an output frame.
    func sourcePosition(atOutputFrame frame: Double) -> Double {
        yavp_player_source_position_at_output(handle, frame) / CoreSource.sampleRate
    }

    // MARK: Recognition feed (the heard signal for captions)

    struct RecognitionChunk {
        var count: Int
        var outputFrame: Int64
        var breakBefore: Bool
    }

    func setRecognitionActive(_ active: Bool) { yavp_player_set_recognition_active(handle, active) }
    func setCaptionInaccuracy(_ intensity: Double) { yavp_player_set_caption_inaccuracy(handle, intensity) }
    func resetRecognition() { yavp_player_reset_recognition(handle) }

    /// 16 kHz mono samples continuous in output time. One reader at a time.
    func readRecognition(into samples: UnsafeMutableBufferPointer<Float>) -> RecognitionChunk {
        guard let base = samples.baseAddress, !samples.isEmpty else { return RecognitionChunk(count: 0, outputFrame: 0, breakBefore: false) }
        var chunk = yavp_recognition_chunk()
        let n = Int(yavp_player_read_recognition(handle, base, Int32(samples.count), &chunk))
        return RecognitionChunk(count: n, outputFrame: chunk.output_frame, breakBefore: chunk.break_before)
    }

    /// Applies the caption inaccuracy to a 16 kHz clip as the recognition feed would.
    static func applyCaptionInaccuracy(_ samples: inout [Float], intensity: Double) {
        let count = Int32(samples.count)
        samples.withUnsafeMutableBufferPointer { yavp_apply_caption_inaccuracy($0.baseAddress, count, intensity) }
    }

    func spectrum(bins: inout [Float], minHz: Float, maxHz: Float, keys: inout [Float]) {
        if keys.count < 88 { keys = [Float](repeating: -120, count: 88) }
        let count = Int32(bins.count)
        bins.withUnsafeMutableBufferPointer { b in
            keys.withUnsafeMutableBufferPointer { k in
                yavp_player_spectrum(handle, b.baseAddress, count, minHz, maxHz, k.baseAddress)
            }
        }
    }

    func setRecording(_ active: Bool) { yavp_player_set_recording(handle, active) }

    /// Reads interleaved stereo frames; returns (frames, output frame of the first frame).
    func readRecording(into buffer: inout [Float], maxFrames: Int) -> (frames: Int, firstOutputFrame: Int64) {
        if buffer.count < maxFrames * 2 { buffer = [Float](repeating: 0, count: maxFrames * 2) }
        var first: Int64 = 0
        let n = buffer.withUnsafeMutableBufferPointer { yavp_player_read_recording(handle, $0.baseAddress, Int32(maxFrames), &first) }
        return (Int(n), first)
    }

    var recordingDroppedFrames: UInt64 { yavp_player_recording_dropped_frames(handle) }
}

/// Offline render of processed audio for export.
final class CoreExport {
    let handle: OpaquePointer
    private let source: CoreSource // keeps the cache alive

    init(source: CoreSource, start: Double, end: Double, speed: Double, semitones: Double, mode: PitchMode, channels: ChannelMode) throws {
        let sr = CoreSource.sampleRate
        handle = try withErrorBuffer {
            yavp_export_create(source.handle, start * sr, end * sr, speed, semitones, Int32(mode.rawValue), Int32(channels.rawValue), $0, $1)
        }
        self.source = source
    }

    deinit { yavp_export_destroy(handle) }

    var totalFrames: Int64 { yavp_export_total_frames(handle) }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
        Int(yavp_export_render(handle, left, right, Int32(maxFrames)))
    }
}
