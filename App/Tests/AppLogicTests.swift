import XCTest
@testable import YourAverageVideoPlayer

final class CaptionComposerTests: XCTestCase {
    private func segment(_ id: UInt64, final: Bool, updated: Double, _ words: [(String, Bool)]) -> CaptionSnapshot.Segment {
        .init(id: id, final: final, updated: updated, words: words.map { .init(text: $0.0, stable: $0.1) })
    }

    func testFinishedPhrasesExpireAfterPersistence() {
        let s = CaptionSnapshot(segments: [
            segment(1, final: true, updated: 2, [("old", true)]),
            segment(2, final: true, updated: 9, [("recent", true), ("phrase", true)]),
        ])
        XCTAssertEqual(CaptionComposer.blocks(s, mode: .phrases, persistence: 4, now: 10), ["recent phrase"])
    }

    func testWordByWordShowsOnlyStableLeadingWords() {
        let s = CaptionSnapshot(segments: [
            segment(1, final: false, updated: 5, [("going", true), ("to", true), ("thee", false), ("store", true)]),
        ])
        XCTAssertEqual(CaptionComposer.blocks(s, mode: .wordByWord, persistence: 4, now: 5), ["going to"])
        XCTAssertEqual(CaptionComposer.blocks(s, mode: .phrases, persistence: 4, now: 5), [])
    }

    func testTranscriptRevealsSettledWordsAndKeepsThemShown() {
        var t = CaptionTranscript()
        t.apply(text: "going to the", isFinal: false, now: 0)
        t.advance(now: 0.1)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 0.1), [])
        t.advance(now: 0.3)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 0.3), ["going to the"])
        // Capitals and punctuation are not a change; a new word waits until it settles.
        t.apply(text: "Going to the store", isFinal: false, now: 0.35)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 0.35), ["Going to the"])
        // A revised word that was already shown stays shown with its new spelling.
        t.apply(text: "Going to their store", isFinal: false, now: 0.4)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 0.4), ["Going to their"])
        t.advance(now: 0.7)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 0.7), ["Going to their store"])
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .phrases, persistence: 4, now: 0.7), [])
    }

    func testFinalResultKeepsTheRestOfThePhraseInProgress() {
        var t = CaptionTranscript()
        t.apply(text: "the quick brown fox jumps", isFinal: false, now: 0)
        t.apply(text: "The quick brown fox.", isFinal: true, now: 1)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .phrases, persistence: 4, now: 1), ["The quick brown fox."])
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 1), ["The quick brown fox.", "jumps"])
        // A final that doesn't match the phrase in progress replaces it.
        t.apply(text: "over the hill", isFinal: false, now: 2)
        t.apply(text: "Something else.", isFinal: true, now: 2.1)
        XCTAssertEqual(CaptionComposer.blocks(t.snapshot, mode: .wordByWord, persistence: 4, now: 2.1), ["The quick brown fox.", "Something else."])
    }

    func testOldPhrasesAreForgotten() {
        var t = CaptionTranscript()
        t.apply(text: "first.", isFinal: true, now: 0)
        t.apply(text: "second.", isFinal: true, now: 15)
        t.advance(now: CaptionTranscript.keepSeconds + 1)
        XCTAssertEqual(t.finals.map { $0.words.first?.text }, ["second."])
        t.clear()
        XCTAssertTrue(t.isEmpty)
    }

    func testWordErrorRateCountsSubstitutionsInsertionsAndDeletions() {
        XCTAssertEqual(CaptionAccuracy.wordErrorRate(reference: "and mister john dashwood", hypothesis: "And Mr. John Dashwood"), 0)
        XCTAssertEqual(CaptionAccuracy.wordErrorRate(reference: "he was not an ill disposed young man", hypothesis: "He was not an ill-disposed young man."), 0)
        XCTAssertEqual(CaptionAccuracy.wordErrorRate(reference: "a b c d", hypothesis: "a x c"), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CaptionAccuracy.wordErrorRate(reference: "a b", hypothesis: "a b c d"), 1, accuracy: 1e-9)
    }

    func testWrapKeepsWordsWhole() {
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 20)]
        let lines = CaptionRenderer.wrap("the quick brown fox jumps over the lazy dog", width: 120, attributes: attrs)
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertEqual(lines.joined(separator: " "), "the quick brown fox jumps over the lazy dog")
    }
}

final class SettingsTests: XCTestCase {
    func testMissingAndInvalidFieldsFallBackToDefaults() throws {
        let json = #"{"theme":"dark","defaultSpeed":55,"captionInaccuracy":0.374,"captionStyle":{"fontSize":200,"maxLines":0,"fontName":"Nope"},"unknownKey":1}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.theme, .dark)
        XCTAssertEqual(s.defaultSpeed, 10)
        XCTAssertEqual(s.captionInaccuracy, 0.37, accuracy: 1e-9)
        XCTAssertEqual(s.captionStyle.fontSize, CaptionStyle.sizeRange.upperBound)
        XCTAssertEqual(s.captionStyle.maxLines, 1)
        XCTAssertEqual(s.captionStyle.fontName, CaptionStyle.fonts[0])
        XCTAssertTrue(s.captionsEnabled)
    }

    func testRoundTripThroughUserDefaults() {
        let defaults = UserDefaults(suiteName: "settings-test-\(UUID().uuidString)")!
        var s = AppSettings()
        s.captionMode = .phrases
        s.captionStyle.textColor = StoredColor(red: 1, green: 0, blue: 0)
        SettingsStore.save(s, to: defaults)
        XCTAssertEqual(SettingsStore.load(from: defaults), s)
    }

    func testPresetsAreValidatedOnLoad() {
        let defaults = UserDefaults(suiteName: "presets-test-\(UUID().uuidString)")!
        PresetStore.save([PlaybackPreset(name: "Wild", speed: 40, pitch: -99, pitchMode: .varispeed)], to: defaults)
        let p = PresetStore.load(from: defaults)
        XCTAssertEqual(p.first?.speed, 10)
        XCTAssertEqual(p.first?.pitch, -36)
    }
}

final class MediaStateTests: XCTestCase {
    func testValidationClampsAndCleans() {
        var s = MediaState()
        s.position = 500
        s.loopStart = 30
        s.loopEnd = 10
        s.loopEnabled = true
        s.markers = [Marker(time: 50, name: "b"), Marker(time: 5, name: "a"), Marker(time: 400, name: "gone")]
        s.validate(duration: 120)
        XCTAssertEqual(s.position, 120)
        XCTAssertNil(s.loopStart)
        XCTAssertFalse(s.loopEnabled)
        XCTAssertEqual(s.markers.map(\.name), ["a", "b"])
    }

    func testOlderStoredStateDecodes() throws {
        let s = try JSONDecoder().decode(MediaState.self, from: Data(#"{"position":12.5,"speed":0.5}"#.utf8))
        XCTAssertEqual(s.position, 12.5)
        XCTAssertEqual(s.speed, 0.5)
        XCTAssertEqual(s.channelMode, .stereo)
    }
}

final class FormattingTests: XCTestCase {
    func testTime() {
        XCTAssertEqual(Format.time(0), "0:00.0")
        XCTAssertEqual(Format.time(83.45), "1:23.4")
        XCTAssertEqual(Format.time(3723.9, tenths: false), "1:02:03")
        XCTAssertEqual(Format.time(.nan), "--:--")
    }

    func testSpeedAndPitch() {
        XCTAssertEqual(Format.speed(0), "0×")
        XCTAssertEqual(Format.speed(-0.25), "-0.25×")
        XCTAssertEqual(Format.semitones(7), "+7 st")
        XCTAssertEqual(Format.semitones(-3.25), "-3.25 st")
        XCTAssertEqual(Format.semitones(0.001), "0 st")
    }

    func testWaveformTickSteps() {
        XCTAssertEqual(Format.tickStep(for: 0.5), 0.1)
        XCTAssertEqual(Format.tickStep(for: 8), 1)
        XCTAssertEqual(Format.tickStep(for: 3600), 600)
    }
}

final class RecorderHelperTests: XCTestCase {
    func testRecordingSizeKeepsAspectAndEvenDimensions() {
        let s = SessionRecorder.recordingSize(for: CGSize(width: 3840, height: 2160))
        XCTAssertEqual(s, CGSize(width: 1920, height: 1080))
        let odd = SessionRecorder.recordingSize(for: CGSize(width: 641, height: 359))
        XCTAssertEqual(Int(odd.width) % 2, 0)
        XCTAssertEqual(Int(odd.height) % 2, 0)
    }

    func testOrientationFromTrackTransform() {
        XCTAssertEqual(SessionRecorder.orientation(for: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)), .right)
        XCTAssertEqual(SessionRecorder.orientation(for: .identity), .up)
    }

    func testFileNamesAreSanitised() {
        let url = SessionRecorder.newURL(title: "Wh@t? a/b: clip", ext: "m4a")
        XCTAssertFalse(url.lastPathComponent.contains("/"))
        XCTAssertFalse(url.lastPathComponent.contains("?"))
        XCTAssertTrue(url.lastPathComponent.hasPrefix("Wh t a b clip"))
    }
}

final class CoreBridgeTests: XCTestCase {
    private func sineSource(seconds: Double, hz: Double = 440) throws -> CoreSource {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pcm").path
        let frames = Int(seconds * CoreSource.sampleRate)
        let source = try CoreSource.create(path: path, channels: 2, capacityFrames: Int64(frames))
        var pcm = [Int16](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = Int16(12000 * sin(2 * Double.pi * hz * Double(i) / CoreSource.sampleRate))
            pcm[2 * i] = v
            pcm[2 * i + 1] = v
        }
        XCTAssertTrue(pcm.withUnsafeBufferPointer { source.append($0.baseAddress!, frames: frames) })
        source.finish(complete: true)
        return source
    }

    func testPlayerRendersAndAdvances() throws {
        let player = CorePlayer()
        let source = try sineSource(seconds: 5)
        player.setSource(source)
        var l = [Float](repeating: 0, count: 512), r = l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            player.render(left: lp.baseAddress!, right: rp.baseAddress!, frames: 512)
        } }
        player.setPlaying(true)
        var energy: Float = 0
        for _ in 0..<200 {
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                player.render(left: lp.baseAddress!, right: rp.baseAddress!, frames: 512)
            } }
            energy += l.reduce(0) { $0 + $1 * $1 }
        }
        XCTAssertGreaterThan(energy, 1)
        XCTAssertEqual(player.status().position, 200 * 512 / CoreSource.sampleRate, accuracy: 0.02)
    }

    func testExportProducesExactLength() throws {
        let source = try sineSource(seconds: 4)
        let export = try CoreExport(source: source, start: 1, end: 3, speed: 2, semitones: 5, mode: .independent, channels: .stereo)
        XCTAssertEqual(export.totalFrames, Int64(CoreSource.sampleRate))
        var l = [Float](repeating: 0, count: 4096), r = l
        var total = 0
        while true {
            let n = l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                export.render(left: lp.baseAddress!, right: rp.baseAddress!, maxFrames: 4096)
            } }
            if n == 0 { break }
            total += n
        }
        XCTAssertEqual(total, Int(CoreSource.sampleRate))
    }

    func testInvalidExportThrows() throws {
        let source = try sineSource(seconds: 1)
        XCTAssertThrowsError(try CoreExport(source: source, start: 0, end: 1, speed: 0, semitones: 0, mode: .independent, channels: .stereo))
    }
}

final class MishearingTests: XCTestCase {
    override func setUpWithError() throws {
        try Mishearing.shared.loadNow()
    }

    /// Outputs of the reference implementation: `python3 docs/mishearing-reference.py --vectors`.
    func testMatchesReferenceImplementation() {
        let vectors: [(String, Double, String)] = [
            ("I think we should go to the store and buy some bread before it gets too late.", 0.25, "I think we should go to though stall and bye some bread before at gets two laid."),
            ("I think we should go to the store and buy some bread before it gets too late.", 0.5, "I think we should go to though stall and bae some bread be for at gets two lot."),
            ("I think we should go to the store and buy some bread before it gets too late.", 1.0, "Oh thing wii shed doe due though steer under pie same bed be for out guts do light."),
            ("He was not an ill-disposed young man, unless to be rather cold-hearted and rather selfish.", 0.3, "He was not in ill-disposed young ma'am, unless do be rapper cold-hearted owned rather selfish."),
            ("He was not an ill-disposed young man, unless to be rather cold-hearted and rather selfish.", 0.7, "He weighs night on i'll-this posed young ma'am, unless do buy rapper killed-heart i'd earned rather selfish."),
            ("He was not an ill-disposed young man, unless to be rather cold-hearted and rather selfish.", 1.0, "Who why's nod own oil-this posed rung ma'am, in less due bay rapper coal-heart i'd fund rapper self is."),
            ("Welcome back to the channel. Today we're going to talk about coffee.", 0.5, "Well come bag to though channel. Duh day we're going do talk about coffee."),
            ("Welcome back to the channel. Today we're going to talk about coffee.", 1.0, "Well come pack due though chapel. Duh day where glowing due took up out cocky."),
            ("I don’t know what happened, but THERE was a dog.", 0.6, "I donate know white hammond, but DARE was i dig."),
            ("I don’t know what happened, but THERE was a dog.", 1.0, "Oh donate new weight hammond, bet FAIR wise oh dig."),
        ]
        for (text, x, expected) in vectors {
            XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: x), expected, "\(Int(x * 100))%: \(text)")
        }
    }

    func testZeroInaccuracyChangesNothing() {
        let text = "I think we should go to the store and buy some bread."
        XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: 0), text)
    }

    func testRaisingInaccuracyOnlyAddsMishearings() {
        let words = "there store bread think coming selfish young power late because tonight channel coffee".split(separator: " ").map(String.init)
        for word in words where Mishearing.shared.phrase(word, inaccuracy: 0.3) != word {
            XCTAssertNotEqual(Mishearing.shared.phrase(word, inaccuracy: 0.8), word, word)
        }
    }

    func testShareOfWordsChangedFollowsTheSetting() {
        let text = "So I was walking down the street the other day and I saw this guy with a huge dog and I thought that is not a dog that is a horse. Welcome back to the channel today we are going to talk about how to make the perfect cup of coffee at home without any fancy equipment."
        let words = text.split(separator: " ")
        for x in [0.25, 0.5, 0.75] {
            let heard = Mishearing.shared.phrase(text, inaccuracy: x)
            let changed = CaptionAccuracy.wordErrorRate(reference: text, hypothesis: heard)
            XCTAssertEqual(changed, x, accuracy: 0.15, "at \(x): \(heard)")
        }
        XCTAssertGreaterThan(words.count, 50)
    }
}
