import SwiftUI
import UniformTypeIdentifiers

struct NativeDemosView: View {
    let client: NativeClient
    let player: WavecasePlayback
    @Binding var requestedDemo: String?
    @State private var listing: DemoListing?
    @State private var query = ""
    @State private var failure: String?
    @State private var creating = false
    @State private var selection: String?
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var openDemoRequest = 0
    private var order: DemoListOrder

    init(client: NativeClient, player: WavecasePlayback, requestedDemo: Binding<String?>) {
        self.client = client
        self.player = player
        _requestedDemo = requestedDemo
        order = DemoListOrder(installation: client.installation)
    }

    private var rows: [DemoListRow] { order.rows(listing?.tracks ?? [], query: query) }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            Group {
                if listing == nil && failure == nil {
                    ProgressView("Loading demos…")
                } else {
                    List(selection: $selection) {
                        if let failure {
                            ContentUnavailableView {
                                Label("Couldn’t load demos", systemImage: "exclamationmark.circle")
                            } description: {
                                Text(failure)
                            } actions: {
                                Button("Retry") { Task { await load() } }
                            }
                        } else if rows.isEmpty {
                            if query.isEmpty {
                                ContentUnavailableView("No demos yet", systemImage: "waveform",
                                                       description: Text("Add a demo to start working on your music."))
                            } else {
                                ContentUnavailableView.search(text: query)
                            }
                        }
                        ForEach(rows) { demo in
                            let playable = listing?.playable.first { $0.trackId == demo.id }
                            DemoRow(client: client, player: player, demo: demo, playable: playable,
                                    favorite: { await setFavorite(demo) }) { identity in
                                NavigationLink(value: demo.id) { identity }
                                    .tag(demo.id)
                                    .accessibilityIdentifier("demo-open-\(demo.id)")
                            }
                        }
                    }
                    .refreshable { await load() }
                    .searchable(text: $query, prompt: "Search demos")
                }
            }
            .navigationTitle("Demos")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    DemoSortMenu(order: order)
                    Button("Add demo", systemImage: "plus") { creating = true }
                }
            }
        } detail: {
            if let selection {
                NativeDemoView(client: client, player: player, id: selection, share: nil)
                    .id("\(selection):\(openDemoRequest)")
            } else {
                ContentUnavailableView("Select a demo", systemImage: "waveform")
            }
        }
        .task { await load() }
        .onChange(of: requestedDemo, initial: true) { _, id in
            guard let id else { return }
            selection = id
            compactColumn = .detail
            openDemoRequest += 1
            requestedDemo = nil
        }
        .sheet(isPresented: $creating) {
            DemoEditForm(client: client, kind: .create(listing?.artists ?? [])) { location in
                Task {
                    await load()
                    selection = location?.split(separator: "/").last.map(String.init)
                }
            }
        }
    }

    private func load() async {
        do {
            let response: DemoListing = try await client.get("demos")
            listing = response
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    private func setFavorite(_ demo: DemoListRow) async {
        do {
            let _: NativeResult = try await client.post("demos", fields: [
                "intent": "favorite", "trackId": demo.id, "favorite": demo.favorite ? "0" : "1"
            ])
            await load()
        } catch { failure = error.localizedDescription }
    }
}

struct DemoEditForm: View {
    enum Kind {
        case create([DemoArtistChoice]), edit(DemoPage), upload(DemoPage)
        case version(DemoPage, DemoPage.Version), replace(DemoPage, DemoPage.Version)
        case cover(DemoPage)

        var title: String {
            switch self {
            case .create: "New Demo"
            case .edit: "Edit Demo"
            case .upload: "New Version"
            case .version: "Edit Version"
            case .replace: "Replace Audio"
            case .cover: "Demo Cover"
            }
        }
    }

    private struct Draft: Equatable {
        var title = ""
        var artist = ""
        var artistID = ""
        var description = ""
        var status = "early idea"
        var allowed = false

        init(kind: Kind) {
            switch kind {
            case let .edit(page):
                title = page.track.title
                artist = page.track.artist
                artistID = page.track.artistId ?? ""
                description = page.track.description
            case let .upload(page):
                status = page.versions.first?.status ?? status
            case let .version(_, version):
                title = version.name
                description = version.description
                status = version.status
                allowed = version.download ?? false
            default:
                break
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    let client: NativeClient
    let kind: Kind
    let onSave: (String?) -> Void
    @State private var original: Draft
    @State private var draft: Draft
    @State private var file: URL?
    @State private var importedPhoto: NativeImportedPhoto?
    @State private var preparingPhoto = false
    @State private var pickFile = false
    @State private var busy = false
    @State private var dismissPrompt = false
    @State private var destructive = false
    @State private var confirmMove = false
    @State private var exactName = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var uploadProgress: NativeTransferProgress?

    init(client: NativeClient, kind: Kind, onSave: @escaping (String?) -> Void) {
        self.client = client
        self.kind = kind
        self.onSave = onSave
        let startingDraft = Draft(kind: kind)
        _original = State(initialValue: startingDraft)
        _draft = State(initialValue: startingDraft)
    }

    private var dirty: Bool { draft != original || file != nil }

    var body: some View {
        NavigationStack {
            Form {
                editorFields
                if let deletion {
                    Button(deletion.label, role: .destructive) { destructive = true }
                }
                if let error { Text(error).foregroundStyle(.red) }
                if busy && uploadProgress == nil { ProgressView("Saving…") }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let uploadProgress {
                    NativeTransferProgressView(progress: uploadProgress, transfer: .audioUpload)
                }
            }
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if dirty { dismissPrompt = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(kind.title == "New Demo" ? "Create" : "Save") { submit() }
                        .disabled(busy || !canSave)
                }
            }
            .interactiveDismissDisabled(busy || dirty)
            .fileImporter(isPresented: $pickFile, allowedContentTypes: acceptedFiles) { result in
                switch result {
                case let .success(url):
                    file = url
                    importedPhoto = nil
                    error = nil
                    switch kind {
                    case .create, .upload:
                        if draft.title.isEmpty {
                            draft.title = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
                        }
                    default: break
                    }
                case let .failure(failure): error = failure.localizedDescription
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $dismissPrompt, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { task?.cancel(); dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("Change artist access?", isPresented: $confirmMove, titleVisibility: .visible) {
                Button("Move Demo") { submit(confirmed: true) }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("All versions, discussions, links and statistics move with the demo. Access follows the new artist. Existing listener links keep working.")
            }
            .alert(deletion?.label ?? "Delete", isPresented: $destructive) {
                if deletion?.name != nil { TextField("Type the exact name", text: $exactName) }
                Button(deletion?.label ?? "Delete", role: .destructive) { remove() }
                Button("Cancel", role: .cancel) { exactName = "" }
            } message: {
                if let deletion { Text(deletion.message) }
            }
        }
    }

    @ViewBuilder private var editorFields: some View {
        switch kind {
        case let .create(artists):
            fileSection(type: "First audio file (optional)")
            TextField("Title", text: $draft.title)
            artistFields(artists)
            statusPicker
        case let .edit(page):
            TextField("Title", text: $draft.title)
            artistFields(page.artists)
            TextField("Description", text: $draft.description, axis: .vertical).lineLimit(4...9)
        case .upload:
            fileSection(type: "Audio file")
            TextField("Version name", text: $draft.title)
            TextField("Description", text: $draft.description, axis: .vertical).lineLimit(3...8)
            statusPicker
            Toggle("Allow downloads", isOn: $draft.allowed)
        case let .version(_, version):
            TextField("Name", text: $draft.title)
            TextField("Description", text: $draft.description, axis: .vertical).lineLimit(3...8)
            statusPicker
            Toggle("Allow downloads", isOn: $draft.allowed)
            if let filename = version.filename { LabeledContent("Original file", value: filename) }
        case .replace:
            fileSection(type: "Audio file")
            Section {
                Text("Replacement keeps the version and feedback. If this version has comments, the replacement must have the same decoded duration.")
                    .foregroundStyle(.secondary)
            }
        case let .cover(page):
            coverFields(page)
        }
    }

    @ViewBuilder private func coverFields(_ page: DemoPage) -> some View {
        Section {
            NativeArtwork(client: client, path: page.track.cover ? "artwork/\(page.track.id)" : nil, query: page.coverQuery)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 18))
                .frame(maxWidth: 180)
                .frame(maxWidth: .infinity)
        }
        Section {
            Button("Choose Image File", systemImage: "folder") { pickFile = true }
                .disabled(preparingPhoto)
            NativePhotoImport(loading: $preparingPhoto, onSelect: { photo in
                importedPhoto = photo
                file = photo.url
                error = nil
            }, onError: { error = $0.localizedDescription })
            if let file { LabeledContent("Selected image", value: file.lastPathComponent) }
        }
        .disabled(busy)
    }

    private var acceptedFiles: [UTType] {
        if case .cover = kind { return [.png, .jpeg, .webP] }
        return [.audio, .movie, .data]
    }

    private var canSave: Bool {
        guard !preparingPhoto else { return false }
        return switch kind {
        case .edit, .version, .create: !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .upload, .replace, .cover: file != nil
        }
    }

    private var statusPicker: some View {
        Picker("Status", selection: $draft.status) {
            ForEach(["early idea", "work in progress", "to finish", "finished"], id: \.self) { Text($0.capitalized).tag($0) }
        }
    }

    private func fileSection(type: String) -> some View {
        Button {
            pickFile = true
        } label: {
            Label(file?.lastPathComponent ?? type, systemImage: "folder")
        }
    }

    private func artistFields(_ artists: [DemoArtistChoice]) -> some View {
        Group {
            Picker("Artist profile", selection: $draft.artistID) {
                Text("Personal demo").tag("")
                ForEach(artists) { Text($0.name).tag($0.id) }
            }
            if draft.artistID.isEmpty { TextField("Artist name (optional)", text: $draft.artist) }
        }
    }

    private var deletion: (label: String, message: String, name: String?)? {
        switch kind {
        case let .edit(page):
            ("Delete Demo", "Permanently delete all versions, audio, artwork, links, feedback and activity. Type “\(page.track.title)” to continue.", page.track.title)
        case let .version(_, version):
            ("Delete Version", "Permanently delete this version’s files, feedback and activity. Type “\(version.name)” to continue.", version.name)
        case .replace:
            ("Remove Audio", "Remove current audio and cached downloads. Version metadata, feedback, links and activity remain.", nil)
        case let .cover(page) where page.track.cover:
            ("Remove Cover", "Remove the artwork used by every version of this demo.", nil)
        default: nil
        }
    }

    private func remove() {
        guard deletion?.name == nil || deletion?.name == exactName else {
            error = "Enter the exact name to confirm."
            return
        }
        switch kind {
        case let .edit(page): send("demo/\(page.track.id)", ["intent": "delete-track", "confirmation": exactName])
        case let .version(page, version):
            send("demo/\(page.track.id)", ["intent": "delete-version", "version": version.id, "confirmation": exactName])
        case let .replace(page, version):
            send("demo/\(page.track.id)", ["intent": "remove", "version": version.id])
        case let .cover(page): send("demo/\(page.track.id)", ["intent": "remove-cover"])
        default: break
        }
    }

    private func submit(confirmed: Bool = false) {
        let audio = file.map { NativeUpload(field: "audio", url: $0) }
        switch kind {
        case .create:
            send("demos", ["title": draft.title, "artist": draft.artist, "artistId": draft.artistID, "status": draft.status], file: audio)
        case let .edit(page):
            if !confirmed && (page.track.artistId ?? "") != draft.artistID {
                confirmMove = true
                return
            }
            send("demo/\(page.track.id)", ["intent": "metadata", "title": draft.title, "artist": draft.artist, "artistId": draft.artistID,
                  "description": draft.description, "confirmArtistMove": confirmed ? "yes" : ""])
        case let .upload(page):
            send("demo/\(page.track.id)", versionFields.merging(["intent": "upload-version"]) { _, rhs in rhs }, file: audio)
        case let .version(page, version):
            send("demo/\(page.track.id)", versionFields.merging(["intent": "version", "version": version.id]) { _, rhs in rhs })
        case let .replace(page, version):
            send("demo/\(page.track.id)", ["intent": "replace", "version": version.id], file: audio)
        case let .cover(page):
            send("demo/\(page.track.id)", ["intent": "cover"], file: file.map { NativeUpload(field: "cover", url: $0) })
        }
    }

    private var versionFields: [String: String] {
        ["name": draft.title, "description": draft.description, "status": draft.status, "download": draft.allowed ? "on" : ""]
    }

    private func send(_ path: String, _ fields: [String: String], file: NativeUpload? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        let photo = importedPhoto
        let onProgress: NativeTransferProgress.Handler?
        if file?.field == "audio" {
            uploadProgress = .preparing
            onProgress = { uploadProgress = $0 }
        } else {
            onProgress = nil
        }
        task = Task {
            defer { busy = false; uploadProgress = nil; task = nil }
            defer { withExtendedLifetime(photo) {} }
            do {
                let result: NativeResult = try await client.post(path, fields: fields, file: file, onProgress: onProgress)
                guard !Task.isCancelled else { return }
                onSave(result.location)
                dismiss()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
