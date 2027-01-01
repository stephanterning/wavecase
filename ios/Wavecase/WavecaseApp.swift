import AuthenticationServices
import SwiftUI

@main
struct WavecaseApp: App {
    @State private var session = AppSession()
    @State private var player = WavecasePlayback()

    var body: some Scene {
        WindowGroup {
            NativeRootView(session: session, player: player)
        }
    }
}

private struct NativeRootView: View {
    let session: AppSession
    let player: WavecasePlayback
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.authorizationController) private var passkeys
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var publicLink: MusicLink?
    @State private var privateLink: MusicLink?
    @State private var pastedLink: MusicLink?
    @State private var showingLinkEntry = false
    @State private var showingListener = false
    @State private var switchingToLink = false
    @State private var showingPublicPlayer = false

    var body: some View {
        ZStack {
            if let client = session.client, let account = session.account {
                Workspace(client: client, account: account, player: player, signOut: {
                    player.stop()
                    Task { await session.signOut() }
                }, changeServer: {
                    player.stop()
                    Task { await session.signOut(changeServer: true) }
                }, addPasskey: {
                    await session.signIn(purpose: "add-passkey", browser: authenticate)
                    if let issue = session.issue { throw ConnectionError.http(400, issue) }
                })
                .id("\(client.installation.id):\(account.id)")
            } else if showingListener {
                Color(uiColor: .systemBackground).ignoresSafeArea()
            } else {
                NavigationStack { connection }
            }
        }
        .task {
            await restoreSession()
            address = session.installation?.id ?? ""
            player.eventHandler = { event in
                guard let installation = try? Installation(address: event.item.installation.absoluteString) else { return }
                let bearer = event.item.authorization?.split(separator: " ").last.map(String.init)
                let client = NativeClient(installation: installation, token: bearer)
                Task { await DemoTelemetry.record(event, using: client) }
            }
            player.accessLostHandler = { item in
                if session.installation?.origin == item.installation && session.client?.authorization == item.authorization {
                    Task { await session.revalidate() }
                }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .active { Task { await session.revalidate() } }
        }
        .onChange(of: session.account?.id) { previous, current in
            if previous != nil && previous != current { player.stop() }
            if current != nil, let link = privateLink, case .artistInvitation = link.destination,
               session.installation == link.server {
                publicLink = link
                privateLink = nil
            }
        }
        .onChange(of: session.client?.token) { previous, current in
            if previous != nil && previous != current { player.stop() }
        }
        .onOpenURL { url in
            guard let link = MusicLink(url) else { return }
            open(link)
        }
        .sheet(isPresented: $showingLinkEntry, onDismiss: {
            if let link = pastedLink {
                pastedLink = nil
                open(link)
            }
        }) {
            LinkEntryView { link in
                pastedLink = link
                showingLinkEntry = false
            }
        }
        .sheet(item: $publicLink, onDismiss: {
            guard publicLink == nil, showingListener else { return }
            showingListener = false
            if let item = player.item, isListenerAudio(item) {
                player.stop()
            } else if let loading = player.loadingItem, isListenerAudio(loading) {
                player.cancelPreparation()
            }
        }) { link in
            let client = session.client.flatMap { $0.installation == link.server ? $0 : nil } ?? NativeClient(installation: link.server)
            NavigationStack {
                LinkDestination(link: link, client: client, player: player, onSwitchAccount: {
                    publicLink = nil
                    privateLink = link
                    player.stop()
                    await session.signOut()
                    if session.account == nil { await followPrivateLink() }
                })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close") { publicLink = nil } }
                    }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsPlayer(for: link) {
                    WavecaseMiniPlayer(player: player) { showingPublicPlayer = true }
                        .background(.bar)
                }
            }
            .sheet(isPresented: $showingPublicPlayer) { WavecaseNowPlaying(player: player, client: client) }
        }
        .confirmationDialog("Open invitation or account link?", isPresented: $switchingToLink, titleVisibility: .visible) {
            Button("Continue") { Task { await followPrivateLink() } }
            Button("Cancel", role: .cancel) { privateLink = nil }
        } message: {
            if let link = privateLink {
                Text("Open the link on \(link.server.id) using the system sign-in sheet.")
            }
        }
        .alert("Wavecase", isPresented: Binding(
            get: { session.account != nil && session.issue != nil }, set: { if !$0 { session.issue = nil } }
        )) {
            Button("OK") { session.issue = nil }
        } message: {
            Text(session.issue ?? "")
        }
    }

    private var connection: some View {
        Form {
            if let client = session.client {
                Section {
                    LabeledContent("Installation", value: client.installation.id)
                        .accessibilityIdentifier("installation-origin")
                }
                Section {
                    if session.capabilities?.capabilities.contains("passkey-web") == true {
                        Button("Sign In With a Passkey", systemImage: "person.badge.key") {
                            Task { await session.signIn(systemPasskey: { try await passkeys.performRequest($0) }, browser: authenticate) }
                        }
                        .font(.headline)
                        if session.canUseSystemPasskey {
                            Button("Use Web Sign-in") { Task { await session.signIn(browser: authenticate) } }
                        }
                        Button("Set Up or Create an Account") {
                            Task { await session.signIn(purpose: "register", browser: authenticate) }
                        }
                    } else {
                        Text("This installation doesn’t offer app sign-in. Ask its operator to update Wavecase.")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if session.capabilities?.capabilities.contains("passkey-web") == true {
                        Text("Ask your installation administrator for a recovery link if you lose access to your passkeys.")
                    }
                }
            } else {
                Section {
                    TextField("Server address", text: $address, prompt: Text("music.example.com"))
                        .accessibilityIdentifier("server-address")
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .textContentType(.URL)
                        .onSubmit { Task { await session.connect(address) } }
                    Button("Connect") { Task { await session.connect(address) } }
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("Enter the HTTPS address of your Wavecase installation. Shared music links can open without signing in.")
                }
            }
            Section {
                Button("Open a Shared Link", systemImage: "link") { showingLinkEntry = true }
                if session.client != nil {
                    Button("Change Server") { Task { await session.signOut(changeServer: true) } }
                }
            }
            if session.busy { ProgressView(session.client == nil ? "Connecting…" : "Waiting for passkey…") }
            if let issue = session.issue { Text(issue).foregroundStyle(.red) }
        }
        .disabled(session.busy)
        .navigationTitle("Wavecase")
    }

    private func open(_ link: MusicLink) {
        switch link.destination {
        case .registration, .recovery, .artistInvitation:
            if case .artistInvitation = link.destination, session.installation == link.server, session.account != nil {
                publicLink = link
            } else {
                privateLink = link
                switchingToLink = session.account != nil || session.installation != link.server
                if !switchingToLink { Task { await followPrivateLink() } }
            }
        case .demo, .artist, .release, .songwriter:
            showingListener = true
            publicLink = link
        }
    }

    private func authenticate(_ url: URL) async throws -> URL {
        try await browser.authenticate(
            using: url, callback: .customScheme("wavecase"),
            preferredBrowserSession: .ephemeral, additionalHeaderFields: [:]
        )
    }

    private func restoreSession() async {
        #if DEBUG && targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        if environment["WAVECASE_QA_RUN"] == "1" {
            if let address = environment["WAVECASE_QA_ORIGIN"], let token = environment["WAVECASE_QA_BEARER"] {
                await session.restoreForSimulatorTest(address: address, token: token)
            }
            return
        }
        #endif
        await session.restore()
    }

    private func showsPlayer(for link: MusicLink) -> Bool {
        guard let item = player.loadingItem ?? player.item, item.installation == link.server.origin else { return false }
        switch link.destination {
        case let .demo(share):
            return URLComponents(url: item.source, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(where: { $0.name == "share" && $0.value == share }) == true
        case .artist, .release, .songwriter:
            return item.source.path.hasPrefix("/api/native/v1/release-assets/")
        default:
            return false
        }
    }

    private func isListenerAudio(_ item: WavecaseAudioItem) -> Bool {
        item.source.path.hasPrefix("/api/native/v1/release-assets/") ||
            URLComponents(url: item.source, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "share" }) == true
    }

    private func followPrivateLink() async {
        guard let link = privateLink else { return }
        if session.installation != link.server {
            if session.client != nil { await session.signOut(changeServer: true) }
            guard session.client == nil else { return }
            player.stop()
            address = link.server.id
            await session.connect(address)
        } else if session.client == nil {
            await session.connect(link.server.id)
        }
        guard session.installation == link.server, session.client != nil else { return }
        switch link.destination {
        case let .registration(token):
            await session.signIn(purpose: "register", invitation: token, browser: authenticate)
        case let .recovery(token):
            await session.signIn(purpose: "recover", recovery: token, browser: authenticate)
        case .artistInvitation:
            if session.account == nil {
                await session.signIn(systemPasskey: { try await passkeys.performRequest($0) }, browser: authenticate)
            }
            if session.account != nil { publicLink = link }
        default: break
        }
        privateLink = nil
    }
}

private struct LinkEntryView: View {
    private struct PastedLink: Transferable {
        let text: String

        static var transferRepresentation: some TransferRepresentation {
            ProxyRepresentation(importing: { (url: URL) in PastedLink(text: url.absoluteString) })
            ProxyRepresentation(importing: { (text: String) in PastedLink(text: text) })
        }
    }

    @Environment(\.dismiss) private var dismiss
    let onOpen: (MusicLink) -> Void
    @State private var address = ""
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Link", text: $address, prompt: Text("https://"))
                        .accessibilityIdentifier("shared-link-address")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .onChange(of: address) { invalid = false }
                        .onSubmit(open)
                    PasteButton(payloadType: PastedLink.self) { links in
                        guard let link = links.first else { return }
                        address = link.text
                        invalid = false
                    }
                    .accessibilityIdentifier("shared-link-paste")
                } footer: {
                    Text("Paste a Wavecase music, invitation or recovery link.")
                }
                if invalid { Text("Enter a complete Wavecase link.").foregroundStyle(.secondary) }
            }
            .navigationTitle("Open a Shared Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open", action: open)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func open() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let link = MusicLink(url) else {
            invalid = true
            return
        }
        onOpen(link)
    }
}

private struct LinkDestination: View {
    let link: MusicLink
    let client: NativeClient
    let player: WavecasePlayback
    let onSwitchAccount: () async -> Void

    var body: some View {
        switch link.destination {
        case let .demo(share): NativeDemoView(client: client, player: player, id: "", share: share, versionID: link.demoVersion)
        case let .artist(artist): NativePublicArtistView(client: client, player: player, artist: artist)
        case let .release(artist, release): NativePublicReleaseView(client: client, player: player, artist: artist, release: release)
        case let .songwriter(slug): NativeSongwriterView(client: client, player: player, slug: slug)
        case let .artistInvitation(invitation):
            NativeArtistInvitationView(client: client, player: player, invitation: invitation) {
                Task { await onSwitchAccount() }
            }
        default: ContentUnavailableView("This link is unavailable", systemImage: "link")
        }
    }
}

private struct Workspace: View {
    private enum Section {
        case home, demos, releases, artists
    }

    let client: NativeClient
    let account: NativeAccount
    let player: WavecasePlayback
    let signOut: () -> Void
    let changeServer: () -> Void
    let addPasskey: () async throws -> Void
    @State private var showingAccount = false
    @State private var showingPlayer = false
    @State private var selectedSection = Section.home
    @State private var requestedDemo: String?
    private var hasPlaybackAccessory: Bool { player.item != nil || player.loadingItem != nil }

    var body: some View {
        workspaceTabs
            .tabViewStyle(.sidebarAdaptable)
            .sheet(isPresented: $showingAccount) {
                NavigationStack {
                    NativeAccountView(client: client, onSignOut: {
                        showingAccount = false
                        signOut()
                    }, onAddPasskey: addPasskey, onSwitchServer: {
                        showingAccount = false
                        changeServer()
                    })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close") { showingAccount = false } }
                    }
                }
            }
            .sheet(isPresented: $showingPlayer) {
                WavecaseNowPlaying(player: player, client: client) { id in
                    requestedDemo = id
                    selectedSection = .demos
                }
            }
    }

    @ViewBuilder
    private var workspaceTabs: some View {
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: hasPlaybackAccessory) {
                WavecaseMiniPlayer(player: player) { showingPlayer = true }
            }
        } else {
            tabs
        }
    }

    private var tabs: some View {
        TabView(selection: $selectedSection) {
            Tab("Home", systemImage: "house", value: Section.home) {
                tabContent {
                    NativeHomeView(client: client, player: player, account: account) { showingAccount = true }
                }
            }
            Tab("Demos", systemImage: "waveform", value: Section.demos) {
                tabContent { NativeDemosView(client: client, player: player, requestedDemo: $requestedDemo) }
            }
            Tab("Releases", systemImage: "music.note", value: Section.releases) {
                tabContent { NavigationStack { NativeReleasesView(client: client, player: player) } }
            }
            Tab("Artists", systemImage: "person.2", value: Section.artists) {
                tabContent { NavigationStack { NativeArtistsView(client: client, player: player) } }
            }
        }
    }

    @ViewBuilder
    private func tabContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if #available(iOS 26.1, *) {
            content()
        } else {
            content().safeAreaInset(edge: .bottom, spacing: 0) {
                if hasPlaybackAccessory {
                    WavecaseMiniPlayer(player: player) { showingPlayer = true }
                        .background(.bar)
                }
            }
        }
    }
}

private struct NativeHomeView: View {
    private enum Creation: Identifiable {
        case demo([DemoArtistChoice]), catalog(CatalogForm)

        var id: String {
            switch self {
            case .demo: "demo"
            case let .catalog(form): form.title
            }
        }
    }

    private struct Dashboard: Decodable {
        struct Feedback: Decodable, Identifiable {
            let id: String
            let trackId: String
            let versionId: String
            let title: String
            let version: String
            let name: String
            let body: String
            let createdAt: String?
        }
        struct Recent: Decodable, Identifiable {
            let id: String
            let title: String
            let kind: String
            let href: String
            let createdAt: String?
        }
        let inventory: [String: Int]
        let feedback: [Feedback]
        let recent: [Recent]
        let demo: [String: Int]
        let release: [String: Int]
    }

    let client: NativeClient
    let player: WavecasePlayback
    let account: NativeAccount
    let openAccount: () -> Void
    @State private var dashboard: Dashboard?
    @State private var period = "30"
    @State private var issue: String?
    @State private var creation: Creation?
    @State private var destination: String?
    @State private var loadingCreation = false

    var body: some View {
        NavigationStack {
            List {
                if let dashboard {
                    Section {
                        ActivityPeriodPicker("Activity Period", selection: $period, week: "7", month: "30",
                                             all: "all", identifier: "home-activity-period")
                    }
                    Section("Quick Actions") {
                        Button("New Demo", systemImage: "waveform") { Task { await newDemo() } }
                        Button("New Release", systemImage: "music.note.list") { Task { await newRelease() } }
                        Button("New Artist", systemImage: "person.badge.plus") { newArtist() }
                    }
                    .disabled(loadingCreation)
                    Section("Latest Feedback") {
                        if dashboard.feedback.isEmpty { Text("No feedback in this period.").foregroundStyle(.secondary) }
                        ForEach(dashboard.feedback) { feedback in
                            NavigationLink {
                                NativeDemoView(client: client, player: player, id: feedback.trackId,
                                               share: nil, versionID: feedback.versionId)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(feedback.body).font(.headline).lineLimit(3)
                                    Text("\(feedback.name) · \(feedback.title) · \(feedback.version)")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    if let date = feedback.createdAt.flatMap(wavecaseDate) {
                                        Text(date, format: .dateTime.month(.abbreviated).day())
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    Section("Recently Added") {
                        ForEach(dashboard.recent) { item in
                            if item.href.hasPrefix("/tracks/") {
                                NavigationLink {
                                    NativeDemoView(client: client, player: player, id: item.id, share: nil)
                                } label: { recentLabel(item) }
                            } else if item.href.hasPrefix("/releases/") {
                                NavigationLink {
                                    NativeReleaseDetailView(client: client, player: player, id: item.id)
                                } label: { recentLabel(item) }
                            } else {
                                LabeledContent(item.title, value: item.kind)
                            }
                        }
                        if dashboard.recent.isEmpty { Text("Your library is quiet. Add music in Demos or Releases.") }
                    }
                    Section("Activity") {
                        if let plays = dashboard.demo["plays"] { LabeledContent("Demo plays", value: plays.formatted()) }
                        if let downloads = dashboard.demo["downloads"] { LabeledContent("Demo download requests", value: downloads.formatted()) }
                        if let feedback = dashboard.demo["feedback"] { LabeledContent("Feedback received", value: feedback.formatted()) }
                        if let links = dashboard.demo["links"] { LabeledContent("Active share links", value: links.formatted()) }
                        if let visits = dashboard.release["visits"] { LabeledContent("Release visits", value: visits.formatted()) }
                        if let plays = dashboard.release["plays"] { LabeledContent("Release plays", value: plays.formatted()) }
                        if let downloads = dashboard.release["downloads"] { LabeledContent("Release download requests", value: downloads.formatted()) }
                        if let clicks = dashboard.release["clicks"] { LabeledContent("Release link clicks", value: clicks.formatted()) }
                    }
                    Section("Library") {
                        ForEach([("Demos", "demos"), ("Artists", "artists"), ("Published releases", "published"), ("Draft releases", "drafts")], id: \.1) { title, key in
                            LabeledContent(title, value: (dashboard.inventory[key] ?? 0).formatted())
                        }
                    }
                } else if issue == nil {
                    ProgressView("Loading activity…")
                }
                if let issue {
                    Text(issue).foregroundStyle(.red)
                    Button("Retry") { Task { await load() } }
                }
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: openAccount) {
                        Label(account.name, systemImage: "person.crop.circle").labelStyle(.iconOnly)
                    }.accessibilityLabel("Your account")
                }
            }
            .refreshable { await load() }
            .task(id: period) { await load() }
            .sheet(item: $creation) { action in
                switch action {
                case let .demo(artists):
                    DemoEditForm(client: client, kind: .create(artists), onSave: openCreated)
                case let .catalog(form):
                    CatalogFormSheet(client: client, form: form) { openCreated($0.location) }
                }
            }
            .navigationDestination(item: $destination) { path in
                if let record = CatalogRecord(location: path) {
                    if path.hasPrefix("/tracks/") {
                        NativeDemoView(client: client, player: player, id: record.id, share: nil)
                    } else if path.hasPrefix("/releases/") {
                        NativeReleaseDetailView(client: client, player: player, id: record.id)
                    } else if path.hasPrefix("/artist-profiles/") {
                        NativeArtistDetailView(client: client, player: player, id: record.id)
                    }
                }
            }
        }
    }

    private func recentLabel(_ item: Dashboard.Recent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
            let date = item.createdAt.flatMap(wavecaseDate)?.formatted(.dateTime.month(.abbreviated).day())
            Text([item.kind, date].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func openCreated(_ path: String?) {
        destination = path
        Task { await load() }
    }

    private func newArtist() {
        creation = .catalog(CatalogForm(title: "New Artist", path: "artists", fields: [
            CatalogField(id: "name", label: "Name"),
            CatalogField(id: "slug", label: "Custom address (optional)", kind: .address)
        ], slugPrefix: "/artists/", actionTitle: "Create"))
    }

    private func newDemo() async {
        loadingCreation = true
        defer { loadingCreation = false }
        do {
            let listing: DemoListing = try await client.get("demos")
            creation = .demo(listing.artists ?? [])
        } catch { issue = error.localizedDescription }
    }

    private func newRelease() async {
        loadingCreation = true
        defer { loadingCreation = false }
        do {
            let catalog: CatalogArtistIndex = try await client.get("artists")
            if catalog.artists.isEmpty { newArtist() }
            else { creation = .catalog(createReleaseForm(artists: catalog.artists)) }
        } catch { issue = error.localizedDescription }
    }

    private func load() async {
        do {
            let response: Dashboard = try await client.get("home", query: [.init(name: "period", value: period)])
            guard !Task.isCancelled else { return }
            dashboard = response
            issue = nil
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}
