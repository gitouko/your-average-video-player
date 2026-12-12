import Foundation

/// Caption inaccuracy. Apple's recogniser hears the real audio and gets most words right; at an
/// inaccuracy of x, about that share of caption words is replaced with a sound-alike from a
/// pronunciation dictionary: a homophone ("there" -> "their"), a word one sound away ("store" ->
/// "stall"), or two words that run together ("selfish" -> "sell fish"). Choices are deterministic
/// (a hash of the seed, the word and the word before it), so a phrase reads the same every time
/// it is shown, raising the inaccuracy only adds mishearings, and growing word-by-word captions
/// don't flicker. Each seed mishears different words and has its own favourite sound-alikes (it
/// nudges every candidate's score by up to 0.4); no seed is the original behaviour. Measured on
/// speech-like text over 12 seeds: 25 % -> about 71 % of words right, 50 % -> 42 %, 75 % -> 17 %.
/// `Scripts/build-mishearing-lexicon.py` builds the word list; `docs/mishearing-reference.py` is
/// the reference implementation the unit tests compare against.
final class Mishearing: @unchecked Sendable {
    static let shared = Mishearing()

    private let lock = NSLock()
    private var lexicon: Lexicon?
    private var loading = false

    /// Loads the word list on a background thread; until then captions are shown unchanged.
    func preload() {
        let start = lock.withLock { () -> Bool in
            guard lexicon == nil, !loading else { return false }
            loading = true
            return true
        }
        guard start else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let loaded = try? Lexicon.load()
            lock.withLock {
                lexicon = loaded
                loading = false
            }
        }
    }

    /// Loads the word list now if needed (call off the main thread).
    func loadNow() throws {
        if lock.withLock({ lexicon != nil }) { return }
        let loaded = try Lexicon.load()
        lock.withLock { if lexicon == nil { lexicon = loaded } }
    }

    var isLoaded: Bool { lock.withLock { lexicon != nil } }

    /// What a word sounds like played in reverse ("cat" -> "tack"), keeping capitals; spelled
    /// backwards when no word is close, or until the word list has loaded.
    func backwards(_ word: String) -> String {
        guard let lexicon = lock.withLock({ lexicon }) else { return String(Lexicon.key(word).reversed()) }
        let replacement = lexicon.backwards(Lexicon.key(word))
        if word.count > 1 && word == word.uppercased() { return replacement.uppercased() }
        if word.first?.isUppercase == true { return replacement.prefix(1).uppercased() + replacement.dropFirst() }
        return replacement
    }

    /// Applies caption inaccuracy (0...1) to a phrase, keeping punctuation and capitals.
    func phrase(_ text: String, inaccuracy x: Double, seed: String = "") -> String {
        guard x > 0, let lexicon = lock.withLock({ lexicon }) else { return text }
        var out = "", run = "", previous = ""
        func flush() {
            guard !run.isEmpty else { return }
            out += lexicon.mishear(run, inaccuracy: x, previous: previous, seed: seed)
            previous = Lexicon.key(run)
            run = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" {
                run.append(ch)
            } else {
                flush()
                out.append(ch)
            }
        }
        flush()
        return out
    }
}

/// The pronunciation lexicon and sound-alike search.
final class Lexicon: @unchecked Sendable {
    struct Failure: LocalizedError {
        var errorDescription: String? { "The caption word list is missing from this build." }
    }

    private static let wildcard: UInt8 = 255
    private static let pieceRank = 8000
    private static let vowels: Set<String> = ["AA", "AE", "AH", "AO", "AW", "AY", "EH", "ER", "EY", "IH", "IY", "OW", "OY", "UH", "UW"]
    private static let closePairs: [(String, String)] = [("B", "P"), ("D", "T"), ("G", "K"), ("F", "V"), ("TH", "DH"), ("S", "Z"), ("SH", "ZH"),
                                                         ("CH", "JH"), ("M", "N"), ("N", "NG"), ("L", "R"), ("W", "Y"), ("TH", "F"), ("DH", "D"),
                                                         ("S", "SH"), ("Z", "DH")]
    private static let classes: [Set<String>] = [["B", "P", "D", "T", "G", "K"], ["F", "V", "TH", "DH", "S", "Z", "SH", "ZH", "HH", "CH", "JH"],
                                                 ["M", "N", "NG"], ["L", "R", "W", "Y"]]
    private static let weak: Set<String> = ["HH", "AH", "T", "D", "N", "R"]

    private let words: [String]          // frequency order: index = rank
    private let phones: [[UInt8]]
    private let index: [String: Int]
    private let exact: [[UInt8]: [Int]]  // pronunciation -> substitutable words
    private let wild: [[UInt8]: [Int]]   // pronunciation with one phone wildcarded
    private let dele: [[UInt8]: [Int]]   // pronunciation with one phone deleted
    private let subCost: [[Double]]
    private let indelCost: [Double]
    private static let seedJitter = 0.4
    private let lock = NSLock()
    private var cache: [String: [(score: Double, word: String)]] = [:]
    private var seededCache: [String: [String]] = [:]
    private var backwardsCache: [String: String] = [:]

    static func load() throws -> Lexicon {
        guard let url = Bundle.main.url(forResource: "lexicon", withExtension: "txt") else { throw Failure() }
        return Lexicon(text: try String(contentsOf: url, encoding: .utf8))
    }

    init(text: String) {
        var phoneIDs: [String: UInt8] = [:]
        var names: [String] = []
        var words: [String] = [], phones: [[UInt8]] = [], targets: [Bool] = []
        var index: [String: Int] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            let p: [UInt8] = fields[1].split(separator: " ").map { name in
                if let id = phoneIDs[String(name)] { return id }
                let id = UInt8(names.count)
                phoneIDs[String(name)] = id
                names.append(String(name))
                return id
            }
            index[String(fields[0])] = words.count
            words.append(String(fields[0]))
            phones.append(p)
            targets.append(fields[2] == "1")
        }
        var exact: [[UInt8]: [Int]] = [:], wild: [[UInt8]: [Int]] = [:], dele: [[UInt8]: [Int]] = [:]
        for (i, p) in phones.enumerated() where targets[i] {
            exact[p, default: []].append(i)
            for j in p.indices {
                var w = p
                w[j] = Lexicon.wildcard
                wild[w, default: []].append(i)
                var d = p
                d.remove(at: j)
                dele[d, default: []].append(i)
            }
        }
        self.words = words
        self.phones = phones
        self.index = index
        self.exact = exact
        self.wild = wild
        self.dele = dele
        subCost = names.map { a in names.map { b in Lexicon.substitutionCost(a, b) } }
        indelCost = names.map { Lexicon.weak.contains($0) ? 0.5 : 0.8 }
    }

    private static func substitutionCost(_ a: String, _ b: String) -> Double {
        if a == b { return 0 }
        if closePairs.contains(where: { ($0.0 == a && $0.1 == b) || ($0.0 == b && $0.1 == a) }) { return 0.35 }
        if vowels.contains(a) && vowels.contains(b) { return 0.45 }
        if classes.contains(where: { $0.contains(a) && $0.contains(b) }) { return 0.65 }
        return 1.0
    }

    /// Lookup key: lower case with a plain apostrophe.
    static func key(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "’", with: "'") }

    func mishear(_ word: String, inaccuracy x: Double, previous: String, seed: String = "") -> String {
        let key = Self.key(word)
        let prefix = seed.isEmpty ? "" : seed + "#"
        guard x > 0, Self.unit(prefix + "pick|\(previous)|\(key)") < x, index[key] != nil else { return word }
        let options = candidates(key, seed: seed)
        guard !options.isEmpty else { return word }
        let pool = max(1, Int(1 + x * 4))
        let replacement = options[Int(Self.unit(prefix + "which|\(previous)|\(key)") * Double(min(pool, options.count)))]
        if word.count > 1 && word == word.uppercased() { return replacement.uppercased() }
        if word.first?.isUppercase == true { return replacement.prefix(1).uppercased() + replacement.dropFirst() }
        return replacement
    }

    /// Sound-alikes of `word`, best first; a seed reorders them by up to `seedJitter`.
    func candidates(_ word: String, seed: String = "") -> [String] {
        let base = scored(word)
        if seed.isEmpty { return base.map(\.word) }
        let cacheKey = seed + "\u{1F}" + word
        if let cached = lock.withLock({ seededCache[cacheKey] }) { return cached }
        var nudged: [(score: Double, word: String)] = []
        nudged.reserveCapacity(base.count)
        for option in base {
            let nudge: Double = Self.seedJitter * Self.unit("rank|\(seed)|\(word)|\(option.word)")
            nudged.append((score: option.score + nudge, word: option.word))
        }
        nudged.sort { a, b in a.score != b.score ? a.score < b.score : a.word < b.word }
        let result: [String] = nudged.map { $0.word }
        lock.withLock { seededCache[cacheKey] = result }
        return result
    }

    /// Sound-alikes of `word` with their scores, best first (independent of the seed).
    private func scored(_ word: String) -> [(score: Double, word: String)] {
        if let cached = lock.withLock({ cache[word] }) { return cached }
        guard let wi = index[word] else { return [] }
        let p = phones[wi]
        var costs: [String: Double] = [:]
        func add(_ w: String, _ c: Double) {
            if let old = costs[w], old <= c { return }
            costs[w] = c
        }
        for (i, c) in near(p, pieces: false) {
            let w = words[i]
            if w == word || w.hasPrefix(word) || word.hasPrefix(w) { continue } // same word or an inflection of it
            add(w, c == 0 ? 0.1 : c)
        }
        if p.count >= 4 {
            for split in 2..<(p.count - 1) {
                let left = near(Array(p[..<split]), pieces: true), right = near(Array(p[split...]), pieces: true)
                guard let l = best(left), let r = best(right) else { continue }
                if l.cost + r.cost <= 0.8 { add(words[l.word] + " " + words[r.word], 0.4 + l.cost + r.cost) }
            }
        }
        let scored = costs.map { w, c -> (score: Double, word: String) in
            let parts = w.split(separator: " ")
            let rank = Double(parts.reduce(0) { $0 + (index[String($1)] ?? 0) }) / Double(parts.count)
            return (c + 0.3 * rank / 20000, w)
        }
        let result = scored.sorted { $0.score != $1.score ? $0.score < $1.score : $0.word < $1.word }
        lock.withLock { cache[word] = result }
        return result
    }

    /// The word (or two) that sounds closest to `word`'s sounds in reverse order.
    func backwards(_ word: String) -> String {
        if let cached = lock.withLock({ backwardsCache[word] }) { return cached }
        var result: String?
        if let wi = index[word] {
            let r = Array(phones[wi].reversed())
            if let first = exact[r]?.first {
                result = words[first]
            } else if let b = best(near(r, pieces: false)), b.cost <= 0.8 {
                result = words[b.word]
            } else if r.count >= 4 {
                var bestSplit: (cost: Double, split: Int, text: String)?
                for split in 2..<(r.count - 1) {
                    let left = near(Array(r[..<split]), pieces: true), right = near(Array(r[split...]), pieces: true)
                    guard let l = best(left), let rt = best(right), l.cost + rt.cost <= 0.8 else { continue }
                    let option = (cost: l.cost + rt.cost, split: split, text: words[l.word] + " " + words[rt.word])
                    if let current = bestSplit {
                        if option.cost < current.cost || (option.cost == current.cost && option.split < current.split) { bestSplit = option }
                    } else {
                        bestSplit = option
                    }
                }
                result = bestSplit?.text
            }
        }
        let answer = result ?? String(word.reversed())
        lock.withLock { backwardsCache[word] = answer }
        return answer
    }

    /// Substitutable words within one phone edit of `p`, with their cost.
    private func near(_ p: [UInt8], pieces: Bool) -> [Int: Double] {
        var out: [Int: Double] = [:]
        func add(_ i: Int, _ c: Double) {
            if pieces && i >= Self.pieceRank { return }
            if let old = out[i], old <= c { return }
            out[i] = c
        }
        for i in exact[p] ?? [] { add(i, 0) }
        for j in p.indices {
            var w = p
            w[j] = Self.wildcard
            for i in wild[w] ?? [] { add(i, subCost[Int(p[j])][Int(phones[i][j])]) }
            var d = p
            d.remove(at: j)
            for i in exact[d] ?? [] { add(i, indelCost[Int(p[j])]) }
        }
        for i in dele[p] ?? [] { add(i, 0.8) }
        return out
    }

    /// Lowest cost, then most frequent.
    private func best(_ options: [Int: Double]) -> (word: Int, cost: Double)? {
        options.min { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// FNV-1a of the UTF-8 bytes, as a number in [0, 1).
    static func unit(_ s: String) -> Double {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return Double(h >> 11) / 9007199254740992.0
    }
}
