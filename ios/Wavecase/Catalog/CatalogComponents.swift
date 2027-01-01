import SwiftUI
import UniformTypeIdentifiers

struct CatalogLoad<Value, Content: View>: View {
    private struct Failure {
        let title: String
        let symbol: String
        let message: String

        init(_ error: Error) {
            message = error.localizedDescription
            if let connection = error as? ConnectionError, case .http(let code, _) = connection {
                switch code {
                case 401: (title, symbol) = ("Sign-In Required", "person.crop.circle.badge.exclamationmark")
                case 403: (title, symbol) = ("Access Unavailable", "lock")
                case 404: (title, symbol) = ("Content Unavailable", "exclamationmark.circle")
                default: (title, symbol) = ("Couldn’t Load Content", "exclamationmark.triangle")
                }
            } else {
                (title, symbol) = ("Couldn’t Load Content", "exclamationmark.triangle")
            }
        }
    }

    let revision: Int
    let load: () async throws -> Value
    let content: (Value) -> Content
    @State private var value: Value?
    @State private var failure: Failure?
    @State private var loadID = UUID()

    init(revision: Int = 0, load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.revision = revision
        self.load = load
        self.content = content
    }

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let failure {
                ContentUnavailableView {
                    Label(failure.title, systemImage: failure.symbol)
                } description: {
                    Text(failure.message)
                } actions: {
                    Button("Try Again") { Task { await refresh() } }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: revision) { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        let currentID = UUID()
        loadID = currentID
        do {
            let loaded = try await load()
            try Task.checkCancellation()
            guard loadID == currentID else { return }
            value = loaded
            failure = nil
        } catch {
            guard !Task.isCancelled, loadID == currentID else { return }
            value = nil
            failure = Failure(error)
        }
    }
}

struct CatalogArtwork: View {
    let client: NativeClient
    let path: String?
    var size: CGFloat = 48

    var body: some View {
        NativeArtwork(client: client, path: path)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

struct NativeTransferProgressView: View {
    enum Transfer {
        case audioUpload, zipDownload
    }

    let progress: NativeTransferProgress
    let transfer: Transfer

    var body: some View {
        Group {
            switch progress {
            case .preparing:
                ProgressView(transfer == .audioUpload ? "Preparing audio…" : "Preparing ZIP…")
            case let .transferring(bytes, total):
                let title = transfer == .audioUpload ? "Uploading audio…" : "Receiving ZIP…"
                let transferred = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                if let total, total > 0 {
                    ProgressView(value: Double(min(bytes, total)), total: Double(total)) {
                        Text(title)
                    } currentValueLabel: {
                        Text("\(transferred) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    }
                    .progressViewStyle(.linear)
                    .tint(Color.secondary)
                } else {
                    let detail = transfer == .audioUpload ? "\(transferred) sent" : "\(transferred) received"
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(title).accessibilityValue(detail)
                        Text(detail).font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
            case .finishing:
                ProgressView(transfer == .audioUpload ? "Waiting for Wavecase…" : "Finishing download…")
            }
        }
        .accessibilityIdentifier(transfer == .audioUpload ? "audio-upload-progress" : "zip-download-progress")
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.bar)
    }
}

struct CatalogCopyURLButton: View {
    let url: URL

    var body: some View {
        Button("Copy Link", systemImage: "doc.on.doc") {
            UIPasteboard.general.url = url
            AccessibilityNotification.Announcement("Link copied.").post()
        }
    }
}

struct CatalogIdentityLayout<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        layout(content)
    }
}

struct CatalogField: Identifiable {
    enum Kind {
        case text, longText, number, email, address, toggle, calendarDate
        case choices([Choice])
    }

    struct Choice: Identifiable {
        let id: String
        let label: String
    }

    let id: String
    let label: String
    var kind: Kind = .text
    var value = ""
    var detail = false
}

struct CatalogForm: Identifiable {
    struct Attachment {
        let field: String
        let label: String
        let types: [UTType]
    }

    let id = UUID()
    let title: String
    let path: String
    var fields: [CatalogField] = []
    var values: [String: String] = [:]
    var attachment: Attachment?
    var links: [CatalogLink]?
    var linksDisclosure: String?
    var notice: String?
    var slugPrefix: String?
    var artistSlugs: [String: String] = [:]
    var preview: CatalogPreviewSource?
    var actionTitle = "Save"
}

enum CatalogPreviewSource: Hashable, Identifiable {
    case artist(String)
    case release(artist: String, slug: String)

    var id: Self { self }
}

struct CatalogPreviewSheet: View {
    let client: NativeClient
    let player: WavecasePlayback
    let source: CatalogPreviewSource
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch source {
                case .artist(let slug):
                    NativePublicArtistView(client: client, player: player, artist: slug, preview: true)
                case .release(let artist, let slug):
                    NativePublicReleaseView(client: client, player: player, artist: artist, release: slug, preview: true)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isPreviewAudio(player.loadingItem ?? player.item) {
                WavecaseMiniPlayer(player: player) { nowPlaying = true }
                    .background(.bar)
            }
        }
        .sheet(isPresented: $nowPlaying) { WavecaseNowPlaying(player: player, client: client) }
        .onAppear {
            if !isPreviewAudio(player.loadingItem ?? player.item) {
                player.cancelPreparation()
                player.pause()
            }
        }
        .onDisappear {
            if isPreviewAudio(player.loadingItem) || isPreviewAudio(player.item) { player.stop() }
        }
    }

    @State private var nowPlaying = false

    private func isPreviewAudio(_ item: WavecaseAudioItem?) -> Bool {
        item?.installation == client.installation.origin &&
            item?.scopeID.hasPrefix("preview-release:") == true
    }
}

struct CatalogFormSheet: View {
    private struct EditableLink: Identifiable, Equatable {
        let id = UUID()
        var label = ""
        var url = ""
    }

    let client: NativeClient
    let form: CatalogForm
    let player: WavecasePlayback?
    let onSave: (CatalogActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]
    @State private var links: [EditableLink]
    @State private var file: URL?
    @State private var importedPhoto: NativeImportedPhoto?
    @State private var preparingPhoto = false
    @State private var choosingFile = false
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var previewChoice = false
    @State private var previewShowing = false
    @State private var closeAfterPreview = false
    @State private var submission: Task<Void, Never>?
    @State private var error: String?
    @State private var uploadProgress: NativeTransferProgress?

    init(client: NativeClient, form: CatalogForm, player: WavecasePlayback? = nil, onSave: @escaping (CatalogActionResult) -> Void) {
        self.client = client
        self.form = form
        self.player = player
        self.onSave = onSave
        _values = State(initialValue: Self.initialValues(form))
        _links = State(initialValue: Self.initialLinks(form))
    }

    private static func initialValues(_ form: CatalogForm) -> [String: String] {
        form.fields.reduce(into: form.values) { values, field in
            if !field.value.isEmpty { values[field.id] = field.value }
        }
    }

    private static func initialLinks(_ form: CatalogForm) -> [EditableLink] {
        (form.links ?? []).map { EditableLink(label: $0.label, url: $0.url.absoluteString) }
    }

    private var changed: Bool {
        values != Self.initialValues(form) || file != nil || links.map { [$0.label, $0.url] } != Self.initialLinks(form).map { [$0.label, $0.url] }
    }

    private var canSave: Bool { !saving && !preparingPhoto && (form.attachment == nil || file != nil) }

    var body: some View {
        NavigationStack {
            Form {
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
                if let notice = form.notice {
                    Section { Text(notice).foregroundStyle(.secondary) }
                }
                if !form.fields.isEmpty {
                    Section {
                        ForEach(form.fields.filter { !$0.detail }) { field in editor(field) }
                        if let prefix = form.slugPrefix ?? values["artist"].flatMap({ form.artistSlugs[$0] }).map({ "/artists/\($0)/" }) {
                            LabeledContent("Public address", value: prefix + (values["slug"].flatMap { $0.isEmpty ? nil : $0 } ?? catalogSlug(values["name"] ?? "")))
                        }
                    }
                }
                if form.fields.contains(where: \.detail) {
                    Section {
                        DisclosureGroup("Credits and Identifiers") {
                            ForEach(form.fields.filter(\.detail)) { field in editor(field) }
                        }
                    }
                }
                if form.links != nil {
                    Section {
                        if let disclosure = form.linksDisclosure {
                            DisclosureGroup(disclosure) { linkEditors }
                        } else {
                            linkEditors
                        }
                    }
                }
                if let attachment = form.attachment {
                    Section {
                        Button(attachment.label, systemImage: "folder") { choosingFile = true }
                            .disabled(preparingPhoto)
                        if attachment.field != "audio" {
                            NativePhotoImport(loading: $preparingPhoto, onSelect: { photo in
                                importedPhoto = photo
                                file = photo.url
                            }, onError: { showError($0.localizedDescription) })
                        }
                        if let file { Text(file.lastPathComponent).foregroundStyle(.secondary) }
                    }
                }
                if saving && uploadProgress == nil { Section { ProgressView("Saving…") } }
                else if !saving && changed && !closeAfterPreview {
                    Section { Text("Unsaved changes").font(.footnote).foregroundStyle(.secondary) }
                }
                if player != nil && form.preview != nil {
                    Section {
                        Button("Preview", systemImage: "eye") {
                            if changed { previewChoice = true } else { previewShowing = true }
                        }
                    }
                }
            }
            .disabled(saving)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let uploadProgress {
                    NativeTransferProgressView(progress: uploadProgress, transfer: .audioUpload)
                }
            }
            .navigationTitle(form.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(saving ? "Stop" : "Cancel") {
                        if let submission { submission.cancel() }
                        else if changed { confirmDiscard = true }
                        else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(form.actionTitle) { submit(previewAfterSave: false) }
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("Preview this item?", isPresented: $previewChoice, titleVisibility: .visible) {
                Button("Save and Preview") { submit(previewAfterSave: true) }.disabled(!canSave)
                Button("Preview Saved Version") { previewShowing = true }
                Button("Cancel", role: .cancel) {}
            } message: { Text("You have unsaved changes.") }
            .sheet(isPresented: $previewShowing, onDismiss: {
                if closeAfterPreview { dismiss() }
            }) {
                if let player, let source = form.preview { CatalogPreviewSheet(client: client, player: player, source: source) }
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: form.attachment?.types ?? [.item]) { result in
                do {
                    file = try result.get()
                    importedPhoto = nil
                } catch { showError(error.localizedDescription) }
            }
        }
        .interactiveDismissDisabled(changed || saving)
    }

    @ViewBuilder private var linkEditors: some View {
        ForEach($links) { $link in
            let id = link.id
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name", text: $link.label)
                TextField("URL", text: $link.url)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Remove Link", role: .destructive) { links.removeAll { $0.id == id } }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(link.label.isEmpty ? "Remove link" : "Remove \(link.label)")
            }
            .accessibilityElement(children: .contain)
        }
        .onDelete { links.remove(atOffsets: $0) }
        Button("Add Link", systemImage: "plus") { links.append(EditableLink()) }
            .disabled(links.count >= 30)
    }

    @ViewBuilder private func editor(_ field: CatalogField) -> some View {
        let value = Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })
        switch field.kind {
        case .text:
            TextField(field.label, text: value)
        case .longText:
            TextField(field.label, text: value, axis: .vertical).lineLimit(3...7)
        case .number:
            TextField(field.label, text: value).keyboardType(.numberPad)
        case .email:
            TextField(field.label, text: value)
                .textContentType(.emailAddress).keyboardType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .address:
            TextField(field.label, text: value)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        case .toggle:
            Toggle(field.label, isOn: Binding(get: { values[field.id] != nil }, set: {
                values[field.id] = $0 ? "1" : nil
            }))
        case .calendarDate:
            if let date = CatalogCalendarDate.date(value.wrappedValue) {
                DatePicker(field.label, selection: Binding(
                    get: { CatalogCalendarDate.date(value.wrappedValue) ?? date },
                    set: { value.wrappedValue = CatalogCalendarDate.text($0) }
                ), displayedComponents: .date)
                Button("Clear Date") { value.wrappedValue = "" }
            } else {
                Button("Set \(field.label)") { value.wrappedValue = CatalogCalendarDate.text(.now) }
            }
        case .choices(let choices):
            Picker(field.label, selection: value) {
                ForEach(choices) { choice in Text(choice.label).tag(choice.id) }
            }
        }
    }

    private func submit(previewAfterSave: Bool) {
        guard submission == nil else { return }
        submission = Task { await save(previewAfterSave: previewAfterSave) }
    }

    private func save(previewAfterSave: Bool) async {
        saving = true
        error = nil
        defer { saving = false; uploadProgress = nil; submission = nil }
        do {
            var fields = values
            // Clear prior values when a section is explicitly saved.
            for field in form.fields {
                if case .toggle = field.kind { continue }
                fields[field.id] = fields[field.id] ?? ""
            }
            if form.links != nil {
                fields["links"] = links.filter { !$0.label.isEmpty || !$0.url.isEmpty }
                    .map { "\($0.label) | \($0.url)" }.joined(separator: "\n")
            }
            let upload = file.flatMap { url in form.attachment.map { NativeUpload(field: $0.field, url: url) } }
            let photo = importedPhoto
            defer { withExtendedLifetime(photo) {} }
            let onProgress: NativeTransferProgress.Handler?
            if upload?.field == "audio" {
                uploadProgress = .preparing
                onProgress = { uploadProgress = $0 }
            } else {
                onProgress = nil
            }
            let result: CatalogActionResult = try await client.post(form.path, fields: fields, file: upload, onProgress: onProgress)
            if let message = result.error { showError(message); return }
            onSave(result)
            if form.actionTitle == "Save" { AccessibilityNotification.Announcement("Changes saved.").post() }
            if previewAfterSave {
                closeAfterPreview = true
                previewShowing = true
            } else { dismiss() }
        } catch {
            showError(Task.isCancelled ? "Request interrupted. Reopen this editor to verify what was saved." : error.localizedDescription)
        }
    }

    private func showError(_ message: String) {
        error = message
        AccessibilityNotification.Announcement(message).post()
    }
}

struct CatalogMutationButton: View {
    let client: NativeClient
    let label: String
    let path: String
    let fields: [String: String]
    var explanation: String?
    var destructive = false
    var completion: (CatalogActionResult) -> Void = { _ in }
    @State private var confirm = false
    @State private var running = false
    @State private var error: String?

    var body: some View {
        Button(role: destructive ? .destructive : nil) {
            if explanation == nil { Task { await submit() } } else { confirm = true }
        } label: {
            if running { ProgressView() } else { Text(label) }
        }
        .disabled(running)
        .confirmationDialog(label + "?", isPresented: $confirm, titleVisibility: .visible) {
            Button(label, role: destructive ? .destructive : nil) { Task { await submit() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(explanation ?? "") }
        .alert("Couldn’t complete the action", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func submit() async {
        running = true
        defer { running = false }
        do {
            let result: CatalogActionResult = try await client.post(path, fields: fields)
            if let message = result.error { error = message; return }
            completion(result)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CatalogReleaseRow: View {
    let client: NativeClient
    let release: CatalogRelease
    var subtitle: String?

    var body: some View {
        HStack(spacing: 12) {
            CatalogArtwork(client: client, path: release.cover == true ? "release-assets/\(release.id)/cover" : nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(release.title)
                Text(subtitle ?? release.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct CatalogActionRow: View {
    let title: String
    let subtitle: String?
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: symbol) }
    }
}
