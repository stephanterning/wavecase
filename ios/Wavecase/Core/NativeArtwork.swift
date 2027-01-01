import SwiftUI

struct NativeArtwork: View {
    let client: NativeClient
    let path: String?
    var query: [URLQueryItem] = []
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.13)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").imageScale(.medium).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: path.map { client.endpoint($0, query: query) }) {
                image = nil
                guard let path, let bytes = try? await client.asset(path, query: query),
                      !Task.isCancelled else { return }
                image = UIImage(data: bytes)
            }
    }
}
