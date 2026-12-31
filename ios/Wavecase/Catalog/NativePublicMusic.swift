import SwiftUI

struct NativePublicArtistView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let artist: String
    var preview = false

    var body: some View {
        CatalogLoad(load: {
            try await client.get("public-artist/\(artist)", query: previewItems(preview)) as CatalogPublicArtist
        }) { data in
            List {
                Section {
                    CatalogIdentityLayout {
                        CatalogArtwork(client: client, path: data.artist.image ? "artist-image/\(data.artist.id)" : nil, size: 112)
                        Text(data.artist.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Releases") {
                    if data.releases.isEmpty { Text("No published releases yet").foregroundStyle(.secondary) }
                    ForEach(data.releases) { release in
                        NavigationLink {
                            NativePublicReleaseView(client: client, player: player, artist: artist, release: release.slug, preview: preview)
                        } label: { CatalogReleaseRow(client: client, release: release) }
                    }
                }
                if let bio = data.artist.bio, !bio.isEmpty {
                    DisclosureGroup("About \(data.artist.name)") { Text(bio) }
                }
                if let links = data.artist.links, !links.isEmpty {
                    Section("Listen and Connect") { CatalogExternalLinks(links: links) }
                }
                if data.owner && !preview {
                    NavigationLink("Edit Artist") {
                        NativeArtistDetailView(client: client, player: player, id: data.artist.id)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Wavecase")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct NativePublicReleaseView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let artist: String
    let release: String
    var preview = false
    @State private var revision = 0
    @State private var visited = false
    @State private var downloads = false
    @State private var showingCredits = false
    @State private var showingNowPlaying = false

    var body: some View {
        CatalogLoad(revision: revision, load: {
            try await client.get("public-release/\(artist)/\(release)", query: previewItems(preview)) as CatalogPublicRelease
        }) { data in
            let playable = data.tracks.filter { $0.available && $0.audioMeasurements != nil && $0.revision != nil }
            let scope = releaseScope(data)
            List {
                identity(data)
                playbackActions(data, playable: playable, scope: scope)
                Section("Tracks") {
                    ForEach(data.tracks) { track in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(track.position.formatted()).foregroundStyle(.secondary).monospacedDigit()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title)
                                if track.metadata.explicit == true {
                                    Label("Explicit", systemImage: "e.square").font(.caption).foregroundStyle(.secondary)
                                }
                                if data.tracks.count > 1, let credits = trackCredits(track, primary: data.artist.name) {
                                    Text(credits).font(.subheadline).foregroundStyle(.secondary)
                                }
                                if !track.available || track.audioMeasurements == nil {
                                    Text(track.available ? "Preparing playback…" : "Audio not available here")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                } else if let duration = track.durationText {
                                    Text(duration).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            if let index = playable.firstIndex(where: { $0.id == track.id }) {
                                let selected = matchesRelease(player.item, scope: scope) && player.item?.id == track.id
                                Button(selected && player.isPlaying ? "Pause \(track.title)" : "Play \(track.title)",
                                       systemImage: selected && player.isPlaying ? "pause.fill" : "play.fill") {
                                    if selected { player.togglePlayback() } else { start(data, tracks: playable, at: index) }
                                }
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                if data.release.published == true && data.release.cover == true && data.tracks.contains(where: { $0.available }) {
                    Section {
                        Button("Download", systemImage: "arrow.down.circle") { downloads = true }
                    }
                }
                if let body = data.release.description, !body.isEmpty {
                    Section { DisclosureGroup("About This Release") { Text(body) } }
                }
                let links = data.release.links ?? []
                if !links.isEmpty {
                    Section("Listen and Connect") {
                        CatalogExternalLinks(links: links) { index in event(data, kind: "click", fields: ["link": String(index)]) }
                    }
                }
                Section("Credits") {
                    Button { showingCredits = true } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Metadata and Credits")
                                Text("Release details, songwriters and track credits")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "info.circle") }
                    }
                }
                if data.release.published == true {
                    Section {
                        ShareLink(item: data.canonical) { Label("Share Release", systemImage: "square.and.arrow.up") }
                    }
                }
                if !preview && data.owner {
                    NavigationLink("Edit Release") { NativeReleaseDetailView(client: client, player: player, id: data.release.id) }
                }
            }
            .onAppear {
                if preview && !matchesRelease(player.item, scope: scope) { player.pause() }
                if !visited {
                    visited = true
                    event(data, kind: "visit")
                }
            }
            .onChange(of: playable.map(\.revision)) { _, _ in
                guard let item = player.item, matchesRelease(item, scope: scope),
                      let source = URLComponents(url: item.source, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "source" })?.value,
                      !playable.contains(where: { $0.id == item.id && $0.revision == source }) else { return }
                player.stop()
            }
            .task(id: data.tracks.contains { $0.available && $0.audioMeasurements == nil }) {
                guard data.tracks.contains(where: { $0.available && $0.audioMeasurements == nil }) else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { break }
                    revision += 1
                }
            }
            .sheet(isPresented: $downloads) {
                NativeReleaseDownloadSheet(client: client, data: data, preview: preview)
            }
            .sheet(isPresented: $showingCredits) {
                NavigationStack {
                    List { credits(data) }
                        .listStyle(.insetGrouped)
                        .navigationTitle("Metadata and Credits")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Close") { showingCredits = false } }
                        }
                }
            }
            .sheet(isPresented: $showingNowPlaying) { WavecaseNowPlaying(player: player) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Wavecase")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func playbackActions(_ data: CatalogPublicRelease, playable: [CatalogTrack], scope: String) -> some View {
        let loaded = matchesRelease(player.item, scope: scope)
        let preparing = matchesRelease(player.loadingItem, scope: scope)
        let playing = loaded && player.isPlaying
        if !playable.isEmpty || data.tracks.contains(where: \.available) {
            Section {
                ViewThatFits(in: .horizontal) {
                    HStack { playbackButtons(data, playable: playable, loaded: loaded, preparing: preparing, playing: playing) }
                    VStack { playbackButtons(data, playable: playable, loaded: loaded, preparing: preparing, playing: playing) }
                }
                .listRowBackground(Color.clear)
                if matchesRelease(player.errorItem, scope: scope), let error = player.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func playbackButtons(_ data: CatalogPublicRelease, playable: [CatalogTrack], loaded: Bool, preparing: Bool, playing: Bool) -> some View {
        Button {
            if loaded { player.togglePlayback() } else { start(data, tracks: playable, at: 0) }
        } label: {
            if playable.isEmpty || preparing {
                Label("Preparing Playback…", systemImage: "hourglass")
                    .frame(maxWidth: .infinity, minHeight: 32)
            } else {
                Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(playable.isEmpty || preparing)
        if loaded {
            Button {
                showingNowPlaying = true
            } label: {
                Text("Now Playing").frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
        }
    }

    private func releaseScope(_ data: CatalogPublicRelease) -> String {
        (preview ? "preview-release:" : "release:") + data.release.id
    }

    private func matchesRelease(_ item: WavecaseAudioItem?, scope: String) -> Bool {
        item?.scopeID == scope && item?.installation == client.installation.origin &&
            item?.authorization == client.authorization
    }

    private func identity(_ data: CatalogPublicRelease) -> some View {
        Section {
            CatalogIdentityLayout {
                CatalogArtwork(client: client, path: data.release.cover == true ? "release-assets/\(data.release.id)/cover" : nil, size: 112)
                VStack(alignment: .leading, spacing: 6) {
                    Text(data.release.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    NavigationLink(data.artist.name) {
                        NativePublicArtistView(client: client, player: player, artist: artist, preview: preview)
                    }
                    if data.tracks.count == 1, let credits = data.tracks.first.flatMap({ trackCredits($0, primary: data.artist.name) }) {
                        Text(credits).font(.subheadline)
                    }
                    Text(data.release.summary).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder private func credits(_ data: CatalogPublicRelease) -> some View {
        Section("Release") {
            LabeledContent("Primary Artist", value: data.artist.name)
            LabeledContent("Type", value: data.release.kindLabel)
            if let date = data.release.releaseDate ?? data.release.metadata?["releaseDate"] {
                LabeledContent("Release Date", value: CatalogCalendarDate.date(date)?.formatted(date: .abbreviated, time: .omitted) ?? date)
            }
            let metadata = data.release.metadata ?? [:]
            ForEach(metadata.keys.sorted().filter { $0 != "releaseDate" }, id: \.self) { key in
                if let value = metadata[key], !value.isEmpty {
                    LabeledContent(fieldLabel(key), value: value)
                }
            }
        }
        ForEach(data.tracks) { track in
            Section(track.title) {
                ForEach(track.metadata.fields, id: \.0) { key, value in
                    if let value, !value.isEmpty {
                        if key == "songwriters" {
                            ForEach(songwriterLinks(value), id: \.name) { writer in
                                if writer.slug.isEmpty { Text(writer.name) }
                                else {
                                    NavigationLink {
                                        NativeSongwriterView(client: client, player: player, slug: writer.slug, preview: preview)
                                    } label: {
                                        CatalogActionRow(title: writer.name, subtitle: "Songwriter", symbol: "person")
                                    }
                                }
                            }
                        } else { LabeledContent(fieldLabel(key), value: value) }
                    }
                }
                if let bits = track.bitDepth, let rate = track.sampleRate {
                    LabeledContent("Original WAV", value: "\(bits)-bit · \((Double(rate) / 1000).formatted()) kHz")
                }
                LabeledContent("Explicit", value: track.metadata.explicit == true ? "Yes" : "No")
            }
        }
    }

    private func start(_ data: CatalogPublicRelease, tracks: [CatalogTrack], at index: Int) {
        let cover = data.release.cover == true ? client.endpoint("release-assets/\(data.release.id)/artwork.jpg", query: previewItems(preview)) : nil
        let playbackItems = tracks.map { track in
            WavecaseAudioItem(id: track.id, scopeID: releaseScope(data), title: track.title,
                              artist: track.metadata.artist.flatMap { $0.isEmpty ? nil : $0 } ?? data.artist.name,
                              source: client.endpoint("release-assets/\(data.release.id)/audio", query: [
                                .init(name: "track", value: track.id), .init(name: "source", value: track.revision)
                              ] + previewItems(preview)), artwork: cover, installation: client.installation.origin,
                              authorization: client.authorization, gainDB: track.audioMeasurements?.gainDB ?? 0,
                              duration: track.duration)
        }
        let report: ((WavecaseAudioItem) -> Void)?
        if !data.owner && !preview && data.release.published == true {
            let releaseID = data.release.id
            report = { [client] item in
                reportReleaseEvent(client: client, releaseID: releaseID, kind: "play", fields: ["track": item.id])
            }
        } else { report = nil }
        player.playQueue(playbackItems, startingAt: index, onPlay: report)
    }

    private func event(_ data: CatalogPublicRelease, kind: String, fields: [String: String] = [:]) {
        guard !data.owner, !preview, data.release.published == true else { return }
        reportReleaseEvent(client: client, releaseID: data.release.id, kind: kind, fields: fields)
    }
}

private func reportReleaseEvent(client: NativeClient, releaseID: String, kind: String, fields: [String: String]) {
    let values = fields.merging(["kind": kind, "eventId": UUID().uuidString], uniquingKeysWith: { _, latest in latest })
    Task {
        do { try await client.submitForm("release-assets/\(releaseID)/events", fields: values) }
        catch { /* Playback and browsing remain usable if telemetry is unavailable. */ }
    }
}

struct NativeSongwriterView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let slug: String
    var preview = false

    var body: some View {
        CatalogLoad(load: { try await client.get("songwriter/\(slug)") as CatalogSongwriter }) { data in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(data.name).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text("Songwriter").foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Releases") {
                    ForEach(data.releases) { release in
                        NavigationLink {
                            NativePublicReleaseView(client: client, player: player, artist: release.artist.slug, release: release.slug, preview: preview)
                        } label: {
                            HStack(spacing: 12) {
                                CatalogArtwork(client: client, path: "release-assets/\(release.id)/cover")
                                VStack(alignment: .leading) {
                                    Text("\(release.artist.name) — \(release.title)")
                                    Text(songwriterReleaseSubtitle(release)).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Songwriter")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func songwriterReleaseSubtitle(_ release: CatalogSongwriter.Entry) -> String {
        let kind = release.kind == "ep" ? "EP" : release.kind.capitalized
        let date = release.releaseDate.flatMap(CatalogCalendarDate.date)?.formatted(date: .abbreviated, time: .omitted)
        return [kind, date].compactMap { $0 }.joined(separator: " · ")
    }
}

private func previewItems(_ preview: Bool) -> [URLQueryItem] {
    preview ? [.init(name: "preview", value: "1")] : []
}

private func trackCredits(_ track: CatalogTrack, primary: String) -> String? {
    let artist = (track.metadata.artist ?? "").split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    var seen = Set([primary.lowercased()])
    let additional = artist.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.joined(separator: ", ")
    let guests = track.metadata.guests?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let combined = [additional, guests.isEmpty ? "" : "Featuring \(guests)"].filter { !$0.isEmpty }.joined(separator: " · ")
    return combined.isEmpty ? nil : combined
}

private func fieldLabel(_ key: String) -> String {
    switch key {
    case "releaseDate": "Release date"
    case "catalogNumber": "Catalog number"
    case "phonographicCopyright": "Phonographic copyright"
    case "isrc": "ISRC"
    case "upc": "UPC"
    default: key.capitalized
    }
}

private func songwriterLinks(_ credits: String) -> [(name: String, slug: String)] {
    var seen = Set<String>()
    return credits.components(separatedBy: CharacterSet(charactersIn: ",;\n\r")).compactMap { part in
        let name = part.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty else { return nil }
        let slug = name.decomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\\p{M}", with: "", options: .regularExpression)
            .lowercased()
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return seen.insert(slug.isEmpty ? name : slug).inserted ? (name, slug) : nil
    }
}

private struct NativeReleaseDownloadSheet: View {
    private struct Lookup: Equatable {
        let selection: String
        let generation: Int
    }

    let client: NativeClient
    let data: CatalogPublicRelease
    let preview: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ""
    @State private var format = "wav"
    @State private var email = ""
    @FocusState private var emailFocused: Bool
    @State private var package: CatalogDownloadPackage?
    @State private var generation = 0
    @State private var fetchingInfo = true
    @State private var lookupError: String?
    @State private var downloadProgress: NativeTransferProgress?
    @State private var error: String?
    @State private var file: URL?
    @State private var previewNotice = false
    @State private var transfer: Task<Void, Never>?

    private var loading: Bool { downloadProgress != nil }
    private var path: String { "release-assets/\(data.release.id)" }
    private var available: [CatalogDownloadPackage.Track] {
        package?.available ?? data.tracks.filter(\.available).map { .init(id: $0.id, title: $0.title, position: $0.position) }
    }

    private var formats: [CatalogField.Choice] {
        [CatalogField.Choice(id: "wav", label: "WAV"), .init(id: "flac", label: "FLAC"),
         .init(id: "mp3", label: "MP3"), .init(id: "original", label: "Original WAV")]
            .filter { package?.formats == nil || package?.formats?[$0.id] != nil }
    }

    private var canDownload: Bool {
        !loading && !fetchingInfo && lookupError == nil && package?.revision != nil &&
            !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if let file {
                    Section {
                        ShareLink(item: file) { Label("Save or Share ZIP", systemImage: "square.and.arrow.up") }
                    }
                } else {
                    packageSection
                    formatSection
                    Section {
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress).keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($emailFocused)
                        if let error {
                            Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                        }
                    } footer: {
                        Text("Current release owners can see this address with your request. Wavecase does not email you or add you to a mailing list.")
                    }
                    if previewNotice { Section { Text("Preview only. Nothing was sent or saved.") } }
                }
            }
            .disabled(loading)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let downloadProgress {
                    NativeTransferProgressView(progress: downloadProgress, transfer: .zipDownload)
                }
            }
            .navigationTitle("Download Release")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(file == nil ? "Cancel" : "Done") { dismiss() } }
                if file == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Download") {
                            guard transfer == nil else { return }
                            emailFocused = false
                            transfer = Task { await download() }
                        }
                        .disabled(!canDownload)
                    }
                }
            }
            .task(id: Lookup(selection: selection, generation: generation)) { await loadInfo(selection) }
        }
        .interactiveDismissDisabled(loading)
        .onDisappear {
            transfer?.cancel()
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
    }

    private var packageSection: some View {
        Section("Package") {
            Picker("Audio", selection: $selection) {
                Text("Complete available release").tag("")
                ForEach(available) { track in Text(track.title).tag(track.id) }
            }
            if fetchingInfo {
                ProgressView("Checking included tracks…")
            } else if let lookupError {
                Label(lookupError, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                Button("Check Again") { generation += 1 }
            } else if let package {
                ForEach(package.included) { track in Text("\(track.position). \(track.title)") }
                if package.included.isEmpty {
                    Text("No audio is available for this package.").foregroundStyle(.secondary)
                } else {
                    Text("\(package.included.count) of \(package.total) tracks included").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var formatSection: some View {
        Section("Format") {
            Picker("Format", selection: $format) {
                ForEach(formats) { choice in Text(choice.label).tag(choice.id) }
            }
            if let detail = package?.formats?[format], !fetchingInfo {
                Text(format == "mp3" ? detail.summary + " · 320 kbps" : detail.summary).foregroundStyle(.secondary)
            } else if package?.revision != nil && !fetchingInfo {
                Text("Format and size details are unavailable.").foregroundStyle(.secondary)
            }
        }
    }

    private func loadInfo(_ selected: String) async {
        fetchingInfo = true
        lookupError = nil
        let track = selected.isEmpty ? [] : [URLQueryItem(name: "track", value: selected)]
        do {
            let current: CatalogDownloadPackage = try await client.get(path + "/download-info", query: track + previewItems(preview) + [.init(name: "package", value: "1")])
            try Task.checkCancellation()
            package = current
            if !selected.isEmpty && !current.available.contains(where: { $0.id == selected }) {
                selection = ""
                return
            }
            if let details = current.formats, details[format] == nil { format = "mp3" }
        } catch {
            guard !Task.isCancelled else { return }
            lookupError = error.localizedDescription
        }
        fetchingInfo = false
    }

    private func download() async {
        defer { transfer = nil }
        guard canDownload, let revision = package?.revision else { return }
        if preview {
            previewNotice = true
            AccessibilityNotification.Announcement("Preview only. Nothing was sent or saved.").post()
            return
        }
        downloadProgress = .preparing
        error = nil
        defer { downloadProgress = nil }
        do {
            let result = try await client.download(path + "/download", fields: [
                "track": selection, "format": format, "email": email, "packageRevision": revision
            ]) { downloadProgress = $0 }
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: result.deletingLastPathComponent())
                return
            }
            file = result
            email = ""
            AccessibilityNotification.Announcement("Download ready to save or share.").post()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            if let status = error as? ConnectionError, case .http(let code, _) = status,
               [401, 403, 404, 409].contains(code) { generation += 1 }
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}
