import SwiftUI
import UniformTypeIdentifiers

private let releaseKinds: [CatalogField.Choice] = [
    .init(id: "single", label: "Single"), .init(id: "ep", label: "EP"), .init(id: "album", label: "Album")
]

func createReleaseForm(artists: [CatalogArtist], preselected: String? = nil) -> CatalogForm {
    let selected = preselected ?? artists.first?.id ?? ""
    let choices = artists.map { CatalogField.Choice(id: $0.id, label: $0.name) }
    let slugs = Dictionary(uniqueKeysWithValues: artists.compactMap { artist in
        artist.slug.map { (artist.id, $0) }
    })
    return CatalogForm(title: "New Release", path: "releases", fields: [
        CatalogField(id: "artist", label: "Artist", kind: .choices(choices), value: selected),
        CatalogField(id: "name", label: "Title"),
        CatalogField(id: "kind", label: "Type", kind: .choices(releaseKinds), value: "single"),
        CatalogField(id: "slug", label: "Custom address (optional)", kind: .address)
    ], values: ["intent": "release"],
       artistSlugs: slugs, actionTitle: "Create Draft")
}

struct NativeReleasesView: View {
    let client: NativeClient
    let player: WavecasePlayback
    @State private var revision = 0
    @State private var search = ""
    @State private var form: CatalogForm?
    @State private var created: CatalogRecord?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("releases") as CatalogReleaseIndex }) { data in
            let matches = data.releases.filter {
                search.isEmpty || "\($0.release.title) \($0.artist.name)".localizedCaseInsensitiveContains(search)
            }
            List {
                ForEach(matches) { entry in
                    NavigationLink {
                        NativeReleaseDetailView(client: client, player: player, id: entry.id)
                    } label: {
                        CatalogReleaseRow(client: client, release: entry.release, subtitle: [entry.artist.name, entry.release.kindLabel, entry.release.published == true ? "Published" : "Draft"].joined(separator: " · "))
                    }
                }
            }
            .overlay {
                if matches.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView {
                            Label("No releases", systemImage: "square.stack")
                        } description: {
                            if data.artists.isEmpty { Text("Add an artist to create a release.") }
                        } actions: {
                            if data.artists.isEmpty {
                                NavigationLink("Artists") { NativeArtistsView(client: client, player: player) }
                            } else {
                                Button("Add Release") { form = createReleaseForm(artists: data.artists) }
                            }
                        }
                    } else { ContentUnavailableView.search(text: search) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Release", systemImage: "plus") { form = createReleaseForm(artists: data.artists) }
                        .disabled(data.artists.isEmpty)
                }
            }
        }
        .navigationTitle("Releases")
        .searchable(text: $search, prompt: "Title or artist")
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form) { result in
                revision += 1
                created = CatalogRecord(location: result.location)
            }
        }
        .navigationDestination(item: $created) {
            NativeReleaseDetailView(client: client, player: player, id: $0.id)
        }
    }
}

struct NativeReleaseDetailView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var revision = 0
    @State private var form: CatalogForm?
    @State private var preview: CatalogPreviewSource?
    @State private var showingActivity = false

    private var path: String { "release/\(id)" }

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get(path) as CatalogReleaseDetail }) { data in
            List {
                identity(data)
                managementActions(data)
                Section("Tracks") {
                    if data.tracks.isEmpty {
                        CatalogActionRow(title: "No tracks yet", subtitle: "Add the full track list, including tracks without audio", symbol: "music.note.list")
                    }
                    ForEach(data.tracks) { track in
                        NavigationLink {
                            NativeReleaseTrackEditor(client: client, player: player, releaseID: id, trackID: track.id) { revision += 1 }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(track.position.formatted()).foregroundStyle(.secondary).monospacedDigit()
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.title)
                                    Text(releaseTrackStatus(track))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Button("Add Track", systemImage: "plus") {
                        form = newTrackForm(data)
                    }
                }
                if data.release.published != true { readiness(data) }
                settings(data)
                Section {
                    publication(data)
                    CatalogMutationButton(client: client, label: "Delete Release", path: path,
                                          fields: ["intent": "delete"],
                                          explanation: "This permanently removes the release, tracks, artwork, audio and activity. Published links and downloads will stop working. The artist remains.",
                                          destructive: true) { _ in
                        stopAffectedPlayback()
                        dismiss()
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { releaseOptions(data) }
            }
            .onChange(of: data.release.audioEnabled) { _, enabled in
                if enabled != true { stopAffectedPlayback() }
            }
            .onChange(of: data.tracks.map(\.revision)) { _, _ in
                guard let item = player.item, let source = URLComponents(url: item.source, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "source" })?.value,
                      !data.tracks.contains(where: { $0.id == item.id && $0.revision == source }) else { return }
                stopAffectedPlayback()
            }
            .task(id: data.tracks.contains { $0.processing == true }) {
                guard data.tracks.contains(where: { $0.processing == true }) else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { break }
                    revision += 1
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Release")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form, player: player) { _ in revision += 1 }
        }
        .sheet(item: $preview) { source in CatalogPreviewSheet(client: client, player: player, source: source) }
        .navigationDestination(isPresented: $showingActivity) { NativeReleaseActivityView(client: client, id: id) }
    }

    private func previewSource(_ data: CatalogReleaseDetail) -> CatalogPreviewSource? {
        data.artist.slug.map { .release(artist: $0, slug: data.release.slug) }
    }

    private func stopAffectedPlayback() {
        let scopes = ["release:\(id)", "preview-release:\(id)"]
        if [player.item, player.loadingItem].compactMap({ $0 }).contains(where: {
            $0.installation == client.installation.origin && scopes.contains($0.scopeID)
        }) {
            player.stop()
        }
    }

    private func identity(_ data: CatalogReleaseDetail) -> some View {
        Section {
            CatalogIdentityLayout {
                Button {
                    form = coverForm(data)
                } label: {
                    CatalogArtwork(client: client, path: data.release.cover == true ? "release-assets/\(id)/cover" : nil, size: 80)
                        .id(revision)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "pencil.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor).font(.title3)
                        }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(data.release.cover == true ? "Change release artwork" : "Add release artwork")
                VStack(alignment: .leading, spacing: 5) {
                    Text(data.release.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    statusPill(published: data.release.published == true)
                    NavigationLink {
                        NativeArtistDetailView(client: client, player: player, id: data.artist.id)
                    } label: {
                        Text(data.artist.name).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    Text(data.release.summary).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func statusPill(published: Bool) -> some View {
        Text(published ? "Published" : "Private draft")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background((published ? Color.green : Color.orange).opacity(0.13), in: Capsule())
    }

    private func managementActions(_ data: CatalogReleaseDetail) -> some View {
        Section {
            ViewThatFits(in: .horizontal) {
                HStack { managementButtons(data) }
                VStack { managementButtons(data) }
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder private func managementButtons(_ data: CatalogReleaseDetail) -> some View {
        Button {
            form = releaseForm(data.release, preview: previewSource(data))
        } label: {
            Text("Edit Details").frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        if let source = previewSource(data) {
            Button { preview = source } label: {
                Text("Preview").frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
        }
    }

    private func readiness(_ data: CatalogReleaseDetail) -> some View {
        Section {
            Button { form = coverForm(data) } label: {
                CatalogActionRow(title: "Artwork", subtitle: data.release.cover == true ? "Added" : "Required",
                                 symbol: data.release.cover == true ? "checkmark.circle" : "photo")
            }
            Button { form = newTrackForm(data) } label: {
                CatalogActionRow(title: "Track List",
                                 subtitle: data.tracks.isEmpty ? "At least one named track required" : "\(data.tracks.count) tracks added",
                                 symbol: data.tracks.isEmpty ? "music.note.list" : "checkmark.circle")
            }
            Button { form = releaseForm(data.release, preview: previewSource(data), playbackFirst: true) } label: {
                CatalogActionRow(title: "Playback and Downloads",
                                 subtitle: data.release.audioEnabled == true ? "Enabled · Optional" : "Off · Optional",
                                 symbol: "headphones")
            }
        } header: {
            Text("Ready to Publish")
        } footer: {
            Text("Audio and additional metadata are optional. A draft is private to the artist’s owners.")
        }
    }

    private func settings(_ data: CatalogReleaseDetail) -> some View {
        Section("Release Settings") {
            Button { form = releaseForm(data.release, preview: previewSource(data), playbackFirst: true) } label: {
                CatalogActionRow(title: "Playback and Downloads",
                                 subtitle: data.release.audioEnabled == true ? "Enabled together" : "Off · Metadata stays public",
                                 symbol: "headphones")
            }
            NavigationLink {
                NativeReleaseActivityView(client: client, id: id)
            } label: {
                CatalogActionRow(title: "Activity", subtitle: "Visits, plays, link clicks and download requests", symbol: "chart.bar")
            }
        }
    }

    @ViewBuilder private func publication(_ data: CatalogReleaseDetail) -> some View {
        if data.release.published == true {
            CatalogMutationButton(client: client, label: "Unpublish Release", path: path,
                                  fields: ["intent": "unpublish"], explanation: "Listeners will lose access to the page and audio immediately. The public address stays the same when you publish again.") { _ in
                stopAffectedPlayback()
                revision += 1
            }
        } else {
            CatalogMutationButton(client: client, label: "Publish Release", path: path, fields: ["intent": "publish"],
                                  explanation: "The release will appear on the public artist profile. Anyone with its address can open it.") { _ in revision += 1 }
                .disabled(data.release.cover != true || data.tracks.isEmpty)
        }
    }

    private func releaseOptions(_ data: CatalogReleaseDetail) -> some View {
        Menu {
            Button("Edit Details", systemImage: "pencil") { form = releaseForm(data.release, preview: previewSource(data)) }
            Button("Change Artwork", systemImage: "photo") { form = coverForm(data) }
            if let source = previewSource(data) {
                Button("Preview Saved Version", systemImage: "eye") { preview = source }
            }
            Button("Activity", systemImage: "chart.bar") { showingActivity = true }
        } label: {
            Label("Release Options", systemImage: "ellipsis")
        }
    }

    private func newTrackForm(_ data: CatalogReleaseDetail) -> CatalogForm {
        CatalogForm(title: "Add Track", path: path, fields: [CatalogField(id: "title", label: "Title")],
                    values: ["intent": "add-track"], notice: "Add all tracks, including those without audio.",
                    preview: previewSource(data), actionTitle: "Add")
    }

    private func coverForm(_ data: CatalogReleaseDetail) -> CatalogForm {
        CatalogForm(title: "Release Artwork", path: path, values: ["intent": "cover"],
                    attachment: .init(field: "cover", label: "Choose Artwork", types: [.png, .jpeg, .webP]),
                    preview: previewSource(data))
    }

    private func releaseForm(_ release: CatalogRelease, preview: CatalogPreviewSource?, playbackFirst: Bool = false) -> CatalogForm {
        let metadata = [
            ("label", "Label"), ("catalogNumber", "Catalog number"),
            ("upc", "UPC or EAN"), ("genre", "Genre"), ("copyright", "Copyright"),
            ("phonographicCopyright", "Phonographic copyright"), ("credits", "Credits")
        ]
        let playback = CatalogField(id: "audioEnabled", label: "Enable Playback and Downloads", kind: .toggle,
                                    value: release.audioEnabled == true ? "1" : "")
        let details = [
            CatalogField(id: "title", label: "Title", value: release.title),
            CatalogField(id: "kind", label: "Type", kind: .choices(releaseKinds), value: release.kind),
            CatalogField(id: "description", label: "Description", kind: .longText, value: release.description ?? ""),
            CatalogField(id: "releaseDate", label: "Release Date", kind: .calendarDate, value: release.metadata?["releaseDate"] ?? "")
        ]
        let credits = metadata.map { key, label in
            CatalogField(id: key, label: label, kind: key == "credits" ? .longText : .text,
                         value: release.metadata?[key] ?? "", detail: key != "genre")
        }
        let fields = (playbackFirst ? [playback] + details : details + [playback]) + credits
        return CatalogForm(title: playbackFirst ? "Playback and Downloads" : "Release Details", path: path,
                           fields: fields, values: ["intent": "metadata"], links: release.links ?? [],
                           linksDisclosure: "Streaming and Shop Links",
                           notice: playbackFirst ? "Turning playback and downloads off keeps published artwork, track names and credits visible." : nil,
                           preview: preview)
    }
}

private struct NativeReleaseTrackEditor: View {
    let client: NativeClient
    let player: WavecasePlayback
    let releaseID: String
    let trackID: String
    let changed: () -> Void
    @State private var revision = 0
    @State private var form: CatalogForm?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("release/\(releaseID)") as CatalogReleaseDetail }) { data in
            if let track = data.tracks.first(where: { $0.id == trackID }) {
                List {
                    Section {
                        Text(track.title).font(.title2.bold())
                        LabeledContent("Track number", value: track.position.formatted())
                        Button("Edit Track Details") { form = trackForm(track, preview: previewSource(data)) }
                    }
                    Section("Audio") {
                        if track.processing == true { ProgressView(track.available ? "Preparing replacement…" : "Preparing audio…") }
                        if let failure = track.error { Text(failure).foregroundStyle(.secondary) }
                        if track.available {
                            if let duration = track.durationText { LabeledContent("Length", value: duration) }
                            if let bitDepth = track.bitDepth, let sampleRate = track.sampleRate {
                                LabeledContent("Original WAV", value: "\(bitDepth)-bit · \((Double(sampleRate) / 1000).formatted()) kHz")
                            }
                        } else if track.processing != true { Text("No audio uploaded").foregroundStyle(.secondary) }
                        Button(track.available ? "Replace Audio" : "Upload Audio", systemImage: "arrow.up.document") {
                            form = CatalogForm(title: track.available ? "Replace Audio" : "Upload Audio", path: "release/\(releaseID)",
                                               values: ["intent": "audio", "track": trackID],
                                               attachment: .init(field: "audio", label: "Choose WAV File", types: [.wav]),
                                               notice: "Choose a mono or stereo PCM WAV master. 24-bit / 48 kHz is preferred. Wavecase preserves the original download.",
                                               preview: previewSource(data), actionTitle: "Upload")
                        }
                        .disabled(track.processing == true)
                        if track.available || track.processing == true {
                            CatalogMutationButton(client: client, label: "Remove Audio", path: "release/\(releaseID)", fields: ["intent": "remove-audio", "track": trackID],
                                                  explanation: "This removes all audio for this release track and keeps its metadata.", destructive: true) { _ in updated() }
                        }
                    }
                }
                .task(id: track.processing == true) {
                    guard track.processing == true else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(3)) } catch { break }
                        revision += 1
                    }
                }
            } else {
                ContentUnavailableView("Track Unavailable", systemImage: "music.note")
            }
        }
        .navigationTitle("Track")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form, player: player) { _ in updated() }
        }
    }

    private func updated() {
        revision += 1
        changed()
    }

    private func previewSource(_ data: CatalogReleaseDetail) -> CatalogPreviewSource? {
        data.artist.slug.map { .release(artist: $0, slug: data.release.slug) }
    }

    private func trackForm(_ track: CatalogTrack, preview: CatalogPreviewSource?) -> CatalogForm {
        CatalogForm(title: "Track Details", path: "release/\(releaseID)", fields: [
            CatalogField(id: "title", label: "Title", value: track.title),
            CatalogField(id: "position", label: "Track number", kind: .number, value: String(track.position)),
            CatalogField(id: "explicit", label: "Explicit", kind: .toggle, value: track.metadata.explicit == true ? "1" : "")
        ] + track.metadata.fields.map { key, value in
            CatalogField(id: key, label: key == "isrc" ? "ISRC" : key.capitalized,
                         kind: key == "credits" ? .longText : .text, value: value ?? "",
                         detail: ["isrc", "songwriters", "producers", "credits"].contains(key))
        }, values: ["intent": "track", "track": trackID], preview: preview)
    }
}

private struct NativeReleaseActivityView: View {
    let client: NativeClient
    let id: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var page = 0

    var body: some View {
        CatalogLoad(revision: page, load: {
            try await client.get("release/\(id)", query: [.init(name: "page", value: String(page))]) as CatalogReleaseDetail
        }) { data in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(data.release.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Recorded activity").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                                             count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 16) {
                        metric("Page Visits", count("visit", in: data))
                        metric("Track Plays", count("play", in: data))
                        metric("Link Clicks", count("click", in: data))
                        metric(data.page == 0 && data.downloads.count < 50
                               ? "Download Requests" : "Requests on This Page", data.downloads.count)
                    }
                }
                Section("Plays by Track") {
                    if data.tracks.isEmpty { Text("No tracks yet").foregroundStyle(.secondary) }
                    ForEach(data.tracks) { track in
                        let plays = count("play", in: data) { $0.trackId == track.id }
                        CatalogActionRow(title: track.title, subtitle: !track.available && plays == 0 ? "No audio" : playCount(plays),
                                         symbol: "play")
                    }
                    let trackIDs = Set(data.tracks.map(\.id))
                    let removedPlays = count("play", in: data) { !trackIDs.contains($0.trackId ?? "") }
                    if removedPlays > 0 {
                        CatalogActionRow(title: "Removed Tracks", subtitle: playCount(removedPlays), symbol: "play")
                    }
                }
                externalClicks(data)
                downloadRequests(data)
            }
        }
        .navigationTitle("Release Activity")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func count(_ kind: String, in data: CatalogReleaseDetail,
                       matching: (CatalogReleaseDetail.Stat) -> Bool = { _ in true }) -> Int {
        data.stats.filter { $0.kind == kind && matching($0) }.reduce(0) { $0 + $1.count }
    }

    private func playCount(_ count: Int) -> String {
        count == 1 ? "1 playback start" : "\(count.formatted()) playback starts"
    }

    private func metric(_ label: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(count.formatted()).font(.title3.bold()).monospacedDigit()
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(count.formatted())
    }

    private func externalClicks(_ data: CatalogReleaseDetail) -> some View {
        let links = data.release.links ?? []
        let clickStats = data.stats.filter { $0.kind == "click" }
        let linkDetails = Set(links.map { "\($0.label) | \($0.url.absoluteString)" })
        let otherClicks = clickStats.filter { !linkDetails.contains($0.detail ?? "") }
        return Section("External Link Clicks") {
            if links.isEmpty && otherClicks.isEmpty {
                CatalogActionRow(title: "No service links", subtitle: "Add links in release details.", symbol: "link")
            }
            ForEach(links.indices, id: \.self) { index in
                let link = links[index]
                let clicks = count("click", in: data) { $0.detail == "\(link.label) | \(link.url.absoluteString)" }
                clickRow(link.label, destination: link.url.absoluteString, count: clicks)
            }
            ForEach(Array(otherClicks.enumerated()), id: \.offset) { _, stat in
                let detail = stat.detail?.components(separatedBy: " | ") ?? []
                clickRow(detail.first ?? "Unlisted Link", destination: detail.dropFirst().first, count: stat.count)
            }
        }
    }

    private func clickRow(_ name: String, destination: String?, count: Int) -> some View {
        NavigationLink {
            List {
                Section {
                    if let destination { LabeledContent("Destination", value: destination) }
                    LabeledContent("Recorded Clicks", value: count.formatted())
                } footer: {
                    Text("Authenticated owner clicks are excluded.")
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            CatalogActionRow(title: name, subtitle: count == 1 ? "1 click" : "\(count.formatted()) clicks", symbol: "link")
        }
    }

    private func downloadRequests(_ data: CatalogReleaseDetail) -> some View {
        Section {
            if data.downloads.isEmpty {
                Text(data.page == 0 ? "No download requests yet" : "No download requests on this page").foregroundStyle(.secondary)
            }
            ForEach(data.downloads) { request in
                let email = request.email ?? "Email unavailable"
                let date = catalogActivityDateLabel(request.createdAt)
                let details = request.detail?.split(separator: "\n").map(String.init) ?? []
                NavigationLink {
                    List {
                        Section("Request") {
                            LabeledContent("Email", value: email)
                            LabeledContent("Requested", value: date)
                            if let format = details.first { LabeledContent("Format", value: format) }
                        }
                        if details.count > 1 {
                            Section("Tracks Included") {
                                ForEach(details.dropFirst().indices, id: \.self) { index in Text(details[index]) }
                            }
                        }
                    }
                    .navigationTitle("Download Request")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    CatalogActionRow(title: email, subtitle: [date, details.first].compactMap { $0 }.joined(separator: " · "),
                                     symbol: "arrow.down.circle")
                }
            }
            if data.page > 0 { Button("Newer Requests") { page = data.page - 1 } }
            if data.downloads.count == 50 { Button("Older Requests") { page = data.page + 1 } }
        } header: {
            Text("Download Requests")
        } footer: {
            Text("Addresses are self-reported. A request does not confirm a completed transfer. Owner visits, plays and clicks are excluded. Owner download requests are included.")
        }
    }
}

private func releaseTrackStatus(_ track: CatalogTrack) -> String {
    if track.processing == true { return track.available ? "Preparing replacement. Current audio stays available." : "Preparing audio…" }
    if track.error != nil { return track.available ? "Replacement failed. Previous audio is available." : "Upload failed" }
    return track.available ? track.durationText ?? "Audio ready" : "No audio uploaded"
}
