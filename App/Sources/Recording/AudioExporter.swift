import AVFoundation

/// Renders processed audio of a range (or the whole track) offline and writes WAV or M4A.
enum AudioExporter {
    struct Request {
        var source: CoreSource
        var start: Double
        var end: Double
        var speed: Double
        var pitch: Double
        var mode: PitchMode
        var channels: ChannelMode
        var format: RecordingAudioFormat
        var title: String
    }

    struct Cancelled: Error {}

    /// Runs synchronously; call from a background queue. Writes into Documents/Exports.
    static func export(_ r: Request, progress: (Double) -> Void, isCancelled: () -> Bool) throws -> URL {
        let render = try CoreExport(source: r.source, start: r.start, end: r.end, speed: r.speed, semitones: r.pitch, mode: r.mode, channels: r.channels)
        let base = SessionRecorder.newURL(title: r.title + " export", ext: r.format.fileExtension).lastPathComponent
        let url = AppDirectories.exports.appendingPathComponent(base)
        let settings: [String: Any]
        switch r.format {
        case .m4a:
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: CoreSource.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
        case .wav:
            settings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: CoreSource.sampleRate, AVNumberOfChannelsKey: 2,
                        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        }
        let needed = Double(render.totalFrames) * (r.format == .wav ? 4 : 0.07)
        guard Double(AppDirectories.freeSpace()) > needed + 100_000_000 else {
            throw SessionRecorder.Failure(reason: "There isn't enough free storage for this export.")
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CoreSource.sampleRate, channels: 2, interleaved: false)!
        var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)), let ch = buffer.floatChannelData else {
            throw SessionRecorder.Failure(reason: "The export buffer could not be created.")
        }
        var written: Int64 = 0
        do {
            while true {
                if isCancelled() { throw Cancelled() }
                let n = render.render(left: ch[0], right: ch[1], maxFrames: chunk)
                if n == 0 { break }
                buffer.frameLength = AVAudioFrameCount(n)
                try file?.write(from: buffer)
                written += Int64(n)
                progress(Double(written) / Double(max(1, render.totalFrames)))
            }
            file = nil // closes the file
            return url
        } catch {
            file = nil
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
