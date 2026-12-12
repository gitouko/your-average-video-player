import SwiftUI
import UIKit

/// RGBA colour that can be stored.
struct StoredColor: Codable, Equatable {
    var red: Double, green: Double, blue: Double, alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }

    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
    var color: Color { Color(uiColor: uiColor) }

    static let white = StoredColor(red: 1, green: 1, blue: 1)
    static let black = StoredColor(red: 0, green: 0, blue: 0)

    static let textPalette: [(name: String, color: StoredColor)] = [
        ("White", .white), ("Yellow", StoredColor(red: 1, green: 0.86, blue: 0.2)),
        ("Cyan", StoredColor(red: 0.35, green: 0.9, blue: 1)), ("Green", StoredColor(red: 0.45, green: 1, blue: 0.45)),
        ("Pink", StoredColor(red: 1, green: 0.5, blue: 0.8)), ("Orange", StoredColor(red: 1, green: 0.62, blue: 0.11)),
        ("Black", .black),
    ]
    static let backgroundPalette: [(name: String, color: StoredColor)] = [
        ("Black", .black), ("Dark grey", StoredColor(red: 0.2, green: 0.2, blue: 0.22)),
        ("Navy", StoredColor(red: 0.05, green: 0.1, blue: 0.3)), ("Purple", StoredColor(red: 0.3, green: 0.1, blue: 0.4)),
        ("White", .white),
    ]
}

enum ThemeChoice: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum CaptionMode: String, Codable, CaseIterable, Identifiable {
    case wordByWord, phrases
    var id: String { rawValue }
    var label: String { self == .wordByWord ? "Word by word" : "Whole phrases" }
}

enum CaptionPosition: String, Codable, CaseIterable, Identifiable {
    case top, middle, bottom
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

struct CaptionStyle: Codable, Equatable {
    var fontName = CaptionStyle.fonts[0]
    var fontSize: Double = 22
    var textColor = StoredColor.white
    var backgroundColor = StoredColor.black
    var backgroundOpacity: Double = 0.6
    var position = CaptionPosition.bottom
    var maxLines = 2
    var persistence: Double = 4 // seconds a finished phrase stays on screen

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptionStyle()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        fontName = value(.fontName, d.fontName)
        fontSize = value(.fontSize, d.fontSize)
        textColor = value(.textColor, d.textColor)
        backgroundColor = value(.backgroundColor, d.backgroundColor)
        backgroundOpacity = value(.backgroundOpacity, d.backgroundOpacity)
        position = value(.position, d.position)
        maxLines = value(.maxLines, d.maxLines)
        persistence = value(.persistence, d.persistence)
        validate()
    }

    static let fonts = ["System", "Rounded", "Serif", "Monospaced", "Avenir Next", "Chalkboard SE", "Futura", "Georgia", "Marker Felt", "Noteworthy"]
    static let sizeRange: ClosedRange<Double> = 12...48
    static let linesRange = 1...6
    static let persistenceRange: ClosedRange<Double> = 1...15

    func uiFont(scale: CGFloat = 1) -> UIFont {
        let size = CGFloat(fontSize) * scale
        let base = UIFont.systemFont(ofSize: size, weight: .semibold)
        switch fontName {
        case "System": return base
        case "Rounded": return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        case "Serif": return base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
        case "Monospaced": return UIFont.monospacedSystemFont(ofSize: size, weight: .semibold)
        default: return UIFont(name: fontName, size: size) ?? base
        }
    }

    /// Clamps values read from storage.
    mutating func validate() {
        if !CaptionStyle.fonts.contains(fontName) { fontName = CaptionStyle.fonts[0] }
        fontSize = fontSize.clamped(to: CaptionStyle.sizeRange)
        backgroundOpacity = backgroundOpacity.clamped(to: 0...1)
        maxLines = min(max(maxLines, CaptionStyle.linesRange.lowerBound), CaptionStyle.linesRange.upperBound)
        persistence = persistence.clamped(to: CaptionStyle.persistenceRange)
    }
}

enum RecordingAudioFormat: String, Codable, CaseIterable, Identifiable {
    case m4a, wav
    var id: String { rawValue }
    var label: String { self == .m4a ? "M4A (AAC)" : "WAV (16-bit)" }
    var fileExtension: String { rawValue }
}

/// Global preferences. Decoding tolerates missing or invalid fields so stored settings survive
/// app updates; each field falls back to its default.
struct AppSettings: Codable, Equatable {
    var theme = ThemeChoice.system
    var defaultSpeed: Double = 1
    var defaultPitch: Double = 0
    var defaultPitchMode = PitchMode.independent
    var restoreMediaState = true
    var volume: Double = 1

    var captionsEnabled = true
    var captionMode = CaptionMode.wordByWord
    var captionInaccuracy: Double = 0 // 0...1
    var captionEffects = true // speed, pitch, freezes and reverse also make captions mishear
    var captionSeed = "" // each seed mishears its own words; empty: the default choices
    var captionStyle = CaptionStyle()

    var recordingAudioFormat = RecordingAudioFormat.m4a
    var recordCaptions = true
    var showSpectrum = false
    var waveformSpan: Double = 8 // seconds visible in the detail waveform by default

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        theme = value(.theme, d.theme)
        defaultSpeed = value(.defaultSpeed, d.defaultSpeed)
        defaultPitch = value(.defaultPitch, d.defaultPitch)
        defaultPitchMode = value(.defaultPitchMode, d.defaultPitchMode)
        restoreMediaState = value(.restoreMediaState, d.restoreMediaState)
        volume = value(.volume, d.volume)
        captionsEnabled = value(.captionsEnabled, d.captionsEnabled)
        captionMode = value(.captionMode, d.captionMode)
        captionInaccuracy = value(.captionInaccuracy, d.captionInaccuracy)
        captionEffects = value(.captionEffects, d.captionEffects)
        captionSeed = value(.captionSeed, d.captionSeed)
        captionStyle = value(.captionStyle, d.captionStyle)
        recordingAudioFormat = value(.recordingAudioFormat, d.recordingAudioFormat)
        recordCaptions = value(.recordCaptions, d.recordCaptions)
        showSpectrum = value(.showSpectrum, d.showSpectrum)
        waveformSpan = value(.waveformSpan, d.waveformSpan)
        validate()
    }

    mutating func validate() {
        defaultSpeed = defaultSpeed.isFinite ? defaultSpeed.clamped(to: -10...10) : 1
        defaultPitch = defaultPitch.isFinite ? defaultPitch.clamped(to: -36...36) : 0
        volume = volume.isFinite ? volume.clamped(to: 0...1) : 1
        captionInaccuracy = captionInaccuracy.isFinite ? (captionInaccuracy * 100).rounded().clamped(to: 0...100) / 100 : 0
        waveformSpan = waveformSpan.isFinite ? waveformSpan.clamped(to: 0.5...120) : 8
        captionStyle.validate()
        if captionSeed.count > CaptionSeed.maxLength { captionSeed = String(captionSeed.prefix(CaptionSeed.maxLength)) }
    }

    /// The seed as used for mishearing (surrounding spaces don't count).
    var effectiveCaptionSeed: String { captionSeed.trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum CaptionSeed {
    static let maxLength = 40
    static func random() -> String { String(Int.random(in: 100_000...999_999)) }
}

/// Loads and saves settings in UserDefaults.
enum SettingsStore {
    private static let key = "settings.v1"

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    static func save(_ settings: AppSettings, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
