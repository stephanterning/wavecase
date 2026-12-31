import SwiftUI

struct NativeDemoView: View {
    private enum Sheet: Identifiable {
        case editor(DemoEditForm.Kind)
        case feedback(DemoPage.Version, NativeFeedback?, ClosedRange<Double>?)
        case download(DemoPage.Version)
        case share(DemoPage.Share?)
        case preview(String)
        case versions

        var id: String {
            switch self {
            case let .editor(kind): kind.title
            case let .feedback(version, reply, _): reply?.id ?? "feedback-\(version.id)"
            case .download: "download"
            case let .share(link): link?.id ?? "share"
            case let .preview(id): "preview-\(id)"
            case .versions: "versions"
            }
        }
    }

    let client: NativeClient
    let player: WavecasePlayback
    let id: String
    let share: String?
    var versionID: String? = nil
    var preview = false
    @Environment(\.dismiss) private var dismiss
    @State private var page: DemoPage?
    @State private var selected = ""
    @State private var comments: [NativeFeedback] = []
    @State private var issue: String?
    @State private var feedbackError: String?
    @State private var sheet: Sheet?
    @State private var deleting: NativeFeedback?
    @State private var sentVisit = false
    @State private var previewNotice = false
    @State private var reuploadNotice = false
    @State private var askingReupload = false
    @State private var reuploadName = ""
    @State private var allFeedbackVersions = false
    @State private var threadFilter: String?
    @State private var loadedFeedbackScope: String?
    @State private var unreadFeedback: Set<String> = []
    @State private var copiedLink: String?
    private var path: String { share.map { "share/\($0)" } ?? "demo/\(id)" }
    private var version: DemoPage.Version? { page?.versions.first { $0.id == selected } }
    private var feedbackScope: String { allFeedbackVersions ? "all" : selected }

    var body: some View {
        Group {
            if let page { content(page) }
            else if let issue {
                ContentUnavailableView {
                    Label("Music unavailable", systemImage: "waveform.slash")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView("Loading demo…")
            }
        }
        .navigationTitle(share == nil ? "Demo" : "Wavecase")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let page, page.owner {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Edit Demo", systemImage: "pencil") { sheet = .editor(.edit(page)) }
                    } label: { Label("Demo options", systemImage: "ellipsis") }
                }
            }
        }
        .task(id: "\(id):\(share ?? ""):\(versionID ?? "")") { await load() }
        .task(id: feedbackScope) { await loadFeedback() }
        .task(id: page?.fingerprint) { await watchChanges() }
        .refreshable { await load(); await loadFeedback() }
        .onChange(of: player.item?.source) { _, _ in
            if let page, let item = player.item,
               let match = page.versions.first(where: { page.item($0, client: client).sameSource(as: item) }) {
                selected = match.id
            }
        }
        .sheet(item: $sheet) { item in
            if let page {
                switch item {
                case let .editor(kind):
                    DemoEditForm(client: client, kind: kind) { _ in
                        Task { await load(deletionMayHaveOccurred: true); await loadFeedback() }
                    }
                case let .feedback(version, reply, range):
                        NativeFeedbackComposer(client: client, player: player, page: page, version: version, reply: reply, range: range) {
                            Task { await loadFeedback() }
                        }
                case let .download(version):
                        NativeDemoDownload(client: client, page: page, version: version)
                case let .share(link):
                    DemoShareEditor(client: client, page: page, link: link) {
                        Task { await load() }
                    }
                case .versions:
                    versionPicker(page.versions)
                case let .preview(share):
                    NavigationStack {
                        NativeDemoView(client: client, player: player, id: page.track.id, share: share, preview: true)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Close") { sheet = nil }
                                }
                            }
                    }
                    .onDisappear {
                        let playing = player.loadingItem ?? player.item
                        if playing?.source.query()?.contains("preview=1") == true, playing?.scopeID == page.track.id {
                            player.stop()
                        }
                    }
                }
            }
        }
        .alert("Preview only", isPresented: $previewNotice) {
            Button("OK", role: .cancel) {}
        } message: { Text("Nothing was sent or saved.") }
        .alert("Request sent", isPresented: $reuploadNotice) {
            Button("OK", role: .cancel) {}
        } message: { Text("The owner can see your reupload request.") }
        .alert("Request reupload", isPresented: $askingReupload) {
            TextField("Name (optional)", text: $reuploadName)
            Button("Send Request") { Task { await requestReupload() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The owner can see the link and the name you provide.") }
        .confirmationDialog("Delete this feedback?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            if let feedback = deleting {
                Button("Delete Feedback", role: .destructive) {
                    deleting = nil
                    Task { await remove(feedback) }
                }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            if let deleting {
                Text("Delete the feedback by \(deleting.name)? \(String((deleting.body ?? "").prefix(100)))\n\nReplies remain in the discussion.")
            }
        }
    }

    private func content(_ page: DemoPage) -> some View {
        List {
            VStack(alignment: .leading, spacing: 16) {
                demoIdentity(page)
                if let version {
                    versionHeader(page, version: version)
                    demoPlayer(page, version: version)
                    Button { sheet = .feedback(version, nil, nil) } label: {
                        Label("Add Feedback", systemImage: "text.bubble")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .accessibilityIdentifier("demo-feedback-action")
                } else {
                    Text(page.owner ? "Upload a version to start listening." : "No version is available through this link.")
                        .foregroundStyle(.secondary)
                    if page.owner {
                        Button("Upload Version", systemImage: "arrow.up") { sheet = .editor(.upload(page)) }
                            .buttonStyle(.bordered)
                    }
                }
                if !page.track.description.isEmpty || version?.description.isEmpty == false {
                    DisclosureGroup("About This Demo") {
                        if !page.track.description.isEmpty { Text(page.track.description) }
                        if let detail = version?.description, !detail.isEmpty { Text(detail) }
                    }
                }
                if !page.owner, !page.versions.isEmpty, !page.versions.contains(where: \.ready) {
                    Button("Request Reupload", systemImage: "arrow.up.document") {
                        if page.preview { previewNotice = true }
                        else {
                            reuploadName = ConsumerIdentity.name(for: client)
                            askingReupload = true
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(.init(top: 0, leading: 4, bottom: 4, trailing: 4))
            if version != nil { feedback(page) }
            if page.owner { management(page) }
            if let issue { Section { Text(issue).foregroundStyle(.red) } }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 8, for: .scrollContent)
    }

    private func demoPlayer(_ page: DemoPage, version: DemoPage.Version) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if version.ready {
                let represented = page.item(version, client: client)
                if let duration = version.duration, let peaks = version.peaks, !peaks.isEmpty {
                    NativeWaveform(peaks: peaks, duration: duration,
                                   position: player.item?.sameSource(as: represented) == true ? player.displayedPosition : 0) { position in
                        if player.item?.sameSource(as: represented) == true && player.isPlaying {
                            player.seek(to: position)
                        } else {
                            player.play(represented, at: position)
                        }
                    } adjust: { position in
                        player.switchVersion(to: represented, at: position)
                    } comment: { range in
                        sheet = .feedback(version, nil, range)
                    }
                }
                WavecasePlayerControls(player: player, representedItem: represented,
                                       layout: .demo(download: version.canDownload ? { sheet = .download(version) } : nil))
            } else {
                Label(version.state == "processing" ? "Preparing audio" : "Audio unavailable",
                      systemImage: version.state == "processing" ? "clock" : "waveform.slash")
                    .font(.headline)
                if version.state == "missing" {
                    Text("The audio for this version is currently unavailable. Please check back later.")
                        .foregroundStyle(.secondary)
                }
            }
            if let reason = version.error { Text(reason).foregroundStyle(.secondary) }
            if version.processing == true {
                Label("Replacement processing", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo-player")
    }

    private func demoIdentity(_ page: DemoPage) -> some View {
        CatalogIdentityLayout {
            if !page.owner { artwork(page) }
            VStack(alignment: .leading, spacing: 4) {
                Text(page.track.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("demo-title")
                if page.owner, let artist = page.track.artistId {
                    NavigationLink {
                        NativeArtistDetailView(client: client, player: player, id: artist)
                    } label: { Text(page.track.artist).foregroundStyle(Color.accentColor) }
                    .buttonStyle(.borderless)
                } else if !page.owner, let url = page.artistUrl, url.hasPrefix("/artists/"),
                          let slug = url.split(separator: "/").last {
                    NavigationLink {
                        NativePublicArtistView(client: client, player: player, artist: String(slug))
                    } label: { Text(page.track.artist).foregroundStyle(Color.accentColor) }
                    .buttonStyle(.borderless)
                } else if !page.track.artist.isEmpty {
                    Text(page.track.artist).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if page.owner {
                Button { sheet = .editor(.cover(page)) } label: { artwork(page) }
                    .accessibilityLabel(page.track.cover ? "Edit Demo Cover" : "Add Demo Cover")
                    .buttonStyle(.borderless)
            }
        }
    }

    private func artwork(_ page: DemoPage) -> some View {
        NativeArtwork(client: client, path: page.track.cover ? "artwork/\(page.track.id)" : nil, query: page.coverQuery)
            .frame(width: 60, height: 60)
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    private func versionHeader(_ page: DemoPage, version: DemoPage.Version) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if page.versions.count > 1 {
                    Button { sheet = .versions } label: {
                        HStack(spacing: 8) {
                            Text(version.name)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("demo-version")
                    .accessibilityLabel("Version")
                    .accessibilityValue(version.name)
                } else {
                    Text(version.name)
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("demo-version")
                        .accessibilityLabel("Version, \(version.name)")
                }
                if page.owner {
                    versionAction("Upload Version", symbol: "arrow.up") { sheet = .editor(.upload(page)) }
                    versionAction("Edit Version", symbol: "pencil") { sheet = .editor(.version(page, version)) }
                }
            }
            if let uploaded = version.uploadedAt.flatMap(wavecaseDate) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        versionStatus(version.status).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 12)
                        uploadDate(uploaded).fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        versionStatus(version.status)
                        uploadDate(uploaded)
                    }
                }
            } else {
                versionStatus(version.status)
            }
        }
    }

    private func versionStatus(_ status: String) -> some View {
        let tint: Color = switch status {
        case "work in progress": .blue
        case "to finish": .orange
        case "finished": .green
        default: .secondary
        }
        return Text(status.prefix(1).uppercased() + status.dropFirst())
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.13), in: .capsule)
            .accessibilityIdentifier("demo-version-status")
    }

    private func uploadDate(_ date: Date) -> some View {
        Text(date, format: .dateTime.year().month(.abbreviated).day())
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func versionAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }

    private func versionPicker(_ versions: [DemoPage.Version]) -> some View {
        NavigationStack {
            List(versions) { version in
                let availability = version.ready ? nil : (version.state == "processing" ? "Preparing audio" : "Audio unavailable")
                Button {
                    sheet = nil
                    choose(version.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(version.name)
                            if let availability {
                                Text(availability)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if version.id == selected {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityLabel(version.name)
                .accessibilityValue(availability ?? "")
                .accessibilityAddTraits(version.id == selected ? .isSelected : [])
            }
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func feedback(_ page: DemoPage) -> some View {
        Section {
            if page.owner && (page.versions.count > 1 || !page.links.isEmpty) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { feedbackFilters(page) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { feedbackFilters(page) }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: 0, leading: 4, bottom: 8, trailing: 4))
            }
            if let feedbackError { Text(feedbackError).foregroundStyle(.red) }
            let items = loadedFeedbackScope == feedbackScope ? comments.filter {
                guard let threadFilter else { return true }
                return threadFilter == ($0.linkId ?? "internal")
            } : []
            if loadedFeedbackScope != feedbackScope && feedbackError == nil { ProgressView("Loading feedback…") }
            else if items.isEmpty && feedbackError == nil { Text("No feedback yet.").foregroundStyle(.secondary) }
            ForEach(items.filter { $0.threadId == nil }) { root in
                VStack(alignment: .leading, spacing: 12) {
                    if allFeedbackVersions, let version = page.versions.first(where: { $0.id == root.versionId }) {
                        Text(version.name).font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    commentRow(root, page: page)
                    ForEach(items.filter { $0.threadId == root.id }) { child in
                        commentRow(child, page: page).padding(.leading, 14)
                    }
                    Button("Reply", systemImage: "arrowshape.turn.up.left") {
                        if let version = page.versions.first(where: { $0.id == root.versionId }) {
                            sheet = .feedback(version, root, nil)
                        }
                    }
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Feedback")
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .textCase(nil)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func feedbackFilters(_ page: DemoPage) -> some View {
        if !page.links.isEmpty {
            let discussion = threadFilter == "internal" ? "Internal"
                : page.links.first(where: { $0.id == threadFilter })?.label ?? "All Conversations"
            Picker("Conversation", selection: $threadFilter) {
                Text("All Conversations").tag(String?.none)
                Text("Internal").tag(String?.some("internal"))
                ForEach(page.links) { Text($0.label).tag(String?.some($0.id)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.bordered)
            .accessibilityValue(discussion)
            .accessibilityIdentifier("demo-discussion-filter")
        }
        if page.versions.count > 1 {
            Picker("Feedback Version", selection: $allFeedbackVersions) {
                Text("This Version").tag(false)
                Text("All Versions").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.bordered)
            .accessibilityValue(allFeedbackVersions ? "All Versions" : "This Version")
            .accessibilityIdentifier("demo-version-filter")
        }
    }

    private func commentRow(_ feedback: NativeFeedback, page: DemoPage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(feedback.name).font(.subheadline.bold())
                if unreadFeedback.contains(feedback.id) {
                    Image(systemName: "circle.fill").font(.caption2).foregroundStyle(Color.accentColor)
                        .accessibilityLabel("New feedback")
                }
                Spacer()
                if feedback.canDelete && feedback.body != nil {
                    Menu {
                        Button("Delete Feedback", systemImage: "trash", role: .destructive) { deleting = feedback }
                    } label: {
                        Label("Feedback options", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            Text(feedback.body ?? "Deleted").foregroundStyle(feedback.body == nil ? .secondary : .primary)
            if let timestamp = wavecaseDate(feedback.createdAt) {
                Text(timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let time = feedback.start, let version = page.versions.first(where: { $0.id == feedback.versionId }) {
                Button {
                    selected = version.id
                    player.switchVersion(to: page.item(version, client: client), at: time)
                } label: {
                    Label(feedback.end.map { "\(elapsedText(time))–\(elapsedText($0))" } ?? elapsedText(time), systemImage: "clock")
                }
                .buttonStyle(.borderless)
                .disabled(!version.ready)
                .frame(minHeight: 44)
            } else if feedback.threadId == nil {
                Text("Whole version").font(.caption).foregroundStyle(.secondary)
            }
            if page.owner {
                Text(feedback.linkId.flatMap { id in page.links.first(where: { $0.id == id })?.label } ?? "Internal")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func management(_ page: DemoPage) -> some View {
        Group {
            if let version {
                Section("Version Details") {
                    Button(version.ready ? "Replace Audio" : "Restore Audio", systemImage: "arrow.up.document") {
                        sheet = .editor(.replace(page, version))
                    }.disabled(version.processing == true || version.state == "processing")
                    DisclosureGroup("Audio Measurements") {
                        if let duration = version.duration { LabeledContent("Duration", value: elapsedText(duration)) }
                        if let lufs = version.metadata.lufs { measurement("Integrated loudness", lufs, unit: "LUFS") }
                        if let peak = version.metadata.peak { measurement("Sample peak", peak, unit: "dBFS") }
                        if let peak = version.metadata.truePeak { measurement("True peak", peak, unit: "dBTP") }
                        if let range = version.metadata.lra { measurement("Loudness range", range, unit: "LU") }
                    }
                }
            }
            if let created = page.track.createdAt.flatMap(wavecaseDate) {
                Section("Demo Details") {
                    LabeledContent("Created", value: created.formatted(date: .abbreviated, time: .shortened))
                    if let updated = page.versions.compactMap({ $0.uploadedAt.flatMap(wavecaseDate) }).max() {
                        LabeledContent("Updated", value: updated.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }
            if !page.requests.isEmpty {
                Section("Reupload Requests") {
                    ForEach(page.requests) { request in
                        VStack(alignment: .leading) {
                            Text(request.name ?? "Listener")
                            if let label = page.links.first(where: { $0.id == request.linkId })?.label {
                                Text(label).font(.footnote).foregroundStyle(.secondary)
                            }
                            Button("Dismiss Request") {
                                Task { await mutate(["intent": "dismiss-request", "link": request.linkId]) }
                            }
                        }
                    }
                }
            }
            Section("Share Links") {
                ForEach(page.links) { link in
                    let url = client.installation.origin.appending(path: "s/\(link.id)")
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            sheet = .share(link)
                        } label: {
                            LabeledContent(link.label, value: link.active ? "Active" : "Disabled")
                        }
                        Text("\(linkBoundary(link, in: page)) · \(link.download ? "Downloads allowed" : "Downloads off")")
                            .font(.caption).foregroundStyle(.secondary)
                        NavigationLink {
                            DemoActivityView(client: client, trackID: page.track.id, link: link.id)
                        } label: {
                            Text("\(link.plays ?? 0) plays · \(link.downloads ?? 0) download requests").font(.caption)
                        }
                        HStack {
                            ShareLink(item: url)
                            Button(copiedLink == link.id ? "Copied" : "Copy Link", systemImage: copiedLink == link.id ? "checkmark" : "doc.on.doc") {
                                UIPasteboard.general.setItems([["public.url": url]], options: [.localOnly: true])
                                copiedLink = link.id
                            }
                            Button("Listener Preview", systemImage: "eye") {
                                player.pause()
                                sheet = .preview(link.id)
                            }.disabled(!link.active)
                        }.buttonStyle(.borderless)
                    }
                }
                Button("New Share Link", systemImage: "plus") { sheet = .share(nil) }
            }
            Section("Activity") {
                NavigationLink {
                    DemoActivityView(client: client, trackID: page.track.id)
                } label: {
                    Label("Listening Activity", systemImage: "chart.bar.xaxis")
                }
                .accessibilityIdentifier("demo-listening-activity")
            }
        }
    }

    private func measurement(_ label: String, _ value: Double, unit: String) -> some View {
        LabeledContent(label, value: "\(value.formatted(.number.precision(.fractionLength(1)))) \(unit)")
    }

    private func linkBoundary(_ link: DemoPage.Share, in page: DemoPage) -> String {
        if let position = link.pinnedOrder {
            return page.versions.first { $0.position == position }.map { "\($0.name) only" } ?? "Pinned version unavailable"
        }
        if let position = link.fromOrder {
            return page.versions.first { $0.position == position }.map { "\($0.name) and later" } ?? "From deleted version onward"
        }
        return "All versions"
    }

    private func choose(_ id: String) {
        guard let page, let version = page.versions.first(where: { $0.id == id }) else { return }
        selected = id
        let destination = page.item(version, client: client)
        if !version.ready {
            if player.loadingItem?.sharesScope(with: destination) == true { player.cancelPreparation() }
        } else if player.item?.sharesScope(with: destination) == true || player.loadingItem?.sharesScope(with: destination) == true {
            player.switchVersion(to: destination)
        }
    }

    private func load(deletionMayHaveOccurred: Bool = false) async {
        do {
            let query = preview ? [URLQueryItem(name: "preview", value: "1")] : []
            let loaded: DemoPage = try await client.get(path, query: query)
            guard !Task.isCancelled else { return }
            if page == nil {
                let activeVersion = player.item.flatMap { active in
                    loaded.versions.first(where: { loaded.item($0, client: client).sameSource(as: active) })?.id
                }
                selected = versionID.flatMap { requested in loaded.versions.first(where: { $0.id == requested })?.id }
                    ?? activeVersion ?? loaded.versions.first(where: \.ready)?.id ?? loaded.versions.first?.id ?? ""
            } else if loaded.versions.allSatisfy({ $0.id != selected }) {
                selected = loaded.versions.first(where: \.ready)?.id ?? loaded.versions.first?.id ?? ""
            }
            if let threadFilter, threadFilter != "internal",
               !loaded.links.contains(where: { $0.id == threadFilter }) {
                self.threadFilter = nil
            }
            let wasEmpty = page == nil
            page = loaded
            issue = nil
            if let active = player.item, active.scopeID == loaded.track.id,
               active.installation == client.installation.origin,
               active.authorization == client.authorization {
                if let matching = loaded.versions.first(where: { $0.ready && loaded.item($0, client: client).sameSource(as: active) }) {
                    player.refreshMetadata(from: loaded.item(matching, client: client))
                } else if loaded.owner || active.sharesScope(with: loaded.versions.first.map { loaded.item($0, client: client) } ?? active) {
                    player.stop()
                }
            }
            if !sentVisit, !loaded.owner, !loaded.preview, let share = loaded.share {
                sentVisit = true
                Task { await DemoTelemetry.recordVisit(share, client: client) }
            }
            if wasEmpty { await loadFeedback() }
        } catch {
            guard !Task.isCancelled else { return }
            if let unavailable = error as? ConnectionError,
               case let .http(status, _) = unavailable, [401, 403, 404].contains(status) {
                if player.item?.scopeID == page?.track.id { player.stop() }
                page = nil
                comments = []
                if deletionMayHaveOccurred && status == 404 { dismiss() }
            }
            issue = error.localizedDescription
        }
    }

    private func watchChanges() async {
        guard let page, page.versions.contains(where: { $0.processing == true || $0.state == "processing" }) || !page.owner else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: page.owner ? .seconds(3) : .seconds(30))
                let target = share.map { "share-status/\($0)" } ?? "demo-status/\(id)"
                let status: DemoFingerprint = try await client.get(target, query: preview ? [.init(name: "preview", value: "1")] : [])
                if status.fingerprint != page.fingerprint { await load(); return }
            } catch {
                if Task.isCancelled { return }
                if let failure = error as? ConnectionError,
                   case let .http(code, _) = failure, [401, 403, 404].contains(code) { await load(); return }
            }
        }
    }

    private func loadFeedback() async {
        guard let page, !selected.isEmpty else { return }
        let currentScope = feedbackScope
        feedbackError = nil
        do {
            let endpoint = page.owner && allFeedbackVersions ? "demo-feedback/\(page.track.id)" : "feedback/\(selected)"
            let data: [NativeFeedback] = try await client.get(endpoint, query: page.scopeQuery,
                headers: ["X-Comment-Secret": ConsumerIdentity.secret(for: client)])
            guard !Task.isCancelled, feedbackScope == currentScope else { return }
            comments = data
            loadedFeedbackScope = currentScope
            if !page.preview {
                unreadFeedback.formUnion(ConsumerIdentity.markSeen(data, page: page, client: client))
            }
            feedbackError = nil
        } catch { if !Task.isCancelled { feedbackError = error.localizedDescription } }
    }

    private func remove(_ feedback: NativeFeedback) async {
        guard let page else { return }
        do {
            let _: NativeResult = try await client.postJSON("feedback/\(feedback.versionId)", body: [
                "delete": feedback.id, "secret": ConsumerIdentity.secret(for: client)
            ], query: page.scopeQuery)
            await loadFeedback()
        } catch { feedbackError = error.localizedDescription }
    }

    private func mutate(_ fields: [String: String]) async {
        do {
            guard let page, page.owner else { return }
            let _: NativeResult = try await client.post("demo/\(page.track.id)", fields: fields)
            await load()
        } catch { issue = error.localizedDescription }
    }

    private func requestReupload() async {
        guard let page, let share = page.share else { return }
        if page.preview { previewNotice = true; return }
        do {
            let _: NativeResult = try await client.post("share/\(share)", fields: ["name": reuploadName])
            reuploadNotice = true
        } catch { issue = error.localizedDescription }
    }
}

private struct DemoFingerprint: Decodable { let fingerprint: String }
