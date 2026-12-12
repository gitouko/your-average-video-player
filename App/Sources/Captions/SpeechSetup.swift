import AVFoundation
import Speech

/// Shared setup for Apple's on-device speech recogniser (SpeechTranscriber, iOS 26+): permission,
/// device support, US English, and the speech model, which iOS downloads once and shares.
enum SpeechSetup {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Sample format of the core's speech reader.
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
        let probe = makeTranscriber(locale: locale)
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

    /// Whole-file transcription: final results only, which are the most accurate.
    static func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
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
    static func run(seed: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> [Result] {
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
                total + editDistance(clip.reference, normalizedWords(Mishearing.shared.phrase(clip.text, inaccuracy: level, seed: seed)))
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
        let transcriber = SpeechSetup.makeTranscriber(locale: locale)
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
