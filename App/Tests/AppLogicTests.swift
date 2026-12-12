import XCTest
@testable import YourAverageVideoPlayer

final class CaptionTimelineTests: XCTestCase {
    override func setUpWithError() throws {
        try Mishearing.shared.loadNow()
    }

    private func words(_ list: [(String, Double, Double)]) -> TranscriptPhrase {
        TranscriptPhrase(words: list.map { TimedWord(text: $0.0, start: $0.1, end: $0.2) })
    }

    private var transcript: Transcript {
        var t = Transcript(duration: 20, signature: "s")
        t.add(words([("hello", 1.0, 1.4), ("there", 1.4, 1.8), ("friend", 1.8, 2.4)]))
        t.add(words([("how", 5.0, 5.3), ("are", 5.3, 5.6), ("you", 5.6, 6.0)]))
        t.cover(0, 20)
        return t
    }

    private func show(_ time: Double, reverse: Bool = false, mode: CaptionMode = .wordByWord, persistence: Double = 4,
                      backwards: Bool = false, inaccuracy: Double = 0) -> [String] {
        CaptionTimeline.blocks(transcript, at: time, reverse: reverse, mode: mode, persistence: persistence,
                               backwards: backwards, inaccuracy: inaccuracy)
    }

    func testWordsAppearAsTheyAreHeard() {
        XCTAssertEqual(show(0.5), [])
        XCTAssertEqual(show(1.5), ["hello there"])
        XCTAssertEqual(show(2.5), ["hello there friend"])
        XCTAssertEqual(show(5.4), ["hello there friend", "how are"])
        XCTAssertEqual(show(5.4, persistence: 2), ["how are"])
        XCTAssertEqual(show(12), [])
    }

    func testWholePhrasesShowFromTheirFirstWord() {
        XCTAssertEqual(show(1.1, mode: .phrases), ["hello there friend"])
        XCTAssertEqual(show(0.9, mode: .phrases), [])
    }

    func testReverseShowsWordsPassedGoingBackwards() {
        XCTAssertEqual(show(5.5, reverse: true), ["are you"])
        XCTAssertEqual(show(3.0, reverse: true), ["how are you"])
        // Backwards words (reference: docs/mishearing-reference.py), in the order heard.
        XCTAssertEqual(show(2.0, reverse: true, backwards: true), ["ooh raw ouch", "dneirf"])
    }

    func testInaccuracyAppliesToShownWords() {
        XCTAssertEqual(show(2.5, inaccuracy: 1), ["he low dare frowned"])
        XCTAssertEqual(show(2.5, inaccuracy: 0.5), ["hello they're friend"])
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

final class TranscriptTests: XCTestCase {
    private func phrase(_ start: Double, _ text: String = "word") -> TranscriptPhrase {
        TranscriptPhrase(words: [TimedWord(text: text, start: start, end: start + 0.5)])
    }

    func testCoverageMergesAndFindsGaps() {
        var t = Transcript(duration: 20, signature: "s")
        t.cover(0, 5)
        t.cover(10, 15)
        t.cover(5.02, 8) // joins the first stretch
        XCTAssertEqual(t.covered, [Transcript.Span(start: 0, end: 8), Transcript.Span(start: 10, end: 15)])
        XCTAssertEqual(t.progress, 13.0 / 20, accuracy: 1e-9)
        XCTAssertEqual(t.firstGap(from: 0), 8)
        XCTAssertEqual(t.firstGap(from: 12), 15)
        XCTAssertEqual(t.nextGap(playhead: 16), 16)
        XCTAssertEqual(t.coveredStart(after: 8.5), 10)
        XCTAssertFalse(t.isComplete)
        t.cover(8, 10)
        t.cover(15, 20)
        XCTAssertTrue(t.isComplete)
        XCTAssertNil(t.nextGap(playhead: 3))
    }

    func testPhrasesFromAnotherPassAreNotDuplicated() {
        var t = Transcript(duration: 20, signature: "s")
        t.add(phrase(1, "a"))
        t.cover(0, 4)
        t.add(phrase(3, "duplicate")) // inside audio already transcribed
        t.add(phrase(9, "c"))
        t.add(phrase(6, "b"))
        XCTAssertEqual(t.phrases.map { $0.words[0].text }, ["a", "b", "c"])
        XCTAssertEqual(t.phraseIndex(atOrBefore: 0.5), nil)
        XCTAssertEqual(t.phraseIndex(atOrBefore: 6), 1)
        XCTAssertEqual(t.phraseIndex(atOrBefore: 100), 2)
    }

    func testRoundTrip() throws {
        var t = Transcript(duration: 20, signature: "sig")
        t.add(phrase(1, "hello,"))
        t.cover(0, 3)
        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(decoded, t)
    }

    func testRecogniserWordsGetTimesAndPunctuation() throws {
        typealias T = PreTranscriber.Token
        let p = try XCTUnwrap(PreTranscriber.timedPhrase([T(text: "Hello", start: 0, end: 0.5), T(text: ",", start: nil, end: nil),
                                                          T(text: "world", start: nil, end: nil), T(text: "again", start: 1.0, end: 1.4)],
                                                         resultStart: 0, resultEnd: 1.5, offset: 10))
        XCTAssertEqual(p.words, [TimedWord(text: "Hello,", start: 10, end: 10.5), TimedWord(text: "world", start: 10.5, end: 11),
                                 TimedWord(text: "again", start: 11, end: 11.4)])
        let untimed = try XCTUnwrap(PreTranscriber.timedPhrase([T(text: "a", start: nil, end: nil), T(text: "b", start: nil, end: nil)],
                                                               resultStart: 2, resultEnd: 4, offset: 0))
        XCTAssertEqual(untimed.words, [TimedWord(text: "a", start: 2, end: 3), TimedWord(text: "b", start: 3, end: 4)])
    }

    func testChunkFilterDropsCutWordsAndOverlaps() {
        let p = TranscriptPhrase(words: [TimedWord(text: "x", start: 10.1, end: 10.4), TimedWord(text: "y", start: 10.4, end: 10.9)])
        let untrusted = PreTranscriber.PhraseFilter(start: 10, windowEnd: 100, trustedStart: false, cutAtWindowEnd: false)
        XCTAssertNil(untrusted.apply(p)) // may begin mid-word
        let trusted = PreTranscriber.PhraseFilter(start: 10, windowEnd: 100, trustedStart: true, cutAtWindowEnd: false)
        XCTAssertEqual(trusted.apply(p), p)
        let cut = PreTranscriber.PhraseFilter(start: 0, windowEnd: 10.3, trustedStart: true, cutAtWindowEnd: true)
        XCTAssertEqual(cut.apply(p)?.words.map(\.text), ["x"])
        let late = PreTranscriber.PhraseFilter(start: 0, windowEnd: 10, trustedStart: true, cutAtWindowEnd: false)
        XCTAssertNil(late.apply(p))
    }
}

final class CaptionEffectsTests: XCTestCase {
    func testBendingTheSoundAddsInaccuracy() {
        XCTAssertEqual(CaptionEffects.extraInaccuracy(rate: 1, semitones: 0, frozenFor: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(CaptionEffects.extraInaccuracy(rate: 0.5, semitones: 0, frozenFor: 0), 0.25, accuracy: 1e-9)
        XCTAssertEqual(CaptionEffects.extraInaccuracy(rate: -2, semitones: 0, frozenFor: 0), 0.25, accuracy: 1e-9)
        XCTAssertEqual(CaptionEffects.extraInaccuracy(rate: 1, semitones: -12, frozenFor: 0), 0.25, accuracy: 1e-9)
        XCTAssertEqual(CaptionEffects.extraInaccuracy(rate: 0, semitones: 0, frozenFor: 2), 0.5, accuracy: 1e-9)
        let effects = CaptionEffects()
        XCTAssertEqual(effects.inaccuracy(slider: 0.9, semitones: 24, enabled: true), 1)
        XCTAssertEqual(effects.inaccuracy(slider: 0.3, semitones: 24, enabled: false), 0.3, accuracy: 1e-9)
    }

    func testTracksDirectionAndFreezes() {
        var e = CaptionEffects()
        var position = 10.0
        for frame in 0..<60 { // one second backwards at 1x
            position -= 1.0 / 60
            e.update(position: position, now: Double(frame) / 60, moving: true)
        }
        XCTAssertTrue(e.reverse)
        XCTAssertEqual(e.rate, -1, accuracy: 0.05)
        for frame in 60..<180 { // two seconds held still while playing at 0x
            e.update(position: position, now: Double(frame) / 60, moving: true)
        }
        XCTAssertTrue(e.reverse) // a freeze keeps the last direction
        XCTAssertGreaterThan(e.frozenFor, 1.0)
        e.update(position: position, now: 3.1, moving: false) // paused: not an effect
        XCTAssertEqual(e.frozenFor, 0)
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

    /// `python3 docs/mishearing-reference.py --backwards`.
    func testBackwardsWordsMatchReference() {
        let expected: [(String, String)] = [("cat", "tack"), ("dog", "good"), ("Dog", "Good"), ("the", "of"), ("know", "own"),
                                            ("money", "annum"), ("Welcome", "Emoclew"), ("coffee", "eeffoc"),
                                            ("nothing", "gnihton"), ("Xyzzy", "Yzzyx"), ("I", "I")]
        for (word, backwards) in expected {
            XCTAssertEqual(Mishearing.shared.backwards(word), backwards, word)
        }
    }

    /// `python3 docs/mishearing-reference.py --seeded`.
    func testSeedsMatchReference() {
        let vectors: [(String, Double, String, String)] = [
            ("I think we should go to the store and buy some bread before it gets too late.", 0.5, "42", "I think we showed guy to the sore earned by some bread before ate guess too light."),
            ("I think we should go to the store and buy some bread before it gets too late.", 0.5, "banana", "A sync oui should gay due the stall and bae son bread be for it goats too late."),
            ("I think we should go to the store and buy some bread before it gets too late.", 1.0, "banana", "Awe things whoa hood tow thai tho stall earned bay seem bred be for eight goats due lay."),
            ("Welcome back to the channel. Today we're going to talk about coffee.", 0.6, "🎲 7", "Well come pack to though jan all. Today we're going to tech bout coffee."),
        ]
        for (text, x, seed, expected) in vectors {
            XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: x, seed: seed), expected, "\(seed) \(Int(x * 100))%")
        }
    }

    func testEachSeedMishearsItsOwnWay() {
        let text = "Welcome back to the channel. Today we're going to talk about how to make the perfect cup of coffee at home."
        XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: 0.6, seed: ""), Mishearing.shared.phrase(text, inaccuracy: 0.6))
        let outputs = Set(["", "1", "2", "abc", "banana"].map { Mishearing.shared.phrase(text, inaccuracy: 0.6, seed: $0) })
        XCTAssertEqual(outputs.count, 5)
        XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: 0.6, seed: "abc"), Mishearing.shared.phrase(text, inaccuracy: 0.6, seed: "abc"))
        XCTAssertEqual(Mishearing.shared.phrase(text, inaccuracy: 0, seed: "abc"), text)
        var settings = AppSettings()
        settings.captionSeed = "  abc \n"
        XCTAssertEqual(settings.effectiveCaptionSeed, "abc")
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
