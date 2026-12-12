import Foundation

/// A word of the transcript, timed in seconds of the soundtrack.
struct TimedWord: Codable, Equatable {
    var text: String
    var start: Double
    var end: Double

    private enum CodingKeys: String, CodingKey { case text = "w", start = "s", end = "e" }
}

/// One recogniser result: roughly a sentence.
struct TranscriptPhrase: Codable, Equatable {
    var words: [TimedWord]
    var start: Double { words.first?.start ?? 0 }
    var end: Double { words.last?.end ?? 0 }
}

/// Captions transcribed ahead of playback: phrases in time order, and the stretches of the
/// soundtrack that have been transcribed (the rest is still to do).
struct Transcript: Codable, Equatable {
    struct Span: Codable, Equatable {
        var start: Double
        var end: Double
    }

    static let currentVersion = 1
    /// Gaps shorter than this between transcribed stretches count as joined.
    static let tolerance = 0.05

    var version = Transcript.currentVersion
    var signature = ""
    var duration: Double = 0
    private(set) var phrases: [TranscriptPhrase] = []
    private(set) var covered: [Span] = []

    init(duration: Double, signature: String) {
        self.duration = duration
        self.signature = signature
    }

    var progress: Double {
        guard duration > 0 else { return 1 }
        return min(1, covered.reduce(0) { $0 + $1.end - $1.start } / duration)
    }

    var isComplete: Bool { firstGap(from: 0) == nil }

    func isCovered(_ t: Double) -> Bool {
        covered.contains { $0.start - Self.tolerance <= t && t < $0.end }
    }

    /// Adds a phrase unless it starts in audio another pass has already transcribed.
    mutating func add(_ phrase: TranscriptPhrase) {
        guard !phrase.words.isEmpty, !isCovered(phrase.start) else { return }
        let i = phrases.firstIndex { $0.start > phrase.start } ?? phrases.count
        phrases.insert(phrase, at: i)
    }

    /// Marks [start, end) as transcribed.
    mutating func cover(_ start: Double, _ end: Double) {
        guard end > start else { return }
        var spans = covered + [Span(start: max(0, start), end: duration > 0 ? min(end, duration) : end)]
        spans.sort { $0.start < $1.start }
        var merged: [Span] = []
        for s in spans {
            if let last = merged.last, s.start <= last.end + Self.tolerance {
                merged[merged.count - 1].end = max(last.end, s.end)
            } else {
                merged.append(s)
            }
        }
        covered = merged
    }

    /// Start of the first stretch not yet transcribed at or after `t`; nil if there is none.
    func firstGap(from t: Double) -> Double? {
        var x = max(0, t)
        for s in covered where s.start - Self.tolerance <= x && x < s.end { x = s.end }
        return x < duration - Self.tolerance ? x : nil
    }

    /// Where to transcribe next: the first gap after the playhead, then any gap from the start.
    func nextGap(playhead: Double) -> Double? { firstGap(from: playhead) ?? firstGap(from: 0) }

    /// Start of the next transcribed stretch after `t`, where a pass starting at `t` can stop.
    func coveredStart(after t: Double) -> Double? { covered.first { $0.start > t + Self.tolerance }?.start }

    /// Index of the last phrase starting at or before `t`.
    func phraseIndex(atOrBefore t: Double) -> Int? {
        var lo = 0, hi = phrases.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if phrases[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }
}

/// Saved transcripts, next to the decoded audio (cleared with it in Settings → Storage).
enum TranscriptStore {
    static func url(_ key: String) -> URL { AppDirectories.audioCache.appendingPathComponent(key + "-captions.json") }

    static func load(_ key: String, signature: String) -> Transcript? {
        guard let data = try? Data(contentsOf: url(key)),
              let t = try? JSONDecoder().decode(Transcript.self, from: data),
              t.version == Transcript.currentVersion, t.signature == signature else { return nil }
        return t
    }

    static func save(_ transcript: Transcript, key: String) {
        let target = url(key)
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(transcript) { try? data.write(to: target, options: .atomic) }
        }
    }
}

/// What the captions show at a moment of the soundtrack. Words appear as they are heard: going
/// forwards, a word shows once playback reaches its start; going backwards, once playback has
/// passed back over it, in the order heard. A phrase stays for `persistence` seconds of
/// soundtrack after it was last heard.
enum CaptionTimeline {
    static func blocks(_ transcript: Transcript, at time: Double, reverse: Bool, mode: CaptionMode,
                       persistence: Double, backwards: Bool, inaccuracy: Double, seed: String = "") -> [String] {
        let phrases = transcript.phrases
        var out: [[String]] = []
        if !reverse {
            guard let i = transcript.phraseIndex(atOrBefore: time) else { return [] }
            for k in [i - 1, i] where k >= 0 {
                let p = phrases[k]
                guard time - p.end <= persistence else { continue }
                let words = k == i && mode == .wordByWord ? p.words.filter { $0.start <= time } : p.words
                out.append(words.map(\.text))
            }
        } else {
            // The phrase playback is in, or the next one ahead of it (just passed going backwards).
            var j = transcript.phraseIndex(atOrBefore: time) ?? 0
            if j < phrases.count, phrases[j].end < time { j += 1 }
            for k in [j + 1, j] where k < phrases.count {
                let p = phrases[k]
                guard p.start - time <= persistence else { continue }
                let heard = k == j && mode == .wordByWord ? p.words.filter { $0.end > time } : p.words
                out.append(backwards ? heard.reversed().map { Mishearing.shared.backwards(Self.bare($0.text)) } : heard.map(\.text))
            }
        }
        return out.filter { !$0.isEmpty }.map { words in
            let phrase = words.joined(separator: " ")
            return inaccuracy > 0 ? Mishearing.shared.phrase(phrase, inaccuracy: inaccuracy, seed: seed) : phrase
        }
    }

    /// The word without surrounding punctuation (punctuation reads oddly reversed).
    static func bare(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’")).inverted)
    }
}

/// How far the sound is bent, as extra caption inaccuracy ("Effects make captions mishear"):
/// speed away from 1x and pitch away from 0 add to the slider, and a freeze makes the held words
/// drift into sound-alikes over about four seconds. Also tracks the direction of playback.
struct CaptionEffects {
    private(set) var rate: Double = 1        // seconds of soundtrack per second, smoothed
    private(set) var reverse = false
    private(set) var frozenFor: Double = 0
    private var last: (time: Double, position: Double)?

    /// `moving`: playing or scrubbing (a pause is not an effect).
    mutating func update(position: Double, now: Double, moving: Bool) {
        defer { last = (now, position) }
        guard let previous = last, now > previous.time else { return }
        let dt = now - previous.time, dp = position - previous.position
        guard moving else {
            frozenFor = 0
            return
        }
        if abs(dp) > 2 { return } // a jump, not a speed
        rate += (dp / dt - rate) * min(1, dt / 0.25)
        if abs(rate) < 0.05 { frozenFor += dt } else { frozenFor = 0 }
        if rate < -0.05 { reverse = true } else if rate > 0.05 { reverse = false }
    }

    mutating func reset() {
        rate = 1
        reverse = false
        frozenFor = 0
        last = nil
    }

    static func extraInaccuracy(rate: Double, semitones: Double, frozenFor: Double) -> Double {
        let speed = abs(rate) < 0.05 ? 0 : 0.25 * abs(log2(min(10, max(0.1, abs(rate)))))
        let pitch = 0.25 * min(abs(semitones), 36) / 12
        let freeze = min(1, frozenFor / 4)
        return speed + pitch + freeze
    }

    /// Slider plus effects, capped at 100 % and kept to 5 % steps so captions don't jitter.
    func inaccuracy(slider: Double, semitones: Double, enabled: Bool) -> Double {
        let extra = enabled ? Self.extraInaccuracy(rate: rate, semitones: semitones, frozenFor: frozenFor) : 0
        return (min(1, slider + extra) * 20).rounded() / 20
    }
}
