import Foundation
import MediaPlayer

/// Where a media item lives. The app opens files in place where it can and keeps a private
/// copy only when the system hands over a temporary file (Photos picker, camera).
enum MediaReference: Codable, Equatable {
    case bookmark(Data)            // Files / document provider, opened in place
    case appCopy(String)           // file name inside Library/Imported (owned by the app)
    case musicLibrary(UInt64)      // MPMediaItem persistent ID

    var ownsFile: Bool { if case .appCopy = self { return true } else { return false } }
}

struct Marker: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double
    var name: String
}

/// Per-media playback state restored when the item is reopened.
struct MediaState: Codable, Equatable {
    var position: Double = 0
    var speed: Double = 1
    var pitch: Double = 0
    var pitchMode = PitchMode.independent
    var loopStart: Double?
    var loopEnd: Double?
    var loopEnabled = false
    var markers: [Marker] = []
    var waveformSpan: Double?
    var audioTrackIndex = 0
    var channelMode = ChannelMode.stereo

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MediaState()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        position = value(.position, d.position)
        speed = value(.speed, d.speed)
        pitch = value(.pitch, d.pitch)
        pitchMode = value(.pitchMode, d.pitchMode)
        loopStart = value(.loopStart, d.loopStart)
        loopEnd = value(.loopEnd, d.loopEnd)
        loopEnabled = value(.loopEnabled, d.loopEnabled)
        markers = value(.markers, d.markers)
        waveformSpan = value(.waveformSpan, d.waveformSpan)
        audioTrackIndex = value(.audioTrackIndex, d.audioTrackIndex)
        channelMode = value(.channelMode, d.channelMode)
        validate()
    }

    mutating func validate(duration: Double? = nil) {
        let upper = duration ?? 7200
        position = position.isFinite ? position.clamped(to: 0...upper) : 0
        speed = speed.isFinite ? speed.clamped(to: -10...10) : 1
        pitch = pitch.isFinite ? pitch.clamped(to: -36...36) : 0
        if let a = loopStart, let b = loopEnd, a.isFinite, b.isFinite, b > a {
            loopStart = a.clamped(to: 0...upper)
            loopEnd = b.clamped(to: 0...upper)
        } else {
            loopStart = nil; loopEnd = nil; loopEnabled = false
        }
        markers = markers.filter { $0.time.isFinite && $0.time >= 0 && $0.time <= upper }.sorted { $0.time < $1.time }
        audioTrackIndex = max(0, audioTrackIndex)
    }
}

struct MediaItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var reference: MediaReference
    var duration: Double
    var hasVideo: Bool
    var lastOpened = Date()
    var state = MediaState()
}

/// Recently opened media with their per-media state, stored as JSON in Application Support.
final class MediaLibrary {
    private(set) var items: [MediaItem] = []
    private let fileURL: URL
    static let maxItems = 50

    init(directory: URL = AppDirectories.support) {
        fileURL = directory.appendingPathComponent("library.json")
        if let data = try? Data(contentsOf: fileURL), let decoded = try? JSONDecoder().decode([MediaItem].self, from: data) {
            items = decoded
        }
    }

    func item(id: UUID) -> MediaItem? { items.first { $0.id == id } }

    func upsert(_ item: MediaItem) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        if items.count > MediaLibrary.maxItems {
            for dropped in items[MediaLibrary.maxItems...] { MediaLibrary.deleteOwnedFile(of: dropped) }
            items.removeLast(items.count - MediaLibrary.maxItems)
        }
        save()
    }

    func updateState(id: UUID, _ state: MediaState) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state != state else { return }
        items[i].state = state
        save()
    }

    func remove(id: UUID) {
        if let item = item(id: id) { MediaLibrary.deleteOwnedFile(of: item) }
        items.removeAll { $0.id == id }
        save()
    }

    /// Finds an existing entry for the same Files bookmark target or Music item.
    func existing(matching reference: MediaReference, resolvedURL: URL?) -> MediaItem? {
        items.first { item in
            switch (item.reference, reference) {
            case let (.musicLibrary(a), .musicLibrary(b)): return a == b
            case (.bookmark, .bookmark):
                guard let url = resolvedURL, let other = try? MediaResolver.resolve(item.reference) else { return false }
                other.stopAccessing()
                return other.url.standardizedFileURL == url.standardizedFileURL
            default: return false
            }
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("MediaLibrary save failed: \(error.localizedDescription)")
        }
    }

    static func deleteOwnedFile(of item: MediaItem) {
        if case let .appCopy(name) = item.reference {
            try? FileManager.default.removeItem(at: AppDirectories.imported.appendingPathComponent(name))
        }
    }
}

/// A resolved media URL; call stopAccessing() when done with security-scoped files.
struct ResolvedMedia {
    let url: URL
    let securityScoped: Bool
    func stopAccessing() { if securityScoped { url.stopAccessingSecurityScopedResource() } }
}

enum MediaResolver {
    struct Unavailable: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func resolve(_ reference: MediaReference) throws -> ResolvedMedia {
        switch reference {
        case let .bookmark(data):
            var stale = false
            let url: URL
            do {
                url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch {
                throw Unavailable(reason: "The file could not be found. It may have been moved, renamed or deleted.")
            }
            let scoped = url.startAccessingSecurityScopedResource()
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                throw Unavailable(reason: "The file is no longer accessible. Open it again from Files.")
            }
            return ResolvedMedia(url: url, securityScoped: scoped)
        case let .appCopy(name):
            let url = AppDirectories.imported.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw Unavailable(reason: "The imported copy of this video was deleted.") }
            return ResolvedMedia(url: url, securityScoped: false)
        case let .musicLibrary(id):
            let query = MPMediaQuery.songs()
            query.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: id), forProperty: MPMediaItemPropertyPersistentID))
            guard let item = query.items?.first else { throw Unavailable(reason: "This song is no longer in your music library.") }
            guard let url = item.assetURL else {
                throw Unavailable(reason: "This song can't be opened: protected Apple Music tracks and songs not downloaded to this device are not accessible to other apps.")
            }
            return ResolvedMedia(url: url, securityScoped: false)
        }
    }

    static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

enum AppDirectories {
    static let support: URL = make(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    static let imported: URL = make(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Imported"))
    static let audioCache: URL = make(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AudioCache"))
    /// Visible in the Files app (UIFileSharingEnabled / LSSupportsOpeningDocumentsInPlace).
    static let recordings: URL = make(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Recordings"))
    static let exports: URL = make(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Exports"))

    private static func make(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func freeSpace() -> Int64 {
        let values = try? support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func size(of directory: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

struct PlaybackPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var speed: Double
    var pitch: Double
    var pitchMode: PitchMode
}

enum PresetStore {
    private static let key = "presets.v1"

    static func load(from defaults: UserDefaults = .standard) -> [PlaybackPreset] {
        guard let data = defaults.data(forKey: key), let p = try? JSONDecoder().decode([PlaybackPreset].self, from: data) else { return [] }
        return p.filter { $0.speed.isFinite && $0.pitch.isFinite }.map {
            var x = $0
            x.speed = x.speed.clamped(to: -10...10)
            x.pitch = x.pitch.clamped(to: -36...36)
            return x
        }
    }

    static func save(_ presets: [PlaybackPreset], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: key) }
    }
}
