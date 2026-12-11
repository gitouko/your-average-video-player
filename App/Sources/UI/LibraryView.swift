import MediaPlayer
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Recently opened media and the ways to open something new.
struct LibraryView: View {
    @Environment(PlayerController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    var embedded = false

    @State private var showingFiles = false
    @State private var showingCamera = false
    @State private var showingMusic = false
    @State private var photoItem: PhotosPickerItem?
    @State private var importing = false

    init(embedded: Bool = false) { self.embedded = embedded }

    var body: some View {
        List {
            Section {
                Button { showingFiles = true } label: { Label("Files", systemImage: "folder") }
                PhotosPicker(selection: $photoItem, matching: .videos, preferredItemEncoding: .current) {
                    Label("Photos", systemImage: "photo.on.rectangle")
                }
                if CameraPicker.isAvailable {
                    Button { showingCamera = true } label: { Label("Camera", systemImage: "video") }
                }
                Button { requestMusic() } label: { Label("Music library", systemImage: "music.note") }
            } header: {
                Text("Open")
            } footer: {
                if importing { HStack { ProgressView(); Text("Copying from Photos…") } }
            }

            if !controller.recentItems.isEmpty {
                Section("Recent") {
                    ForEach(controller.recentItems) { item in
                        Button { open(item) } label: { RecentRow(item: item, isCurrent: item.id == controller.current?.id) }
                    }
                    .onDelete { offsets in
                        for i in offsets { controller.removeFromLibrary(controller.recentItems[i]) }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            if !embedded { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.audiovisualContent, .movie, .audio]) { result in
            switch result {
            case let .success(url): openFile(url)
            case let .failure(error): controller.show(.error, error.localizedDescription)
            }
        }
        .sheet(isPresented: $showingCamera) {
            CameraPicker { url in
                do {
                    let copy = try ImportedFiles.copyIn(url)
                    finish(.appCopy(copy.lastPathComponent), title: "Camera " + Self.stamp())
                } catch { controller.show(.error, error.localizedDescription) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showingMusic) {
            MusicPicker { item in
                finish(.musicLibrary(item.persistentID), title: item.title ?? "Song")
            }
            .ignoresSafeArea()
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            importing = true
            Task {
                do {
                    if let movie = try await item.loadTransferable(type: ImportedMovie.self) {
                        await MainActor.run { finish(.appCopy(movie.url.lastPathComponent), title: "Video " + Self.stamp()) }
                    }
                } catch {
                    await MainActor.run { controller.show(.error, "The video couldn't be imported: \(error.localizedDescription)") }
                }
                await MainActor.run { importing = false; photoItem = nil }
            }
        }
    }

    private func open(_ item: MediaItem) {
        if item.id != controller.current?.id { controller.reopen(item) }
        if !embedded { dismiss() }
    }

    private func openFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            finish(.bookmark(try MediaResolver.bookmark(for: url)), title: url.deletingPathExtension().lastPathComponent)
        } catch {
            controller.show(.error, "The file couldn't be opened: \(error.localizedDescription)")
        }
    }

    private func finish(_ reference: MediaReference, title: String) {
        controller.open(reference, title: title)
        if !embedded { dismiss() }
    }

    private func requestMusic() {
        MPMediaLibrary.requestAuthorization { status in
            DispatchQueue.main.async {
                if status == .authorized { showingMusic = true } else {
                    controller.show(.error, "Allow access to your music library in Settings to open songs.")
                }
            }
        }
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: Date())
    }
}

private struct RecentRow: View {
    let item: MediaItem
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(isCurrent ? Theme.signal : Theme.secondaryInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(Format.time(item.duration, tenths: false)) · \(item.lastOpened.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch item.reference {
        case .musicLibrary: return "music.note"
        default: return item.hasVideo ? "film" : "waveform"
        }
    }
}

extension PlayerController {
    /// Files shared to the app ("Open in…") or opened in place from the Files app.
    func openIncoming(_ url: URL) {
        guard url.isFileURL else { return }
        let title = url.deletingPathExtension().lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let inbox = url.path.contains("/Documents/Inbox/") || url.path.hasPrefix(FileManager.default.temporaryDirectory.path)
            if inbox {
                let copy = try ImportedFiles.copyIn(url)
                open(.appCopy(copy.lastPathComponent), title: title)
            } else {
                open(.bookmark(try MediaResolver.bookmark(for: url)), title: title)
            }
        } catch {
            show(.error, "The file couldn't be opened: \(error.localizedDescription)")
        }
    }
}
