import SwiftUI

struct SettingsView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var usage = PlayerController.StorageUsage()
    @State private var accuracyCheck = CaptionAccuracyCheck()

    var body: some View {
        @Bindable var controller = controller
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $controller.settings.theme) {
                    ForEach(ThemeChoice.allCases) { Text($0.label).tag($0) }
                }
            }

            Section {
                Toggle("Show captions", isOn: $controller.settings.captionsEnabled)
                captionStatusRow
                VStack(alignment: .leading, spacing: 6) {
                    Text("Style")
                    Picker("Style", selection: $controller.settings.captionMode) {
                        ForEach(CaptionMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Caption inaccuracy")
                        Spacer()
                        Text("\(Int((controller.settings.captionInaccuracy * 100).rounded()))%").monospacedDigit().foregroundStyle(Theme.secondaryInk)
                    }
                    Slider(value: $controller.settings.captionInaccuracy, in: 0...1, step: 0.01)
                        .accessibilityValue("\(Int((controller.settings.captionInaccuracy * 100).rounded())) percent")
                }
                HStack {
                    Text("Seed")
                    TextField("None", text: $controller.settings.captionSeed)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .foregroundStyle(Theme.secondaryInk)
                        .onChange(of: controller.settings.captionSeed) { _, value in
                            if value.count > CaptionSeed.maxLength { controller.settings.captionSeed = String(value.prefix(CaptionSeed.maxLength)) }
                        }
                    Button {
                        controller.settings.captionSeed = CaptionSeed.random()
                    } label: {
                        Image(systemName: "dice")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Random seed")
                }
                Toggle("Effects make captions mishear", isOn: $controller.settings.captionEffects)
                accuracyRows
            } header: {
                Text("Captions")
            } footer: {
                Text("When a file opens, Apple's speech recognition on this iPhone transcribes it ahead of playback, so each word shows the moment it's heard, at any speed, scrubbing or in reverse. Caption inaccuracy turns that share of words into sound-alikes (\u{201C}there\u{201D} as \u{201C}their\u{201D}, \u{201C}selfish\u{201D} as \u{201C}sell fish\u{201D}); each seed picks its own words and sound-alikes, and the dice picks a random seed. With effects on, bending the speed or pitch adds more, a freeze makes the held words drift, and reverse shows what the words sound like backwards. What you hear and record is unchanged.")
            }

            Section("Caption appearance") {
                CaptionPreview(style: controller.settings.captionStyle)
                    .frame(height: 110)
                    .listRowInsets(EdgeInsets())
                FontChips(selection: $controller.settings.captionStyle.fontName)
                LabeledSlider(title: "Size", value: $controller.settings.captionStyle.fontSize, range: CaptionStyle.sizeRange, step: 1) { "\(Int($0)) pt" }
                ColorSwatches(title: "Text colour", selection: $controller.settings.captionStyle.textColor, palette: StoredColor.textPalette)
                ColorSwatches(title: "Background colour", selection: $controller.settings.captionStyle.backgroundColor, palette: StoredColor.backgroundPalette)
                LabeledSlider(title: "Background opacity", value: $controller.settings.captionStyle.backgroundOpacity, range: 0...1, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Position")
                    Picker("Position", selection: $controller.settings.captionStyle.position) {
                        ForEach(CaptionPosition.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Stepper("Lines: \(controller.settings.captionStyle.maxLines)", value: $controller.settings.captionStyle.maxLines, in: CaptionStyle.linesRange)
                LabeledSlider(title: "Phrases stay for", value: $controller.settings.captionStyle.persistence, range: CaptionStyle.persistenceRange, step: 0.5) { String(format: "%.1f s", $0) }
            }

            Section("Playback") {
                LabeledSlider(title: "Volume", value: $controller.settings.volume, range: 0...1, step: 0.01) { "\(Int(($0 * 100).rounded()))%" }
                Toggle("Remember position and settings per file", isOn: $controller.settings.restoreMediaState)
                Stepper("Default speed: \(Format.speed(controller.settings.defaultSpeed))", value: $controller.settings.defaultSpeed, in: -10...10, step: 0.05)
                Stepper("Default pitch: \(Format.semitones(controller.settings.defaultPitch))", value: $controller.settings.defaultPitch, in: -36...36, step: 1)
                Picker("Default pitch mode", selection: $controller.settings.defaultPitchMode) {
                    Text("Independent").tag(PitchMode.independent)
                    Text("Varispeed").tag(PitchMode.varispeed)
                }
                if !controller.audioTracks.isEmpty {
                    Picker("Audio track", selection: Binding(get: { controller.audioTrackIndex }, set: { controller.selectAudioTrack($0) })) {
                        ForEach(controller.audioTracks) { Text($0.label).tag($0.id) }
                    }
                    Picker("Channels", selection: Binding(get: { controller.channelMode }, set: { controller.setChannelMode($0) })) {
                        ForEach(ChannelMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
            }

            Section {
                Picker("Sound-only format", selection: $controller.settings.recordingAudioFormat) {
                    ForEach(RecordingAudioFormat.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Include captions in video recordings", isOn: $controller.settings.recordCaptions)
            } header: {
                Text("Recording")
            } footer: {
                Text("Recordings and exports are saved in the app's folder in the Files app. Video recordings stop when the app goes to the background; sound-only recordings continue.")
            }

            Section("Storage") {
                LabeledContent("Recordings", value: Format.bytes(usage.recordings))
                LabeledContent("Exports", value: Format.bytes(usage.exports))
                LabeledContent("Imported videos", value: Format.bytes(usage.imported))
                LabeledContent("Prepared audio (cache)", value: Format.bytes(usage.cache))
                Button("Clear prepared audio") {
                    controller.clearAudioCache()
                    usage = PlayerController.storageUsage()
                }
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                NavigationLink("Acknowledgements") { AcknowledgementsView() }
            }
        }
        .navigationTitle("Settings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { usage = await Task.detached(priority: .utility) { PlayerController.storageUsage() }.value }
    }

    @ViewBuilder private var captionStatusRow: some View {
        switch controller.captionStatus {
        case let .preparing(message): HStack { ProgressView(); Text(message).foregroundStyle(Theme.secondaryInk) }
        case let .failed(message): Text(message).foregroundStyle(Theme.record)
        default: EmptyView()
        }
    }

    @ViewBuilder private var accuracyRows: some View {
        Button(accuracyCheck.isRunning ? "Checking caption accuracy…" : "Check caption accuracy") {
            accuracyCheck.run(controller: controller)
        }
        .disabled(accuracyCheck.isRunning)
        if let status = accuracyCheck.status {
            Text(status).font(.footnote).foregroundStyle(Theme.secondaryInk)
        }
        ForEach(accuracyCheck.results) { result in
            LabeledContent("At \(Int((result.inaccuracy * 100).rounded()))% inaccuracy",
                           value: "\(Int((result.wordsRight * 100).rounded()))% of words right")
        }
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit().foregroundStyle(Theme.secondaryInk)
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
        }
    }
}

/// Caption sample drawn with the same renderer used for playback and recordings.
struct CaptionPreview: UIViewRepresentable {
    let style: CaptionStyle

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(white: 0.18, alpha: 1)
        let overlay = CaptionOverlayView()
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.blocks = ["the quick brown fox misheard", "a lazy dog"]
        container.addSubview(overlay)
        return container
    }

    func updateUIView(_ view: UIView, context: Context) {
        (view.subviews.first as? CaptionOverlayView)?.style = style
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                Text("Captions use Apple's on-device speech recognition (Speech framework).")
                Text("Caption inaccuracy uses a word list derived from the CMU Pronouncing Dictionary and the CMU Sphinx US English language model. Copyright © 1999–2016 Carnegie Mellon University. BSD-style licence.")
                Text("Accuracy-check speech: LibriVox recording of Jane Austen's Sense and Sensibility (public domain), five clips as distributed in the CMU PocketSphinx test data.")
                Text("Signalsmith Stretch 1.4.0 — pitch and time processing. Copyright © 2022 Geraint Luff / Signalsmith Audio Ltd. MIT licence. Modified in this app to support a stable zero-speed freeze.")
                Text("Signalsmith Linear 0.6.4 — FFT and STFT. Copyright © 2025 Signalsmith Audio. MIT licence.")
            } footer: {
                Text("Full licence texts are included with the source code in ThirdParty/.")
            }
        }
        .navigationTitle("Acknowledgements")
    }
}

/// Font choice in one tap: each name is shown in its own font.
struct FontChips: View {
    @Binding var selection: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Font")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CaptionStyle.fonts, id: \.self) { name in
                        let selected = name == selection
                        Button { selection = name } label: {
                            Text(name)
                                .font(Font(Self.sample(name) as CTFont))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(selected ? Theme.signal.opacity(0.22) : Theme.secondaryInk.opacity(0.12)))
                                .overlay(Capsule().strokeBorder(selected ? Theme.signal : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private static func sample(_ name: String) -> UIFont {
        var style = CaptionStyle()
        style.fontName = name
        style.fontSize = 16
        return style.uiFont()
    }
}

/// Colour choice in one tap from a short palette.
struct ColorSwatches: View {
    let title: String
    @Binding var selection: StoredColor
    let palette: [(name: String, color: StoredColor)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            HStack(spacing: 12) {
                ForEach(palette.indices, id: \.self) { i in
                    let entry = palette[i]
                    let selected = entry.color == selection
                    Button { selection = entry.color } label: {
                        Circle()
                            .fill(entry.color.color)
                            .frame(width: 30, height: 30)
                            .overlay(Circle().strokeBorder(Theme.secondaryInk.opacity(0.45), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().strokeBorder(selected ? Theme.signal : .clear, lineWidth: 2.5))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(entry.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

/// Runs the on-device caption accuracy check and keeps its results for the Settings screen.
@MainActor @Observable
final class CaptionAccuracyCheck {
    private(set) var results: [CaptionAccuracy.Result] = []
    private(set) var status: String?
    private(set) var isRunning = false

    func run(controller: PlayerController) {
        guard !isRunning else { return }
        isRunning = true
        results = []
        status = "Preparing…"
        controller.setAccuracyCheckRunning(true) // live captions pause so the check has the recogniser
        Task {
            do {
                results = try await CaptionAccuracy.run(seed: controller.settings.effectiveCaptionSeed) { fraction, text in
                    Task { @MainActor in
                        guard self.isRunning else { return }
                        self.status = "\(text) \(Int((fraction * 100).rounded()))%"
                    }
                }
                status = "Five clips of read speech (71 words), the same ones PocketSphinx, the previous recogniser, scored 63% on. The 0% line is the recogniser; the others add the mishearing on top."
            } catch {
                status = error.localizedDescription
            }
            isRunning = false
            controller.setAccuracyCheckRunning(false)
        }
    }
}
