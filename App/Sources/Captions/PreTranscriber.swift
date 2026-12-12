import AVFoundation
import Speech

/// Transcribes the soundtrack ahead of playback with Apple's on-device speech recognition, so
/// captions can show each word the moment it is heard. It works in passes of up to 90 s of
/// audio, starting where you are, jumping to where you seek, then filling in the rest, and it
/// follows the decoder while a file is still being prepared. Transcripts are saved with the file.
/// Main thread, except the passes themselves.
final class PreTranscriber {
    enum Event {
        case status(CaptionStatus)
        case changed
    }

    /// Called on the main queue.
    var onEvent: ((Event) -> Void)?
    private(set) var transcript = Transcript(duration: 0, signature: "")

    private var key: String?
    private var source: CoreSource?
    private var locale: Locale?
    private var preparing: Task<Void, Never>?
    private var enabled = false
    private var paused = false
    private var pass: Pass?
    private var finishing: Task<Void, Never>? // a cancelled pass still winding down
    private var playhead: Double = 0
    private var savedProgress: Double = 0

    /// One pass. Its task writes `cursor` (how far it has fed audio, in soundtrack seconds).
    final class Pass: @unchecked Sendable {
        let id = UUID()
        let start: Double
        var task: Task<Void, Never>?
        private let lock = NSLock()
        private var fed: Double

        init(start: Double) {
            self.start = start
            fed = start
        }

        var cursor: Double {
            get { lock.withLock { fed } }
            set { lock.withLock { fed = newValue } }
        }
    }

    enum Message: Sendable {
        case phrase(TranscriptPhrase)
        case covered(Double, Double)
        case failed(String)
        case finished
    }

    // MARK: Control (main thread)

    /// A new soundtrack (file or audio track). Loads its saved transcript if there is one.
    func open(source: CoreSource, key: String, signature: String, duration: Double) {
        close()
        self.source = source
        self.key = key
        transcript = TranscriptStore.load(key, signature: signature) ?? Transcript(duration: duration, signature: signature)
        transcript.duration = duration
        savedProgress = transcript.progress
        playhead = 0
        onEvent?(.changed)
        schedule()
    }

    func close() {
        stopPass()
        save()
        source = nil
        key = nil
        transcript = Transcript(duration: 0, signature: "")
        onEvent?(.changed)
    }

    /// Captions on or off. Turning them on asks for speech recognition permission the first time.
    func setEnabled(_ on: Bool) {
        enabled = on
        if on {
            prepare()
        } else {
            preparing?.cancel()
            preparing = nil
            stopPass()
        }
    }

    /// Pauses transcription (the accuracy check needs the recogniser).
    func setPaused(_ on: Bool) {
        paused = on
        if on { stopPass() } else { schedule() }
    }

    /// Called as playback moves. A jump into audio not transcribed yet, and not about to be,
    /// restarts transcription there.
    func playheadMoved(to t: Double) {
        playhead = t
        guard let pass, !transcript.isCovered(t) else { return }
        if t < pass.start - 0.5 || t > pass.cursor + 20 { restart(at: t) }
    }

    // MARK: Internals (main thread)

    private func prepare() {
        if locale != nil {
            onEvent?(.status(.on))
            schedule()
            return
        }
        guard preparing == nil else { return }
        onEvent?(.status(.preparing("Starting speech recognition…")))
        let owner = MainQueueRef(self)
        preparing = Task.detached(priority: .userInitiated) {
            do {
                let locale = try await SpeechSetup.prepare { message in
                    DispatchQueue.main.async { owner.object?.onEvent?(.status(.preparing(message))) }
                }
                DispatchQueue.main.async { owner.object?.prepared(locale) }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    guard let self = owner.object else { return }
                    self.preparing = nil
                    if self.enabled { self.onEvent?(.status(.failed(message))) }
                }
            }
        }
    }

    private func prepared(_ locale: Locale) {
        preparing = nil
        self.locale = locale
        guard enabled else { return }
        onEvent?(.status(.on))
        schedule()
    }

    private func schedule() {
        guard enabled, !paused, pass == nil, let locale, let source else { return }
        if let gap = transcript.nextGap(playhead: playhead) {
            startPass(at: gap, trusted: gap <= 0 || transcript.isCovered(gap - 0.1), source: source, locale: locale)
        } else {
            save()
        }
    }

    private func restart(at t: Double) {
        guard let locale, let source else { return }
        stopPass()
        // Start a little early; a start inside audio already transcribed is a clean boundary.
        let start = transcript.firstGap(from: max(0, t - 2)) ?? t
        startPass(at: start, trusted: start <= 0 || transcript.isCovered(start - 0.1), source: source, locale: locale)
    }

    private func startPass(at start: Double, trusted: Bool, source: CoreSource, locale: Locale) {
        let pass = Pass(start: start)
        self.pass = pass
        let stopAt = transcript.coveredStart(after: start)
        let duration = transcript.duration
        let previous = finishing
        let owner = MainQueueRef(self)
        let id = pass.id
        let deliver: @Sendable (Message) -> Void = { message in
            DispatchQueue.main.async { owner.object?.handle(message, from: id) }
        }
        pass.task = Task.detached(priority: .userInitiated) {
            await previous?.value // one recogniser at a time
            await PreTranscriber.run(pass: pass, source: source, locale: locale, duration: duration,
                                     stopAt: stopAt, trusted: trusted, deliver: deliver)
        }
    }

    private func stopPass() {
        guard let pass else { return }
        pass.task?.cancel()
        finishing = pass.task
        self.pass = nil
    }

    private func handle(_ message: Message, from id: UUID) {
        let current = id == pass?.id
        switch message {
        case let .phrase(phrase):
            // Phrases from a stopped pass are still right; keep them.
            transcript.add(phrase)
            onEvent?(.changed)
        case let .covered(start, end):
            transcript.cover(start, end)
            if transcript.progress - savedProgress >= 0.1 || transcript.isComplete { save() }
            onEvent?(.changed)
        case let .failed(message):
            guard current else { return }
            pass = nil
            onEvent?(.status(.failed(message)))
        case .finished:
            guard current else { return }
            pass = nil
            schedule()
        }
    }

    private func save() {
        guard let key, transcript.progress > savedProgress else { return }
        savedProgress = transcript.progress
        TranscriptStore.save(transcript, key: key)
    }

    // MARK: Passes (background)

    static let window = 90.0, overlap = 10.0

    /// Which recognised phrases a chunk keeps.
    struct PhraseFilter: Sendable {
        let start: Double, windowEnd: Double
        let trustedStart: Bool     // false: the chunk may begin mid-word
        let cutAtWindowEnd: Bool   // the window ends where another pass already transcribed

        func apply(_ phrase: TranscriptPhrase?) -> TranscriptPhrase? {
            guard var p = phrase, !p.words.isEmpty, p.start < windowEnd else { return nil }
            if !trustedStart && p.start < start + 0.2 { return nil }
            if cutAtWindowEnd { p.words.removeAll { $0.start >= windowEnd } }
            return p.words.isEmpty ? nil : p
        }
    }

    private static func run(pass: Pass, source: CoreSource, locale: Locale, duration: Double, stopAt: Double?,
                            trusted: Bool, deliver: @escaping @Sendable (Message) -> Void) async {
        let boundary = min(stopAt ?? duration, duration)
        var start = pass.start
        var trustedStart = trusted
        while !Task.isCancelled, start < boundary - Transcript.tolerance {
            let windowEnd = min(start + window, boundary)
            let filter = PhraseFilter(start: start, windowEnd: windowEnd, trustedStart: trustedStart,
                                      cutAtWindowEnd: stopAt != nil && windowEnd >= boundary - Transcript.tolerance)
            let chunk = await transcribe(source: source, from: start, to: min(windowEnd + overlap, duration),
                                         locale: locale, pass: pass, filter: filter, deliver: deliver)
            if Task.isCancelled { return }
            guard let chunk else {
                deliver(.failed("Captions couldn't be transcribed."))
                return
            }
            if chunk.reachedEnd {
                // The soundtrack is shorter than expected (or decoding stopped early).
                deliver(.covered(start, duration))
                break
            }
            let atBoundary = windowEnd >= boundary - Transcript.tolerance
            // Continue where the last whole phrase ended, so the next chunk starts at a pause.
            let next = atBoundary ? boundary : max(start + 1, chunk.phrases.last.map { max($0.end, windowEnd - 30) } ?? windowEnd)
            deliver(.covered(start, next))
            start = next
            trustedStart = true
        }
        if !Task.isCancelled { deliver(.finished) }
    }

    /// Transcribes [from, to) with a fresh analyzer, delivering phrases as they are recognised.
    private static func transcribe(source: CoreSource, from start: Double, to end: Double, locale: Locale, pass: Pass,
                                   filter: PhraseFilter, deliver: @escaping @Sendable (Message) -> Void) async
        -> (phrases: [TranscriptPhrase], reachedEnd: Bool)? {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let reader = CoreSpeechReader(source: source, startFrame: Int64((start * CoreSource.sampleRate).rounded())) else {
            return nil
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (inputs, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let collector = Task { () throws -> [TranscriptPhrase] in
            var kept: [TranscriptPhrase] = []
            for try await result in transcriber.results {
                guard let phrase = filter.apply(PreTranscriber.phrase(from: result, offset: start)) else { continue }
                kept.append(phrase)
                deliver(.phrase(phrase))
                deliver(.covered(start, phrase.end))
            }
            return kept
        }
        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            continuation.finish()
            collector.cancel()
            return nil
        }

        let converter = SpeechSetup.converter(to: format)
        var samples = [Float](repeating: 0, count: 8000)
        var fed = 0.0
        var reachedEnd = false
        let total = end - start
        while fed < total, !Task.isCancelled {
            let want = min(samples.count, Int(((total - fed) * 16000).rounded(.up)))
            let read = samples.withUnsafeMutableBufferPointer { reader.read(into: UnsafeMutableBufferPointer(rebasing: $0[0..<want])) }
            switch read {
            case .end:
                reachedEnd = true
            case .waiting:
                try? await Task.sleep(for: .milliseconds(100)) // the decoder is behind
            case let .samples(n):
                let buffer = samples.withUnsafeBufferPointer { SpeechSetup.buffer(UnsafeBufferPointer(rebasing: $0[0..<n])) }
                if let buffer, let converted = SpeechSetup.convert(buffer, with: converter) {
                    continuation.yield(AnalyzerInput(buffer: converted))
                }
                fed += Double(n) / 16000
                pass.cursor = start + fed
            }
            if reachedEnd { break }
        }
        continuation.finish()
        if Task.isCancelled {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            return nil
        }
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return (try await collector.value, reachedEnd)
        } catch {
            return nil
        }
    }

    /// Timed words from a final result. Words carry their own time ranges; any without one are
    /// spread over the gap around them.
    static func phrase(from result: SpeechTranscriber.Result, offset: Double) -> TranscriptPhrase? {
        let text = result.text
        var tokens: [Token] = []
        for run in text.runs {
            let parts = String(text[run.range].characters).split(whereSeparator: \.isWhitespace).map(String.init)
            guard !parts.isEmpty else { continue }
            if let range = run.audioTimeRange, range.start.isNumeric, range.end.isNumeric {
                let a = range.start.seconds, step = (range.end.seconds - a) / Double(parts.count)
                for (i, part) in parts.enumerated() {
                    tokens.append(Token(text: part, start: a + step * Double(i), end: a + step * Double(i + 1)))
                }
            } else {
                tokens += parts.map { Token(text: $0, start: nil, end: nil) }
            }
        }
        let range = result.range
        return timedPhrase(tokens, resultStart: range.start.isNumeric ? range.start.seconds : 0,
                           resultEnd: range.end.isNumeric ? range.end.seconds : 0, offset: offset)
    }

    struct Token: Equatable {
        var text: String
        var start: Double?
        var end: Double?
    }

    /// Attaches punctuation-only tokens to the word before, fills in missing times, and shifts
    /// everything by `offset` (where the chunk started in the soundtrack).
    static func timedPhrase(_ input: [Token], resultStart: Double, resultEnd: Double, offset: Double) -> TranscriptPhrase? {
        var tokens: [Token] = []
        for token in input {
            let isWord = token.text.contains { $0.isLetter || $0.isNumber }
            if !isWord, !tokens.isEmpty {
                tokens[tokens.count - 1].text += token.text
            } else {
                tokens.append(token)
            }
        }
        guard !tokens.isEmpty else { return nil }
        var i = 0
        while i < tokens.count {
            guard tokens[i].start == nil || tokens[i].end == nil else {
                i += 1
                continue
            }
            var j = i
            while j < tokens.count, tokens[j].start == nil || tokens[j].end == nil { j += 1 }
            let lo = i > 0 ? (tokens[i - 1].end ?? resultStart) : resultStart
            let hi = max(lo, j < tokens.count ? (tokens[j].start ?? resultEnd) : resultEnd)
            let step = (hi - lo) / Double(j - i)
            for k in i..<j {
                tokens[k].start = lo + step * Double(k - i)
                tokens[k].end = lo + step * Double(k - i + 1)
            }
            i = j
        }
        let words = tokens.map { TimedWord(text: $0.text, start: offset + ($0.start ?? 0), end: offset + ($0.end ?? 0)) }
        return TranscriptPhrase(words: words)
    }
}
