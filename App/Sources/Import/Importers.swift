import MediaPlayer
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A movie received from Photos, copied into the app's Imported folder (the picker only
/// provides a temporary file, so a copy is the only way to reopen it later).
struct ImportedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            ImportedMovie(url: try ImportedFiles.copyIn(received.file))
        }
    }
}

enum ImportedFiles {
    /// Moves or copies a temporary file into Library/Imported with a unique name.
    static func copyIn(_ source: URL) throws -> URL {
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let dest = AppDirectories.imported.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard AppDirectories.freeSpace() > size + 200_000_000 else {
            throw MediaResolver.Unavailable(reason: "There isn't enough free storage to import this video.")
        }
        do {
            try FileManager.default.moveItem(at: source, to: dest)
        } catch {
            try FileManager.default.copyItem(at: source, to: dest)
        }
        return dest
    }
}

/// Camera capture of a new video.
struct CameraPicker: UIViewControllerRepresentable {
    let onPicked: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    init(onPicked: @escaping (URL) -> Void) { self.onPicked = onPicked }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.movie.identifier]
        picker.cameraCaptureMode = .video
        picker.videoQuality = .typeHigh
        picker.videoMaximumDuration = MediaInspector.maxDuration
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL { parent.onPicked(url) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
}

/// Songs from the Music library (DRM-free, downloaded items only).
struct MusicPicker: UIViewControllerRepresentable {
    let onPicked: (MPMediaItem) -> Void
    @Environment(\.dismiss) private var dismiss

    init(onPicked: @escaping (MPMediaItem) -> Void) { self.onPicked = onPicked }

    func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .anyAudio)
        picker.allowsPickingMultipleItems = false
        picker.showsCloudItems = false
        picker.showsItemsWithProtectedAssets = false
        picker.prompt = "Choose a song"
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: MPMediaPickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        let parent: MusicPicker
        init(_ parent: MusicPicker) { self.parent = parent }

        func mediaPicker(_ picker: MPMediaPickerController, didPickMediaItems collection: MPMediaItemCollection) {
            if let item = collection.items.first { parent.onPicked(item) }
            parent.dismiss()
        }

        func mediaPickerDidCancel(_ picker: MPMediaPickerController) { parent.dismiss() }
    }
}
