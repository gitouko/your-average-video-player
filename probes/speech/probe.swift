// Probe: can Apple's SpeechTranscriber run on this machine, and how accurate is it?
// Usage: probe <list-file>   (each line: <audio path>\t<id>)
import AVFoundation
import Foundation
import Speech

func log(_ s: String) { print(s); fflush(stdout) }

log("isAvailable: \(SpeechTranscriber.isAvailable)")
log("authorization: \(SFSpeechRecognizer.authorizationStatus().rawValue)")
let supported = await SpeechTranscriber.supportedLocales
log("supported en locales: \(supported.map(\.identifier).filter { $0.hasPrefix("en") })")
log("installed locales: \(await SpeechTranscriber.installedLocales.map(\.identifier))")

guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
    log("no en-US locale"); exit(2)
}
let setup = SpeechTranscriber(locale: locale, preset: .transcription)
do {
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [setup]) {
        log("downloading assets…")
        try await request.downloadAndInstall()
    }
    log("assets status: \(await AssetInventory.status(forModules: [setup]))")
} catch {
    log("asset install failed: \(error)"); exit(3)
}

let list = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
var failures = 0
for line in list.split(separator: "\n") {
    let parts = line.split(separator: "\t").map(String.init)
    guard parts.count == 2 else { continue }
    do {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: parts[0]))
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () throws -> String in
            var pieces: [String] = []
            for try await result in transcriber.results where result.isFinal { pieces.append(String(result.text.characters)) }
            return pieces.joined(separator: " ")
        }
        let started = Date()
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let text = try await collector.value
        log("HYP\t\(parts[1])\t\(String(format: "%.2f", Date().timeIntervalSince(started)))\t\(text)")
    } catch {
        failures += 1
        log("ERR\t\(parts[1])\t\(error)")
        if failures >= 3 { log("stopping after 3 failures"); exit(4) }
    }
}
