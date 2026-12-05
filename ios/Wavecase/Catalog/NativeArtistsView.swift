import SwiftUI
import UniformTypeIdentifiers

struct CatalogRecord: Hashable {
    let id: String

    init?(location: String?) {
        guard let id = location?.split(separator: "/").last.map(String.init),
              UUID(uuidString: id) != nil else { return nil }
        self.id = id
    }
}

struct NativeArtistsView: View {
    let client: NativeClient
    let player: WavecasePlayback
    @State private var revision = 0
    @State private var query = ""
    @State private var adding = false
    @State private var created: CatalogRecord?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("artists") as CatalogArtistIndex }) { data in
            let matches = data.artists.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            List {
                ForEach(matches) { artist in
                    NavigationLink {
                        NativeArtistDetailView(client: client, player: player, id: artist.id)
                    } label: {
                        HStack(spacing: 12) {
                            CatalogArtwork(client: client, path: artist.image ? "artist-image/\(artist.id)" : nil)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(artist.name)
                                if let count = artist.releases {
                                    Text(count == 1 ? "1 release" : "\(count) releases")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty {
                    if query.isEmpty {
                        ContentUnavailableView {
                            Label("No artists", systemImage: "person.2")
                        } actions: {
                            Button("Add Artist") { adding = true }
                        }
                    } else { ContentUnavailableView.search(text: query) }
                }
            }
        }
        .navigationTitle("Artists")
        .searchable(text: $query, prompt: "Artist name")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Artist", systemImage: "plus") { adding = true }
            }
        }
        .sheet(isPresented: $adding) {
            CatalogFormSheet(client: client, form: CatalogForm(
                title: "New Artist", path: "artists", fields: [
                    CatalogField(id: "name", label: "Name"),
                    CatalogField(id: "slug", label: "Custom address (optional)", kind: .address)
                ], slugPrefix: "/artists/", actionTitle: "Create"
            )) { result in
                revision += 1
                created = CatalogRecord(location: result.location)
            }
        }
        .navigationDestination(item: $created) {
            NativeArtistDetailView(client: client, player: player, id: $0.id)
        }
    }
}

struct NativeArtistDetailView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var revision = 0
    @State private var form: CatalogForm?
    @State private var preview: CatalogPreviewSource?
    @State private var createdRelease: CatalogRecord?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("artist/\(id)") as CatalogArtistDetail }) { data in
            List {
                profile(data.artist)
                Section("Releases") {
                    if data.releases.isEmpty {
                        CatalogActionRow(title: "No releases yet", subtitle: "Add a single, EP or album", symbol: "square.stack")
                    }
                    ForEach(data.releases) { release in
                        NavigationLink {
                            NativeReleaseDetailView(client: client, player: player, id: release.id)
                        } label: {
                            CatalogReleaseRow(client: client, release: release,
                                              subtitle: release.summary + (release.published == true ? " · Published" : " · Draft"))
                        }
                    }
                    Button("Add Release", systemImage: "plus") {
                        form = createReleaseForm(artists: [data.artist], preselected: data.artist.id)
                    }
                }
                CatalogArtistDemoRows(client: client, player: player, demos: data.demos) { revision += 1 }
                coowners(data)
                Section("Links") {
                    CatalogExternalLinks(links: data.artist.links ?? [])
                    Button("Edit Links") { editLinks(data.artist) }
                }
                if let slug = data.artist.slug {
                    Section {
                        Button { preview = .artist(slug) } label: {
                            CatalogActionRow(title: "Preview Public Profile", subtitle: "/artists/\(slug)", symbol: "globe")
                        }
                    } header: {
                        Text("Public Profile")
                    } footer: {
                        Text("The artist profile is public as soon as it is created. Demos are shared separately.")
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { artistOptions(data.artist) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Artist")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form, player: player) { result in
                revision += 1
                if form.path == "releases" { createdRelease = CatalogRecord(location: result.location) }
            }
        }
        .sheet(item: $preview) { source in CatalogPreviewSheet(client: client, player: player, source: source) }
        .navigationDestination(item: $createdRelease) {
            NativeReleaseDetailView(client: client, player: player, id: $0.id)
        }
    }

    private func profile(_ artist: CatalogArtist) -> some View {
        Section {
            CatalogIdentityLayout {
                Button {
                    editImage(artist)
                } label: {
                    CatalogArtwork(client: client, path: artist.image ? "artist-image/\(id)" : nil, size: 80)
                        .id(revision)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "pencil.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor).font(.title3)
                        }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(artist.image ? "Change artist image" : "Add artist image")
                VStack(alignment: .leading, spacing: 6) {
                    Text(artist.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Button("Edit Profile", systemImage: "pencil") { editProfile(artist) }
                        .buttonStyle(.bordered)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func artistOptions(_ artist: CatalogArtist) -> some View {
        Menu {
            Button("Edit Profile", systemImage: "pencil") { editProfile(artist) }
            Button("Change Image", systemImage: "photo") { editImage(artist) }
            Button("Edit Links", systemImage: "link") { editLinks(artist) }
            if let slug = artist.slug {
                Button("Preview Public Profile", systemImage: "eye") { preview = .artist(slug) }
                ShareLink(item: client.installation.origin.appending(path: "artists").appending(component: slug)) {
                    Label("Share Artist Profile", systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            Label("Artist Options", systemImage: "ellipsis")
        }
    }

    private func editProfile(_ artist: CatalogArtist) {
        form = CatalogForm(title: "Artist Profile", path: "artist/\(id)", fields: [
            CatalogField(id: "name", label: "Name", value: artist.name),
            CatalogField(id: "bio", label: "Biography", kind: .longText, value: artist.bio ?? "")
        ], values: ["intent": "edit-artist"], preview: artist.slug.map(CatalogPreviewSource.artist))
    }

    private func editImage(_ artist: CatalogArtist) {
        form = CatalogForm(title: "Artist Image", path: "artist/\(id)", values: ["intent": "artist-image"],
                           attachment: .init(field: "image", label: "Choose Image", types: [.png, .jpeg, .webP]),
                           preview: artist.slug.map(CatalogPreviewSource.artist))
    }

    private func editLinks(_ artist: CatalogArtist) {
        form = CatalogForm(title: "Artist Links", path: "artist/\(id)", values: ["intent": "artist-links"],
                           links: artist.links ?? [], preview: artist.slug.map(CatalogPreviewSource.artist))
    }

    private func coowners(_ data: CatalogArtistDetail) -> some View {
        Section("Co-owners") {
            LabeledContent(data.manager, value: "Membership manager")
            ForEach(data.members) { member in
                if data.membershipManager {
                    HStack {
                        Text(member.name)
                        Spacer()
                        CatalogMutationButton(client: client, label: "Remove", path: "artist/\(id)",
                                              fields: ["intent": "remove-member", "member": member.id],
                                              explanation: "\(member.name) will lose access. Their uploads and feedback stay with the artist.",
                                              destructive: true) { _ in revision += 1 }
                        .accessibilityLabel("Remove \(member.name) as co-owner")
                        .buttonStyle(.borderless)
                    }
                } else {
                    Text(member.name)
                }
            }
            if data.membershipManager {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ForEach(data.invitations.filter { (catalogDate($0.expires) ?? .distantFuture) > context.date }) { invitation in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(invitation.label)
                            Text("Pending · Expires \(catalogDateLabel(invitation.expires))")
                                .font(.subheadline).foregroundStyle(.secondary)
                            CatalogInvitationActions(client: client, url: invitation.url, artistID: id,
                                                     invitationID: invitation.id) { revision += 1 }
                        }
                    }
                }
                Button("Invite Co-owner", systemImage: "person.badge.plus") {
                    form = CatalogForm(title: "Invite Co-owner", path: "artist/\(id)", fields: [
                        CatalogField(id: "label", label: "Label (optional)")
                    ], values: ["intent": "create-invitation"],
                       notice: "Co-owners share all existing and future content, including upload, edit, publish and delete rights and access to feedback, statistics and download email addresses. The single-use link expires after seven days. Share it directly. Wavecase does not email it.", actionTitle: "Create")
                }
            } else {
                CatalogMutationButton(client: client, label: "Leave Artist", path: "artist/\(id)", fields: ["intent": "leave-artist"],
                                      explanation: "Your private access will end. Your uploads and feedback stay with the artist.", destructive: true) { _ in
                    let revokedScopes = Set(data.demos.tracks.map(\.id) + data.releases.flatMap {
                        ["release:\($0.id)", "preview-release:\($0.id)"]
                    })
                    if [player.item, player.loadingItem].compactMap({ $0 }).contains(where: { revokedScopes.contains($0.scopeID) }) {
                        player.stop()
                    }
                    dismiss()
                }
            }
        }
    }
}

private struct CatalogInvitationActions: View {
    let client: NativeClient
    let url: URL
    let artistID: String
    let invitationID: String
    let changed: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { actions }
            VStack(alignment: .leading) { actions }
        }
        .buttonStyle(.borderless)
    }

    private var actions: some View {
        Group {
            CatalogCopyURLButton(url: url)
            ShareLink(item: url)
            CatalogMutationButton(client: client, label: "Revoke", path: "artist/\(artistID)",
                                  fields: ["intent": "revoke-invitation", "invitation": invitationID],
                                  destructive: true) { _ in
                changed()
                AccessibilityNotification.Announcement("Invitation revoked.").post()
            }
            .accessibilityHint("The link will stop working immediately")
        }
    }
}

private struct CatalogArtistDemoRows: View {
    let client: NativeClient
    let player: WavecasePlayback
    let demos: DemoListing
    let refresh: () -> Void
    private var order: DemoListOrder
    @State private var search = ""
    @State private var error: String?

    init(client: NativeClient, player: WavecasePlayback, demos: DemoListing, refresh: @escaping () -> Void) {
        self.client = client
        self.player = player
        self.demos = demos
        self.refresh = refresh
        order = DemoListOrder(installation: client.installation)
    }

    var body: some View {
        Section {
            if !demos.tracks.isEmpty { TextField("Find demos", text: $search) }
            let matches = order.rows(demos.tracks, query: search)
            if matches.isEmpty {
                Text(search.isEmpty ? "No demos for this artist" : "No matching demos").foregroundStyle(.secondary)
            }
            ForEach(matches) { demo in
                DemoRow(client: client, player: player, demo: demo,
                        playable: demos.playable.first { $0.trackId == demo.id },
                        favorite: { await favorite(demo) }) { identity in
                    NavigationLink {
                        NativeDemoView(client: client, player: player, id: demo.id, share: nil)
                    } label: { identity }
                }
            }
        } header: {
            HStack {
                Text("Work in Progress")
                Spacer()
                if !demos.tracks.isEmpty { DemoSortMenu(order: order) }
            }
        }
        .alert("Couldn’t update the demo", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func favorite(_ demo: DemoListRow) async {
        do {
            let response: CatalogActionResult = try await client.post("demos", fields: [
                "intent": "favorite", "trackId": demo.id, "favorite": demo.favorite ? "0" : "1"
            ])
            if let failure = response.error { error = failure } else { refresh() }
        } catch { self.error = error.localizedDescription }
    }
}

struct CatalogExternalLinks: View {
    let links: [CatalogLink]
    var onOpen: ((Int) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        ForEach(links.indices, id: \.self) { index in
            let link = links[index]
            if ["http", "https"].contains(link.url.scheme?.lowercased() ?? "") {
                Button {
                    onOpen?(index)
                    openURL(link.url)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(link.label)
                            if let host = link.url.host(), host.localizedCaseInsensitiveCompare(link.label) != .orderedSame {
                                Text(host).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } icon: { Image(systemName: link.symbol) }
                }
                .accessibilityHint("Opens an external website")
            }
        }
    }
}
