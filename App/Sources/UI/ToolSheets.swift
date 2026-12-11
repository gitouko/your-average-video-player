import SwiftUI

struct PresetsView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: PlaybackPreset?

    var body: some View {
        List {
            Section {
                Button { name = ""; naming = true } label: {
                    Label("Save current settings", systemImage: "plus")
                }
                .disabled(controller.loadState != .ready)
            } footer: {
                Text("Now: \(Format.speed(controller.speed)), \(Format.semitones(controller.pitch))\(controller.pitchMode == .varispeed ? ", Varispeed" : "")")
            }
            Section("Presets") {
                if controller.presets.isEmpty {
                    Text("No presets yet.").foregroundStyle(Theme.secondaryInk)
                }
                ForEach(controller.presets) { preset in
                    Button {
                        controller.apply(preset)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name).foregroundStyle(Theme.ink)
                            Text("\(Format.speed(preset.speed)) · \(Format.semitones(preset.pitch))\(preset.pitchMode == .varispeed ? " · Varispeed" : "")")
                                .font(.caption).foregroundStyle(Theme.secondaryInk)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button("Update") { controller.updatePreset(preset.id) }.tint(Theme.signal)
                    }
                    .contextMenu {
                        Button("Update to current settings") { controller.updatePreset(preset.id) }
                        Button("Rename…") { name = preset.name; renaming = preset }
                    }
                }
                .onDelete { controller.deletePresets(at: $0) }
            }
        }
        .navigationTitle("Presets")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .alert("New preset", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { controller.saveCurrentAsPreset(named: name) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename preset", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") { if let p = renaming { controller.renamePreset(p.id, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct MarkersView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Marker?
    @State private var name = ""

    var body: some View {
        List {
            Section {
                Button { controller.addMarker() } label: { Label("Add marker here (\(Format.time(controller.position)))", systemImage: "flag") }
                    .disabled(controller.loadState != .ready)
            } footer: {
                Text("You can also touch and hold the waveform to drop a marker.")
            }
            Section("Markers") {
                if controller.markers.isEmpty { Text("No markers yet.").foregroundStyle(Theme.secondaryInk) }
                ForEach(controller.markers) { marker in
                    Button {
                        controller.seek(to: marker.time)
                        dismiss()
                    } label: {
                        HStack {
                            Text(Format.time(marker.time)).font(Theme.smallReadout).foregroundStyle(Theme.secondaryInk)
                            Text(marker.name).foregroundStyle(Theme.ink)
                        }
                    }
                    .contextMenu {
                        Button("Rename…") { name = marker.name; renaming = marker }
                        Button("Move to playhead") { controller.moveMarker(marker.id, to: controller.clock.position) }
                        Button("Delete", role: .destructive) { controller.deleteMarker(marker.id) }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { controller.deleteMarker(marker.id) }
                        Button("Rename") { name = marker.name; renaming = marker }
                    }
                }
            }
        }
        .navigationTitle("Markers")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .alert("Rename marker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") { if let m = renaming { controller.renameMarker(m.id, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct RecordingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []

    var body: some View {
        List {
            if files.isEmpty {
                Text("Recordings you make appear here and in the Files app.").foregroundStyle(Theme.secondaryInk)
            }
            ForEach(files, id: \.self) { url in
                HStack {
                    Image(systemName: url.pathExtension == "mp4" ? "film" : "waveform").foregroundStyle(Theme.secondaryInk).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                        Text("\(url.pathExtension.uppercased()) · \(Format.bytes(Self.size(of: url)))").font(.caption).foregroundStyle(Theme.secondaryInk)
                    }
                    Spacer()
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                }
            }
            .onDelete { offsets in
                for i in offsets { try? FileManager.default.removeItem(at: files[i]) }
                reload()
            }
        }
        .navigationTitle("Recordings")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear(perform: reload)
    }

    private func reload() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: AppDirectories.recordings, includingPropertiesForKeys: [.creationDateKey])) ?? []
        files = urls.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a > b
        }
    }

    static func size(of url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
}

/// Offline export of processed audio: the loop or the whole track at the current settings.
struct ExportView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var format = RecordingAudioFormat.m4a
    @State private var loopOnly = true

    private var hasLoop: Bool { controller.loopStart != nil && controller.loopEnd != nil }

    var body: some View {
        Form {
            Section {
                Picker("Format", selection: $format) {
                    ForEach(RecordingAudioFormat.allCases) { Text($0.label).tag($0) }
                }
                if hasLoop {
                    Picker("Range", selection: $loopOnly) {
                        Text("Loop (\(Format.time(controller.loopStart ?? 0))–\(Format.time(controller.loopEnd ?? 0)))").tag(true)
                        Text("Whole track").tag(false)
                    }
                }
                LabeledContent("Settings", value: "\(Format.speed(controller.speed)), \(Format.semitones(controller.pitch))\(controller.pitchMode == .varispeed ? ", Varispeed" : "")")
                LabeledContent("Length", value: Format.time(exportLength, tenths: false))
            } footer: {
                Text("Exports the sound with the current speed, pitch and channels, without captions. Freezing and scrubbing are live-only; record a session to keep them.")
            }
            Section {
                if let p = controller.exportProgress {
                    ProgressView(value: p) { Text("Exporting…") }
                    Button("Cancel", role: .destructive) { controller.cancelExport() }
                } else {
                    Button("Export") { controller.exportAudio(format: format, loopOnly: hasLoop && loopOnly) }
                        .disabled(controller.loadState != .ready || controller.speed == 0)
                }
                if let url = controller.exportedURL {
                    ShareLink(item: url) { Label("Share \(url.lastPathComponent)", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Export audio")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }

    private var exportLength: Double {
        guard controller.speed != 0 else { return 0 }
        let span = hasLoop && loopOnly ? (controller.loopEnd ?? 0) - (controller.loopStart ?? 0) : controller.duration
        return span / abs(controller.speed)
    }
}
