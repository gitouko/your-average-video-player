import SwiftUI

struct SettingsView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var usage = PlayerController.StorageUsage()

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
                Picker("Style", selection: $controller.settings.captionMode) {
                    ForEach(CaptionMode.allCases) { Text($0.label).tag($0) }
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
            } header: {
                Text("Captions")
            } footer: {
                Text("Captions come from a speech recogniser running on this iPhone that listens to the sound as you hear it, so they react to speed, pitch, reverse and scrubbing. Caption inaccuracy distorts only what the recogniser hears; what you hear and record is unchanged.")
            }

            Section("Caption appearance") {
                CaptionPreview(style: controller.settings.captionStyle)
                    .frame(height: 110)
                    .listRowInsets(EdgeInsets())
                Picker("Font", selection: $controller.settings.captionStyle.fontName) {
                    ForEach(CaptionStyle.fonts, id: \.self) { Text($0).tag($0) }
                }
                LabeledSlider(title: "Size", value: $controller.settings.captionStyle.fontSize, range: CaptionStyle.sizeRange, step: 1) { "\(Int($0)) pt" }
                ColorPicker("Text colour", selection: colorBinding(\.textColor), supportsOpacity: false)
                ColorPicker("Background colour", selection: colorBinding(\.backgroundColor), supportsOpacity: false)
                LabeledSlider(title: "Background opacity", value: $controller.settings.captionStyle.backgroundOpacity, range: 0...1, step: 0.05) { "\(Int(($0 * 100).rounded()))%" }
                Picker("Position", selection: $controller.settings.captionStyle.position) {
                    ForEach(CaptionPosition.allCases) { Text($0.label).tag($0) }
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
        case .loading: HStack { ProgressView(); Text("Loading speech models…").foregroundStyle(Theme.secondaryInk) }
        case let .failed(message): Text(message).foregroundStyle(Theme.record)
        default: EmptyView()
        }
    }

    private func colorBinding(_ key: WritableKeyPath<CaptionStyle, StoredColor>) -> Binding<Color> {
        Binding(get: { controller.settings.captionStyle[keyPath: key].color },
                set: { controller.settings.captionStyle[keyPath: key] = StoredColor($0) })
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
                Text("CMU PocketSphinx 5.1.1 — speech recognition engine. Copyright © 1999–2016 Carnegie Mellon University. BSD 2-clause licence.")
                Text("US English acoustic model. Copyright © 2015 Alpha Cephei Inc. BSD 2-clause licence. US English language model and CMU Pronouncing Dictionary, distributed with PocketSphinx.")
                Text("Signalsmith Stretch 1.4.0 — pitch and time processing. Copyright © 2022 Geraint Luff / Signalsmith Audio Ltd. MIT licence. Modified in this app to support a stable zero-speed freeze.")
                Text("Signalsmith Linear 0.6.4 — FFT and STFT. Copyright © 2025 Signalsmith Audio. MIT licence.")
            } footer: {
                Text("Full licence texts are included with the source code in ThirdParty/.")
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
