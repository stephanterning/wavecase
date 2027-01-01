import SwiftUI

struct NativeAccountView: View {
    let client: NativeClient
    let onSignOut: () -> Void
    let onAddPasskey: () async throws -> Void
    var onSwitchServer: (() -> Void)?
    @State private var revision = 0
    @State private var form: CatalogForm?
    @State private var confirmSignOut = false
    @State private var confirmSwitch = false
    @State private var enrollment = false

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("account") as CatalogAccount }) { data in
            List {
                Section {
                    AccountIdentity(name: data.user.name, email: data.user.email)
                }
                Section("Personal") {
                    Button {
                        form = CatalogForm(title: "Edit Profile", path: "account", fields: [
                            .init(id: "name", label: "Display name", value: data.user.name),
                            .init(id: "email", label: "Email", kind: .email, value: data.user.email)
                        ], values: ["intent": "details"],
                           notice: "Your display name appears on new comments. Your email is an unverified account identifier.")
                    } label: {
                        AccountRow(title: "Profile", detail: "Display name and email", symbol: "person.crop.circle")
                    }
                    NavigationLink {
                        NativePasskeysView(client: client, enrollment: $enrollment, onAddPasskey: onAddPasskey) { revision += 1 }
                    } label: {
                        let count = data.keys.count
                        AccountRow(title: "Passkeys", detail: count == 1 ? "1 passkey" : "\(count) passkeys", symbol: "key")
                    }
                }
                Section {
                    AccountRow(title: "Connected Installation", detail: client.installation.id, symbol: "globe")
                    if data.user.admin == true {
                        NavigationLink {
                            NativeAdministrationView(client: client)
                        } label: {
                            AccountRow(title: "Installation Settings", detail: "Registration, invitations and accounts", symbol: "gearshape")
                        }
                    }
                    if onSwitchServer != nil {
                        Button("Change Server") { confirmSwitch = true }
                    }
                } header: {
                    Text("Installation")
                } footer: {
                    if data.user.admin == true {
                        Text("Access to private music and statistics follows artist ownership.")
                    }
                }
                Section { Button("Sign Out", role: .destructive) { confirmSignOut = true } }
            }
        }
        .navigationTitle("Your Account")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form) { _ in revision += 1 }
        }
        .confirmationDialog("Sign out of Wavecase?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive, action: onSignOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Playback stops. Sign in again with your passkey when you’re ready.")
        }
        .confirmationDialog("Connect to another server?", isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button("Change Server") { onSwitchServer?() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This ends your session on the current installation. Your account and music stay on its server.") }
    }
}

private struct AccountIdentity: View {
    let name: String
    let email: String

    var body: some View {
        CatalogIdentityLayout {
            Text(name.prefix(1).uppercased())
                .font(.headline)
                .foregroundStyle(Color.accentColor)
                .minimumScaleFactor(0.5)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(email).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AccountRow: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor)
        }
    }
}

private struct NativePasskeysView: View {
    private struct SelectedKey: Identifiable {
        let key: CatalogAccount.Key
        let number: Int
        let removable: Bool
        var id: String { key.id }
        var partialID: String { String(key.id.suffix(8)) }

        var dates: String {
            let added = key.createdAt.map { "Added \(catalogDateLabel($0))" } ?? "Date added unknown"
            let lastUsed = key.lastUsedAt.map { "Last used \(catalogDateLabel($0))" }
                ?? (key.createdAt == nil ? "Last use unknown" : "Not used to sign in yet")
            return "\(added) · \(lastUsed)"
        }
    }

    let client: NativeClient
    @Binding var enrollment: Bool
    let onAddPasskey: () async throws -> Void
    let updated: () -> Void
    @State private var revision = 0
    @State private var failure: String?
    @State private var selected: SelectedKey?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("account") as CatalogAccount }) { account in
            List {
                Section {
                    ForEach(Array(account.keys.enumerated()), id: \.element.id) { index, key in
                        let item = SelectedKey(key: key, number: index + 1, removable: account.keys.count > 1)
                        Button { selected = item } label: {
                            AccountRow(title: "Passkey \(item.number) · \(item.partialID)", detail: item.dates, symbol: "key")
                        }
                    }
                } header: {
                    Text("Your Passkeys")
                } footer: {
                    Text(account.keys.count <= 1
                         ? "Keep at least one passkey so you can sign in. Add another before removing this one."
                         : "Add a backup passkey before removing one you use.")
                }
                if enrollment || failure != nil {
                    Section {
                        if enrollment { ProgressView("Waiting for passkey…") }
                        if let failure { Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    }
                }
            }
        }
        .id(client.token)
        .navigationTitle("Passkeys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add", systemImage: "plus") { Task { await add() } }
                    .accessibilityLabel("Add passkey")
                    .disabled(enrollment)
            }
        }
        .sheet(item: $selected) { item in
            NavigationStack {
                List {
                    Section("Details") {
                        LabeledContent("ID ending in", value: item.partialID)
                        LabeledContent("Added", value: item.key.createdAt.map { catalogDateLabel($0) } ?? "Unknown")
                        LabeledContent("Last used", value: item.key.lastUsedAt.map { catalogDateLabel($0) }
                                       ?? (item.key.createdAt == nil ? "Unknown" : "Not used to sign in yet"))
                    }
                    if item.removable {
                        Section {
                            CatalogMutationButton(client: client, label: "Remove Passkey", path: "account",
                                                  fields: ["intent": "remove-passkey", "id": item.key.id],
                                                  explanation: "This passkey will no longer sign in to this account. Make sure another one works first.",
                                                  destructive: true) { _ in
                                selected = nil
                                revision += 1
                                updated()
                            }
                        }
                    } else {
                        Section { Text("Add another passkey before removing your last one.").foregroundStyle(.secondary) }
                    }
                }
                .navigationTitle("Passkey \(item.number)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selected = nil } } }
            }
        }
    }

    private func add() async {
        enrollment = true
        failure = nil
        defer { enrollment = false }
        do {
            try await onAddPasskey()
            revision += 1
            updated()
        } catch { failure = error.localizedDescription }
    }
}

private struct NativeAdministrationView: View {
    let client: NativeClient
    @State private var revision = 0
    @State private var form: CatalogForm?
    @State private var invitation: CatalogPresentedURL?
    @State private var selectedInvitation: CatalogAdministration.Invitation?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("admin") as CatalogAdministration }) { data in
            List {
                Section("Registration") {
                    Button {
                        form = CatalogForm(title: "Account Registration", path: "admin", fields: [
                            .init(id: "open", label: "Allow Open Registration", kind: .toggle, value: data.openRegistration ? "1" : "")
                        ], values: ["intent": "settings"],
                           notice: "Open registration lets anyone with this installation address create an account. When it’s off, new accounts require a seven-day invitation from an administrator.")
                    } label: {
                        AccountRow(title: "Account Registration", detail: data.openRegistration ? "Open to everyone" : "Invitation only", symbol: "lock")
                    }
                }
                Section {
                    CatalogMutationButton(client: client, label: "Create Invitation", path: "admin", fields: ["intent": "invite"]) { result in
                        if let url = result.invitation { invitation = CatalogPresentedURL(url: url, purpose: .registration) }
                        revision += 1
                    }
                    ForEach(data.invitations.sorted { $0.expires > $1.expires }) { item in
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            Button { selectedInvitation = item } label: {
                                AccountRow(title: "Account Invitation", detail: item.status(on: context.date), symbol: "link")
                            }
                        }
                    }
                } header: {
                    Text("Account Invitations")
                } footer: {
                    Text("Copy each new invitation link when you create it and send it directly to the recipient.")
                }
                Section {
                    ForEach(data.users.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { account in
                        NavigationLink {
                            NativeAdminAccountView(client: client, id: account.id) { revision += 1 }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(account.name)
                                Text([account.email, account.disabled == true ? "Disabled" : nil, account.admin == true ? "Administrator" : nil].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Accounts")
                } footer: {
                    Text("Installation administrators manage accounts and registration. Access to private music and statistics follows artist ownership.")
                }
            }
        }
        .navigationTitle("Installation Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $form) { form in
            CatalogFormSheet(client: client, form: form) { _ in revision += 1 }
        }
        .sheet(item: $invitation) { link in CatalogShareURLSheet(link: link) }
        .sheet(item: $selectedInvitation) { item in
            NavigationStack {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    List {
                        Section("Details") {
                            LabeledContent("Status", value: item.status(on: context.date))
                            LabeledContent("Expires", value: catalogDateLabel(item.expires))
                        }
                        if item.isPending(on: context.date) {
                            Section {
                                CatalogMutationButton(client: client, label: "Revoke Invitation", path: "admin",
                                                      fields: ["intent": "revoke", "id": item.id],
                                                      explanation: "This invitation link will stop working.", destructive: true) { _ in
                                    selectedInvitation = nil
                                    revision += 1
                                }
                            }
                        }
                    }
                }
                .navigationTitle("Account Invitation")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selectedInvitation = nil } } }
            }
        }
    }
}

private extension CatalogAdministration.Invitation {
    func isPending(on date: Date) -> Bool {
        !used && (catalogDate(expires).map { $0 > date } ?? false)
    }

    func status(on date: Date) -> String {
        if used { return "Used" }
        if isPending(on: date) { return "Pending · Expires \(catalogDateLabel(expires))" }
        return catalogDate(expires) == nil ? "Expiry Unknown" : "Expired"
    }
}

private struct NativeAdminAccountView: View {
    let client: NativeClient
    let id: String
    let updated: () -> Void
    @State private var revision = 0
    @State private var recovery: CatalogPresentedURL?

    var body: some View {
        CatalogLoad(revision: revision, load: { try await client.get("admin") as CatalogAdministration }) { data in
            if let account = data.users.first(where: { $0.id == id }) {
                List {
                    Section {
                        AccountIdentity(name: account.name, email: account.email)
                    }
                    Section {
                        LabeledContent("Status", value: account.disabled == true ? "Disabled" : "Active")
                        LabeledContent("Role", value: account.admin == true ? "Administrator" : "Member")
                        if account.id != data.user.id {
                            let disabled = account.disabled == true
                            CatalogMutationButton(client: client, label: disabled ? "Enable Account" : "Disable Account", path: "admin",
                                                  fields: ["intent": "disable", "id": account.id, "disabled": disabled ? "false" : "true"],
                                                  explanation: disabled ? "This person will be able to sign in again." : "This person will lose access immediately. Their music, feedback and memberships stay in Wavecase.",
                                                  destructive: !disabled) { _ in
                                revision += 1
                                updated()
                            }
                        }
                    } header: {
                        Text("Account")
                    } footer: {
                        if account.id == data.user.id {
                            Text("Another administrator can change your account’s status.")
                        }
                    }
                    Section("Recovery") {
                        if account.admin == true {
                            AccountRow(title: "Server Access Required", detail: "Ask the installation operator to verify the account owner and create a recovery link from the server.", symbol: "key")
                        } else if account.disabled == true {
                            AccountRow(title: "Recovery Unavailable", detail: "Enable this account before creating a recovery link.", symbol: "lock")
                        } else {
                            CatalogMutationButton(client: client, label: "Create Recovery Link", path: "admin", fields: ["intent": "recover", "id": account.id],
                                                  explanation: "Verify the person’s identity before creating the link. It expires in 15 minutes. Completing recovery replaces their passkeys and ends their existing sessions.") { result in
                                if let url = result.invitation { recovery = CatalogPresentedURL(url: url, purpose: .recovery) }
                            }
                        }
                    }
                }
            } else { ContentUnavailableView("Account Unavailable", systemImage: "person.crop.circle.badge.exclamationmark") }
        }
        .navigationTitle("Account Details")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $recovery) { link in CatalogShareURLSheet(link: link) }
    }
}

private struct CatalogPresentedURL: Identifiable {
    enum Purpose { case registration, recovery }
    let url: URL
    let purpose: Purpose
    var id: URL { url }
    var title: String { purpose == .registration ? "Account Invitation" : "Recovery Link" }
    var notice: String {
        purpose == .registration
            ? "The single-use link expires after seven days. Copy it now and send it directly to the recipient."
            : "The single-use link expires after 15 minutes. Share it directly with the verified account owner."
    }
}

private struct CatalogShareURLSheet: View {
    let link: CatalogPresentedURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section { Text(link.notice) }
                Section {
                    CatalogCopyURLButton(url: link.url)
                    ShareLink(item: link.url)
                }
            }
            .navigationTitle(link.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct NativeArtistInvitationView: View {
    let client: NativeClient
    let player: WavecasePlayback
    let invitation: String
    var onSwitchAccount: (() -> Void)?
    @State private var accepted: CatalogRecord?

    var body: some View {
        CatalogLoad(load: { try await client.get("artist-invitation/\(invitation)") as CatalogArtistInvitation }) { data in
            List {
                Section {
                    Text(data.artist.name).font(.title2.bold())
                    Text(data.alreadyConnected
                         ? "This artist is already connected to your account. The invitation is still available for the intended recipient."
                         : "Co-owners share all existing and future demos, versions, releases, discussions, feedback, links and statistics, with full editing, publication and deletion rights.")
                }
                Section("Signed In As") {
                    Text(data.account.name)
                    Text(data.account.email).foregroundStyle(.secondary)
                }
                Section {
                    if data.alreadyConnected {
                        NavigationLink("Open Artist") { NativeArtistDetailView(client: client, player: player, id: data.artist.id) }
                    } else {
                        CatalogMutationButton(client: client, label: "Connect Artist to This Account", path: "artist-invitation/\(invitation)", fields: ["account": data.account.id]) { result in
                            accepted = CatalogRecord(location: result.location)
                        }
                    }
                    if let onSwitchAccount { Button("Use Another Account", action: onSwitchAccount) }
                }
            }
        }
        .id(client.token)
        .navigationTitle("Artist Invitation")
        .navigationDestination(item: $accepted) { NativeArtistDetailView(client: client, player: player, id: $0.id) }
    }
}
