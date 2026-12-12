import AVFoundation
import Speech

/// Shared setup for Apple's on-device speech recogniser (SpeechTranscriber, iOS 26+): permission,
/// device support, US English, and the speech model, which iOS downloads once and shares.
enum SpeechSetup {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Sample format of the core's recognition feed.
    static let feedFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    /// Asks for speech recognition permission if needed, checks the device, and installs the
    /// English model. `progress` receives a short status line while something slow happens.
    static func prepare(progress: @escaping @Sendable (String) -> Void) async throws -> Locale {
        switch await authorization() {
        case .authorized: break
        case .denied, .restricted:
            throw Failure(message: "Captions need speech recognition. Turn it on in Settings → Privacy & Security → Speech Recognition.")
        default:
            throw Failure(message: "Captions need speech recognition permission.")
        }
        guard SpeechTranscriber.isAvailable else {
            throw Failure(message: "This iPhone can't run Apple's on-device speech recognition.")
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw Failure(message: "English speech recognition isn't available on this iPhone.")
        }
        let probe = makeTranscriber(locale: locale, live: false)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                progress("Downloading the English speech model…")
                try await request.downloadAndInstall()
            }
        } catch {
            throw Failure(message: "The English speech model couldn't be downloaded: \(error.localizedDescription)")
        }
        return locale
    }

    /// Live captions report tentative results so words can appear while a phrase is spoken.
    /// `fastResults` is left off: it trades accuracy for speed.
    static func makeTranscriber(locale: Locale, live: Bool) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [],
                          reportingOptions: live ? [.volatileResults] : [], attributeOptions: [])
    }

    static func authorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    static func buffer(_ samples: UnsafeBufferPointer<Float>) -> AVAudioPCMBuffer? {
        guard let base = samples.baseAddress, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: feedFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        channel.update(from: base, count: samples.count)
        return buffer
    }

    /// Converts a feed buffer to the analyzer's format when they differ.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        if ratio == 1 {
            // Same rate (the usual case): sample format only.
            do { try converter.convert(to: out, from: buffer) } catch { return nil }
            return out.frameLength == 0 ? nil : out
        }
        final class Supply { var done = false }
        let supply = Supply()
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supply.done {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supply.done = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    static func converter(to format: AVAudioFormat) -> AVAudioConverter? {
        format == feedFormat ? nil : AVAudioConverter(from: feedFormat, to: format)
    }
}

/// Live captions: reads what you hear from the core (16 kHz, with caption inaccuracy applied),
/// feeds it to SpeechAnalyzer, and reports tentative and final text on the main queue.
final class SpeechCaptioner: @unchecked Sendable {
    enum Event: Equatable {
        case preparing(String)
        case running
        case failed(String)
        case result(text: String, isFinal: Bool)
    }

    /// Called on the main queue.
    var onEvent: ((Event) -> Void)?

    private let core: CorePlayer
    private var task: Task<Void, Never>?
    private var stopping: Task<Void, Never>? // a stopped session still tearing down
    private let lock = NSLock()
    private var fedSeconds = 0.0    // analyzer input time fed so far (feed task)
    private var ignoreBefore = 0.0  // results ending before this belong to cleared captions

    init(core: CorePlayer) { self.core = core }

    var isStarted: Bool { task != nil }

    /// Main thread.
    func start() {
        guard task == nil else { return }
        // The core's feed has one reader: wait until a stopped session has finished reading.
        let previous = stopping
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await previous?.value
            await self?.run()
        }
    }

    /// Main thread.
    func stop() {
        task?.cancel()
        stopping = task
        task = nil
        core.setRecognitionActive(false)
    }

    /// Main thread: results for audio heard so far are no longer wanted (new file, cleared captions).
    func discardPending() {
        lock.withLock { ignoreBefore = fedSeconds }
    }

    private func report(_ event: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }

    private func run() async {
        let locale: Locale
        do {
            locale = try await SpeechSetup.prepare { [weak self] in self?.report(.preparing($0)) }
        } catch {
            report(.failed(error.localizedDescription))
            return
        }
        let transcriber = SpeechSetup.makeTranscriber(locale: locale, live: true)
        guard !Task.isCancelled,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            if !Task.isCancelled { report(.failed("Speech recognition has no usable audio format.")) }
            return
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (inputs, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: inputs)
        } catch {
            report(.failed("Speech recognition couldn't start: \(error.localizedDescription)"))
            return
        }

        let results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.deliver(String(result.text.characters), isFinal: result.isFinal, end: result.range.end.seconds)
                }
            } catch {
                if !Task.isCancelled { self?.report(.failed("Speech recognition stopped: \(error.localizedDescription)")) }
            }
        }

        lock.withLock {
            fedSeconds = 0
            ignoreBefore = 0
        }
        core.resetRecognition()
        core.setRecognitionActive(true)
        report(.running)
        await feed(analyzer: analyzer, continuation: continuation, converter: SpeechSetup.converter(to: format))

        core.setRecognitionActive(false)
        continuation.finish()
        results.cancel()
        await analyzer.cancelAndFinishNow()
    }

    private func deliver(_ text: String, isFinal: Bool, end: Double) {
        let stale = lock.withLock { end.isFinite && end <= ignoreBefore }
        if !stale { report(.result(text: text, isFinal: isFinal)) }
    }

    /// Polls the core every 40 ms. Phrases are closed (finalized) at every break in what you hear
    /// (seek, loop, pause) and after 0.6 s without new audio, so a paused phrase doesn't hang.
    private func feed(analyzer: SpeechAnalyzer, continuation: AsyncStream<AnalyzerInput>.Continuation,
                      converter: AVAudioConverter?) async {
        var scratch = [Float](repeating: 0, count: 1600)
        var fed = 0.0, finalized = 0.0
        var idleSince: Date?
        let timescale = CMTimeScale(16000)

        func finalize() async {
            guard fed > finalized else { return }
            try? await analyzer.finalize(through: CMTime(seconds: fed, preferredTimescale: timescale))
            finalized = fed
        }

        while !Task.isCancelled {
            var heardSomething = false
            while !Task.isCancelled {
                let chunk = scratch.withUnsafeMutableBufferPointer { core.readRecognition(into: $0) }
                if chunk.count == 0 { break }
                heardSomething = true
                if chunk.breakBefore { await finalize() }
                let input = scratch.withUnsafeBufferPointer { all in
                    SpeechSetup.buffer(UnsafeBufferPointer(rebasing: all[0..<chunk.count]))
                }
                if let input, let converted = SpeechSetup.convert(input, with: converter) {
                    continuation.yield(AnalyzerInput(buffer: converted))
                }
                fed += Double(chunk.count) / 16000
                let total = fed
                lock.withLock { fedSeconds = total }
            }
            if heardSomething {
                idleSince = nil
            } else if let since = idleSince {
                if Date().timeIntervalSince(since) > 0.6 { await finalize() }
            } else {
                idleSince = Date()
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
    }
}

/// On-device accuracy check: runs bundled LibriVox speech (public domain; the same clips the
/// earlier PocketSphinx engine was measured on) through the recogniser and the caption inaccuracy.
enum CaptionAccuracy {
    struct Result: Identifiable, Equatable {
        let inaccuracy: Double
        let wordsRight: Double // 1 - word error rate, floored at 0
        var id: Double { inaccuracy }
    }

    static let levels: [Double] = [0, 0.25, 0.5, 0.75, 1]

    private static let clips: [(file: String, text: String)] = [
        ("sense_and_sensibility_01_austen_64kb-0870", "and mister john dashwood had then leisure to consider how much there might be prudently in his power to do for them"),
        ("sense_and_sensibility_01_austen_64kb-0880", "he was not an ill disposed young man"),
        ("sense_and_sensibility_01_austen_64kb-0890", "unless to be rather cold hearted and rather selfish is to be ill disposed"),
        ("sense_and_sensibility_01_austen_64kb-0920", "had he married a more a amiable woman he might have been made still more respectable than he was"),
        ("sense_and_sensibility_01_austen_64kb-0930", "he might even have been made amiable himself"),
    ]

    /// `progress` gets a fraction and a status line (any thread).
    /// Transcribes each clip once, then applies each inaccuracy level to the transcript exactly as
    /// live captions do.
    static func run(progress: @escaping @Sendable (Double, String) -> Void) async throws -> [Result] {
        let locale = try await SpeechSetup.prepare { progress(0, $0) }
        try Mishearing.shared.loadNow()
        var heard: [(reference: [String], text: String)] = []
        for (i, clip) in clips.enumerated() {
            try Task.checkCancellation()
            progress(Double(i) / Double(clips.count), "Listening to clip \(i + 1) of \(clips.count)…")
            let samples = try load(clip.file)
            let text = try await transcribe(samples, locale: locale)
            heard.append((normalizedWords(clip.text), text))
        }
        let words = Double(heard.reduce(0) { $0 + $1.reference.count })
        let results = levels.map { level in
            let errors = heard.reduce(0) { total, clip in
                total + editDistance(clip.reference, normalizedWords(Mishearing.shared.phrase(clip.text, inaccuracy: level)))
            }
            return Result(inaccuracy: level, wordsRight: max(0, 1 - Double(errors) / max(words, 1)))
        }
        progress(1, "Done")
        return results
    }

    private static func load(_ name: String) throws -> [Float] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else {
            throw SpeechSetup.Failure(message: "Test speech is missing from this build.")
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw SpeechSetup.Failure(message: "Test speech has an unexpected format.")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    private static func transcribe(_ samples: [Float], locale: Locale) async throws -> String {
        let transcriber = SpeechSetup.makeTranscriber(locale: locale, live: false)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechSetup.Failure(message: "Speech recognition has no usable audio format.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (inputs, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let collector = Task { () throws -> String in
            var pieces: [String] = []
            for try await result in transcriber.results where result.isFinal { pieces.append(String(result.text.characters)) }
            return pieces.joined(separator: " ")
        }
        try await analyzer.start(inputSequence: inputs)
        let buffer = samples.withUnsafeBufferPointer { SpeechSetup.buffer($0) }
        if let buffer, let converted = SpeechSetup.convert(buffer, with: SpeechSetup.converter(to: format)) {
            continuation.yield(AnalyzerInput(buffer: converted))
        }
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await collector.value
    }

    // MARK: Word error rate

    /// Spoken-form words: lower case, hyphens split, punctuation dropped, common titles expanded.
    static func normalizedWords(_ text: String) -> [String] {
        let expansions = ["mr": "mister", "mrs": "missus", "dr": "doctor"]
        let cleaned = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
        return String(cleaned).split(separator: " ").map { word in
            let w = word.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            return expansions[w] ?? w
        }.filter { !$0.isEmpty }
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty else { return b.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            if b.isEmpty { continue }
            for j in 1...b.count {
                let current = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = row[j]
                row[j] = current
            }
        }
        return row[b.count]
    }

    static func wordErrorRate(reference: String, hypothesis: String) -> Double {
        let r = normalizedWords(reference)
        return Double(editDistance(r, normalizedWords(hypothesis))) / Double(max(r.count, 1))
    }
}
