import SwiftUI

struct DemoListOrder: DynamicProperty {
    enum Field: String, CaseIterable {
        case updated = "Updated", created = "Created", title = "Name", artist = "Artist"
        case versions = "Versions", favorite = "Favorite"

        var startsAscending: Bool { self == .title || self == .artist }
    }

    @AppStorage private var field: Field
    @AppStorage var ascending: Bool

    init(installation: Installation) {
        let key = "demos.sort.\(installation.id)"
        _field = AppStorage(wrappedValue: .updated, key)
        _ascending = AppStorage(wrappedValue: false, key + ".ascending")
    }

    var selectedField: Binding<Field> {
        Binding(get: { field }, set: { choice in
            if field == choice {
                ascending.toggle()
            } else {
                field = choice
                ascending = choice.startsAscending
            }
        })
    }

    func rows(_ tracks: [DemoListRow], query: String) -> [DemoListRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Let the locale distinguish letters such as Å from A in Swedish.
        let textOptions: String.CompareOptions = [.caseInsensitive, .numeric]
        return tracks.filter {
            term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) || $0.artist.localizedCaseInsensitiveContains(term)
        }.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch field {
            case .updated:
                guard (lhs.updatedAt == nil) == (rhs.updatedAt == nil) else { return lhs.updatedAt != nil }
                comparison = (lhs.updatedAt ?? "").compare(rhs.updatedAt ?? "")
            case .created: comparison = lhs.createdAt.compare(rhs.createdAt)
            case .title: comparison = lhs.title.compare(rhs.title, options: textOptions, locale: .current)
            case .artist: comparison = lhs.artist.compare(rhs.artist, options: textOptions, locale: .current)
            case .versions:
                comparison = lhs.versionCount == rhs.versionCount ? .orderedSame :
                    (lhs.versionCount < rhs.versionCount ? .orderedAscending : .orderedDescending)
            case .favorite:
                comparison = lhs.favorite == rhs.favorite ? .orderedSame :
                    (lhs.favorite ? .orderedDescending : .orderedAscending)
            }
            if comparison != .orderedSame {
                return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
            }
            // Match the web library within each group, regardless of sort direction.
            if lhs.updatedAt != rhs.updatedAt { return (lhs.updatedAt ?? "") > (rhs.updatedAt ?? "") }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id < rhs.id
        }
    }
}

struct DemoSortMenu: View {
    var order: DemoListOrder

    var body: some View {
        Menu {
            Picker("Sort by", selection: order.selectedField) {
                ForEach(DemoListOrder.Field.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Button(order.ascending ? "Sort descending" : "Sort ascending", systemImage: order.ascending ? "arrow.down" : "arrow.up") {
                order.ascending.toggle()
            }
        } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
    }
}

struct DemoRow<Destination: View>: View {
    let client: NativeClient
    let player: WavecasePlayback
    let demo: DemoListRow
    let playable: DemoPlayable?
    let favorite: () async -> Void
    @ViewBuilder let destination: (DemoRowIdentity) -> Destination
    @State private var savingFavorite = false

    var body: some View {
        let active = player.item?.scopeID == demo.id && player.item?.installation == client.installation.origin
        let playing = active && player.isPlaying
        HStack(spacing: 10) {
            Button {
                if active { player.togglePlayback() }
                else if let playable { player.play(playable.item(for: demo, using: client)) }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(playable == nil && !active)
            .accessibilityLabel(playing ? "Pause \(demo.title)" : "Play \(demo.title)")

            VStack(alignment: .leading, spacing: 4) {
                destination(DemoRowIdentity(client: client, demo: demo))
                if let failed = player.errorItem, failed.scopeID == demo.id,
                   failed.installation == client.installation.origin, failed.authorization == client.authorization,
                   let error = player.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }

            Button {
                Task {
                    savingFavorite = true
                    defer { savingFavorite = false }
                    await favorite()
                }
            } label: {
                Image(systemName: demo.favorite ? "heart.fill" : "heart")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(savingFavorite)
            .buttonStyle(.borderless)
            .accessibilityLabel(demo.favorite ? "Remove favorite" : "Add favorite")
        }
    }
}

struct DemoRowIdentity: View {
    let client: NativeClient
    let demo: DemoListRow

    var body: some View {
        HStack {
            NativeArtwork(client: client, path: demo.cover ? "artwork/\(demo.id)" : nil)
                .frame(width: 42, height: 42)
                .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(demo.title).foregroundStyle(.primary)
                if !demo.artist.isEmpty { Text(demo.artist).font(.subheadline).foregroundStyle(.secondary) }
                if let name = demo.latestVersion {
                    Text([name, demo.latestStatus?.capitalized].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(demo.versionCount == 1 ? "1 version" : "\(demo.versionCount) versions")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
