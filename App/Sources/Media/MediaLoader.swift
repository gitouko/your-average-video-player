import AVFoundation
import CoreMedia

struct AudioTrackInfo: Identifiable, Equatable {
    let id: Int // index among the asset's audio tracks
    let label: String
    let channels: Int
}

/// What the app needs to know about an opened asset.
struct MediaInfo {
    let url: URL
    let asset: AVURLAsset
    let duration: Double
    let videoTrack: AVAssetTrack?
    let videoTransform: CGAffineTransform
    let displaySize: CGSize // after applying the track's rotation
    let audioTracks: [AudioTrackInfo]
    let audioAssetTracks: [AVAssetTrack]
    var hasVideo: Bool { videoTrack != nil }
}

enum MediaInspector {
    static let maxDuration: Double = 7200

    struct Rejected: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func inspect(url: URL) async throws -> MediaInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (duration, playable, protected) = try await asset.load(.duration, .isPlayable, .hasProtectedContent)
        if protected { throw Rejected(reason: "Protected (DRM) media can't be opened.") }
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard playable, !(videoTracks.isEmpty && audioTracks.isEmpty) else {
            throw Rejected(reason: "This file isn't in an audio or video format that iOS can play.")
        }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { throw Rejected(reason: "This file has no playable duration.") }
        if seconds > maxDuration + 0.5 {
            throw Rejected(reason: "This file is \(Format.time(seconds, tenths: false)) long. The limit is 2 hours.")
        }

        var transform = CGAffineTransform.identity
        var displaySize = CGSize.zero
        let video = videoTracks.first
        if let video {
            let (size, t) = try await video.load(.naturalSize, .preferredTransform)
            transform = t
            let r = CGRect(origin: .zero, size: size).applying(t)
            displaySize = CGSize(width: abs(r.width), height: abs(r.height))
        }

        var infos: [AudioTrackInfo] = []
        for (i, track) in audioTracks.enumerated() {
            let (descriptions, language) = try await track.load(.formatDescriptions, .languageCode)
            var channels = 2
            if let d = descriptions.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d) {
                channels = Int(asbd.pointee.mChannelsPerFrame)
            }
            let layout = channels == 1 ? "mono" : channels == 2 ? "stereo" : "\(channels) ch"
            let lang = language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }
            infos.append(AudioTrackInfo(id: i, label: "Track \(i + 1)" + (lang.map { " · \($0)" } ?? "") + " · \(layout)", channels: channels))
        }
        return MediaInfo(url: url, asset: asset, duration: seconds, videoTrack: video, videoTransform: transform,
                         displaySize: displaySize, audioTracks: infos, audioAssetTracks: audioTracks)
    }
}

/// Decodes one audio track to 48 kHz 16-bit PCM in the core's file cache, on a background
/// queue, so playback can start while the rest is still decoding.
/// Runs on a background queue while the main thread may cancel it; `cancelled` is lock-protected.
final class AudioDecodeJob: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Runs synchronously; call from a background queue. `progress` receives 0...1.
    func run(asset: AVAsset, track: AVAssetTrack, channels: Int, into source: CoreSource, duration: Double,
             progress: (Double) -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: CoreSource.sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaInspector.Rejected(reason: "This audio track can't be decoded.") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? MediaInspector.Rejected(reason: "This audio track can't be decoded.")
        }

        var scratch = [Int16](repeating: 0, count: 65536)
        var decoded: Int64 = 0
        let expected = max(1, duration * CoreSource.sampleRate)
        var lastReport = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            if isCancelled {
                reader.cancelReading()
                source.finish(complete: false)
                return
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let frames = bytes / (2 * channels)
            if frames == 0 { continue }
            if scratch.count < frames * channels { scratch = [Int16](repeating: 0, count: frames * channels) }
            let status = scratch.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * channels * 2, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { continue }
            let ok = scratch.withUnsafeBufferPointer { source.append($0.baseAddress!, frames: frames) }
            if !ok {
                reader.cancelReading()
                source.finish(complete: false)
                let message = source.writeError
                throw MediaInspector.Rejected(reason: message.isEmpty ? "Decoding stopped." : "Decoding stopped: \(message).")
            }
            decoded += Int64(frames)
            let p = min(1, Double(decoded) / expected)
            if p - lastReport >= 0.01 { lastReport = p; progress(p) }
        }
        if reader.status == .failed {
            source.finish(complete: false)
            throw reader.error ?? MediaInspector.Rejected(reason: "Decoding failed.")
        }
        source.finish(complete: true)
        progress(1)
    }
}

/// Decoded-audio caches in Library/Caches/AudioCache, reused when the same media is reopened.
enum AudioCacheStore {
    struct Meta: Codable {
        var frames: Int64
        var channels: Int
        var signature: String
    }

    static func key(mediaID: UUID, track: Int) -> String { "\(mediaID.uuidString)-t\(track)" }

    /// Identifies the underlying file version so an edited file is decoded again.
    static func signature(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? -1)-\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    static func pcmURL(_ key: String) -> URL { AppDirectories.audioCache.appendingPathComponent(key + ".pcm") }
    private static func metaURL(_ key: String) -> URL { AppDirectories.audioCache.appendingPathComponent(key + ".json") }

    static func completeMeta(_ key: String, signature: String) -> Meta? {
        guard let data = try? Data(contentsOf: metaURL(key)), let meta = try? JSONDecoder().decode(Meta.self, from: data),
              meta.signature == signature, FileManager.default.fileExists(atPath: pcmURL(key).path) else { return nil }
        return meta
    }

    static func markComplete(_ key: String, meta: Meta) {
        try? JSONEncoder().encode(meta).write(to: metaURL(key), options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: pcmURL(key).path)
    }

    static func invalidate(_ key: String) {
        try? FileManager.default.removeItem(at: metaURL(key))
    }

    /// Keeps the most recently used caches within `keep` entries, never deleting `current`.
    static func prune(keep: Int = 3, current: String) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: AppDirectories.audioCache, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let pcms = files.filter { $0.pathExtension == "pcm" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for url in pcms.dropFirst(keep) where url.deletingPathExtension().lastPathComponent != current {
            let key = url.deletingPathExtension().lastPathComponent
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: metaURL(key))
        }
    }

    static func remove(mediaID: UUID) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: AppDirectories.audioCache, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(mediaID.uuidString) {
            try? fm.removeItem(at: url)
        }
    }

    static func removeAll(except current: String?) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: AppDirectories.audioCache, includingPropertiesForKeys: nil)) ?? [] {
            if let current, url.lastPathComponent.hasPrefix(current + ".") || url.lastPathComponent.hasPrefix(current + "-") { continue }
            try? fm.removeItem(at: url)
        }
    }
}
