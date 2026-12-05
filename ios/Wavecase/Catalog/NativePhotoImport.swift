import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct NativePhotoImport: View {
    @Binding var loading: Bool
    let onSelect: (NativeImportedPhoto) -> Void
    let onError: (Error) -> Void
    @State private var selection: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
            Label("Choose Photo", systemImage: "photo.on.rectangle")
        }
        .disabled(loading)
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            defer { loading = false }
            do {
                guard let original = try await selection.loadTransferable(type: Data.self) else {
                    throw PhotoError.unreadable
                }
                let rendition = try await Task.detached(priority: .userInitiated) { try artworkRendition(original) }.value
                try Task.checkCancellation()
                onSelect(try NativeImportedPhoto(rendition.data, fileExtension: rendition.fileExtension))
            } catch {
                if !Task.isCancelled { onError(error) }
            }
        }
        if loading { ProgressView("Preparing image…") }
    }
}

final class NativeImportedPhoto: Sendable {
    let url: URL

    init(_ rendition: Data, fileExtension: String) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let output = folder.appending(path: "Artwork.\(fileExtension)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do { try rendition.write(to: output) }
        catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        url = output
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

private enum PhotoError: LocalizedError {
    case unreadable, tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable: "Couldn’t open this photo. Choose another image."
        case .tooLarge: "The artwork exceeds 10 MB. Choose a smaller image."
        }
    }
}

private func artworkRendition(_ original: Data) throws -> (data: Data, fileExtension: String) {
    let maxBytes = 10 * 1024 * 1024
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(original as CFData, options) else {
        throw PhotoError.unreadable
    }
    if let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
       [.jpeg, .png, .webP].contains(type), let fileExtension = type.preferredFilenameExtension {
        guard original.count <= maxBytes else { throw PhotoError.tooLarge }
        return (original, fileExtension)
    }
    let thumbnail = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 2000
    ] as CFDictionary
    let png = NSMutableData()
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail),
          let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
        throw PhotoError.unreadable
    }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw PhotoError.unreadable }
    guard png.length <= maxBytes else { throw PhotoError.tooLarge }
    return (png as Data, "png")
}
