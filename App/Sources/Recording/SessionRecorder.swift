import AVFoundation
import CoreImage
import UIKit

/// Records the live manipulation session in output time: the processed audio exactly as heard
/// (never the recognition-only signal) and, for video recordings, the picture as shown with
/// optional burned-in captions. Data is streamed to disk on a private queue.
final class SessionRecorder {
    enum Kind: Equatable {
        case audio(RecordingAudioFormat)
        case video(includeCaptions: Bool)
    }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Main thread: called once when a recording ends (saved file or failure).
    var onFinish: ((Result<URL, Error>) -> Void)?

    private let player: CorePlayer
    private let queue = DispatchQueue(label: "yavp.recorder", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var kind: Kind = .audio(.m4a)
    private var url: URL?
    private var failure: String?

    // Audio-only.
    private var audioFile: AVAudioFile?
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CoreSource.sampleRate, channels: 2, interleaved: false)!

    // Video.
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioFormatDescription: CMAudioFormatDescription?
    private var pendingAudio: [CMSampleBuffer] = []
    private var frameSize = CGSize.zero
    private var orientation = CGImagePropertyOrientation.up
    private var lastVideoPTS = CMTime.negativeInfinity
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private var started = false
    private var finishing = false
    private var startOutputFrame: Int64 = 0
    private var readBuffer: [Float] = []

    init(player: CorePlayer) {
        self.player = player
    }

    /// Main thread. Throws if the file cannot be created.
    func start(kind: Kind, title: String, video: (size: CGSize, transform: CGAffineTransform)?) throws {
        guard AppDirectories.freeSpace() > 300_000_000 else {
            throw Failure(reason: "There isn't enough free storage to record (at least 300 MB is needed).")
        }
        self.kind = kind
        failure = nil
        started = false
        finishing = false
        lastVideoPTS = .negativeInfinity
        pendingAudio.removeAll()

        switch kind {
        case let .audio(format):
            let url = SessionRecorder.newURL(title: title, ext: format.fileExtension)
            let settings: [String: Any]
            switch format {
            case .m4a:
                settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: CoreSource.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]
            case .wav:
                settings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: CoreSource.sampleRate, AVNumberOfChannelsKey: 2,
                            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            }
            audioFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            self.url = url
        case .video:
            guard let video, video.size.width > 0 else { throw Failure(reason: "This media has no picture to record.") }
            let url = SessionRecorder.newURL(title: title, ext: "mp4")
            frameSize = SessionRecorder.recordingSize(for: video.size)
            orientation = SessionRecorder.orientation(for: video.transform)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let w = Int(frameSize.width), h = Int(frameSize.height)
            let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: w,
                AVVideoHeightKey: h,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(2_000_000, w * h * 5),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoExpectedSourceFrameRateKey: 30,
                ],
            ])
            videoInput.expectsMediaDataInRealTime = true
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: CoreSource.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
            ])
            audioInput.expectsMediaDataInRealTime = true
            guard writer.canAdd(videoInput), writer.canAdd(audioInput) else { throw Failure(reason: "The video recorder could not be configured.") }
            writer.add(videoInput)
            writer.add(audioInput)
            guard writer.startWriting() else { throw writer.error ?? Failure(reason: "The video file could not be created.") }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer
            self.videoInput = videoInput
            self.audioInput = audioInput
            self.adaptor = adaptor
            self.url = url
        }

        queue.sync { player.setRecording(true) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40))
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        self.timer = timer
    }

    /// Main thread: offers the frame currently on screen. `outputFrame` is the output frame
    /// being heard at this moment, so picture and sound share one timeline.
    func appendVideoFrame(_ buffer: CVPixelBuffer, outputFrame: Int64, captions: [String], style: CaptionStyle?) {
        queue.async { [weak self] in self?.writeVideoFrame(buffer, outputFrame: outputFrame, captions: captions, style: style) }
    }

    /// Main thread. Finishes the file; onFinish reports the result.
    func stop() {
        guard timer != nil else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.player.setRecording(false)
            // Let the audio thread finish its current block, then drain what is left.
            self.queue.asyncAfter(deadline: .now() + .milliseconds(60)) { self.finish() }
        }
    }

    // MARK: - Recorder queue

    private func drain() {
        guard failure == nil, audioFile != nil || writer != nil else { return }
        if player.recordingDroppedFrames > 0 {
            fail("Recording stopped because audio could not be written fast enough.")
            return
        }
        while true {
            let (frames, first) = player.readRecording(into: &readBuffer, maxFrames: 9600)
            if frames == 0 { break }
            if !started { started = true; startOutputFrame = first }
            if audioFile != nil { writeAudioFile(frames: frames) } else { writeAudioSample(frames: frames, outputFrame: first) }
            if failure != nil { return }
        }
        flushPendingAudio()
    }

    private func writeAudioFile(frames: Int) {
        guard let file = audioFile, let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frames)),
              let channels = buffer.floatChannelData else { return }
        for i in 0..<frames {
            channels[0][i] = readBuffer[2 * i]
            channels[1][i] = readBuffer[2 * i + 1]
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        do { try file.write(from: buffer) } catch { fail("The recording could not be written: \(error.localizedDescription)") }
    }

    private func writeAudioSample(frames: Int, outputFrame: Int64) {
        let pts = CMTime(value: outputFrame - startOutputFrame, timescale: CMTimeScale(CoreSource.sampleRate))
        guard let sample = makeAudioSample(frames: frames, pts: pts) else {
            fail("The recording's audio could not be encoded.")
            return
        }
        pendingAudio.append(sample)
        flushPendingAudio()
        if pendingAudio.count > 100 { fail("The video encoder could not keep up; the recording was stopped.") }
    }

    private func flushPendingAudio() {
        guard let input = audioInput else { return }
        while let first = pendingAudio.first, input.isReadyForMoreMediaData {
            if !input.append(first) {
                fail("The recording could not be written: \(writer?.error?.localizedDescription ?? "unknown error").")
                return
            }
            pendingAudio.removeFirst()
        }
    }

    private func makeAudioSample(frames: Int, pts: CMTime) -> CMSampleBuffer? {
        if audioFormatDescription == nil {
            var asbd = AudioStreamBasicDescription(mSampleRate: CoreSource.sampleRate, mFormatID: kAudioFormatLinearPCM,
                                                   mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                   mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                                   mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                           magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormatDescription)
        }
        guard let format = audioFormatDescription else { return nil }
        let bytes = frames * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = readBuffer.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                                             sampleCount: frames, presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample
    }

    private func writeVideoFrame(_ source: CVPixelBuffer, outputFrame: Int64, captions: [String], style: CaptionStyle?) {
        guard failure == nil, started, let adaptor, let input = videoInput, input.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool else { return }
        let pts = CMTime(value: outputFrame - startOutputFrame, timescale: CMTimeScale(CoreSource.sampleRate))
        guard pts.value >= 0, pts > lastVideoPTS else { return }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out) == kCVReturnSuccess, let out else { return }

        var image = CIImage(cvPixelBuffer: source).oriented(orientation)
        let extent = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: frameSize.width / extent.width, y: frameSize.height / extent.height)))
        ciContext.render(image, to: out)

        if let style, !captions.isEmpty {
            CVPixelBufferLockBaseAddress(out, [])
            if let base = CVPixelBufferGetBaseAddress(out),
               let context = CGContext(data: base, width: Int(frameSize.width), height: Int(frameSize.height), bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(out), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                // UIKit drawing expects a top-left origin.
                context.translateBy(x: 0, y: frameSize.height)
                context.scaleBy(x: 1, y: -1)
                CaptionRenderer.draw(blocks: captions, style: style, in: CGRect(origin: .zero, size: frameSize), context: context)
            }
            CVPixelBufferUnlockBaseAddress(out, [])
        }
        if adaptor.append(out, withPresentationTime: pts) {
            lastVideoPTS = pts
        } else {
            fail("The video could not be written: \(writer?.error?.localizedDescription ?? "unknown error").")
        }
    }

    private func finish() {
        guard !finishing else { return }
        finishing = true
        drain()
        timer?.cancel()
        timer = nil
        let url = self.url
        let failure = self.failure
        if let writer {
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            if failure != nil || !started {
                writer.cancelWriting()
                cleanUp()
                complete(.failure(Failure(reason: failure ?? "Nothing was recorded.")), removing: url)
                return
            }
            writer.finishWriting { [weak self] in
                guard let self else { return }
                let error = writer.status == .completed ? nil : (writer.error?.localizedDescription ?? "The video could not be finished.")
                self.queue.async {
                    self.cleanUp()
                    if let error { self.complete(.failure(Failure(reason: error)), removing: url) } else if let url { self.complete(.success(url), removing: nil) }
                }
            }
        } else {
            audioFile = nil // closes the file
            cleanUp()
            if let failure { complete(.failure(Failure(reason: failure)), removing: url) }
            else if !started { complete(.failure(Failure(reason: "Nothing was recorded.")), removing: url) }
            else if let url { complete(.success(url), removing: nil) }
        }
    }

    private func cleanUp() {
        writer = nil; videoInput = nil; audioInput = nil; adaptor = nil
        pendingAudio.removeAll()
    }

    private func complete(_ result: Result<URL, Error>, removing partial: URL?) {
        if let partial { try? FileManager.default.removeItem(at: partial) }
        DispatchQueue.main.async { self.onFinish?(result) }
    }

    private func fail(_ message: String) {
        guard failure == nil else { return }
        failure = message
        player.setRecording(false)
        queue.async { [weak self] in self?.finish() }
    }

    // MARK: - Helpers

    static func newURL(title: String, ext: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        let cleanTitle = String(title.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " })
            .split(separator: " ").joined(separator: " ").prefix(60)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let base = (cleanTitle.isEmpty ? "Recording" : String(cleanTitle)) + " " + stamp.string(from: Date())
        var url = AppDirectories.recordings.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = AppDirectories.recordings.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    /// Preserves the aspect ratio, limits the long side to 1920 and keeps dimensions even.
    static func recordingSize(for size: CGSize) -> CGSize {
        let scale = min(1, 1920 / max(size.width, size.height))
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * scale / 2).rounded() * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// Maps a track's preferredTransform to the orientation that makes the picture upright.
    static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        default: return .up
        }
    }
}
