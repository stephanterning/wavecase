import SwiftUI

struct NativeFeedbackComposer: View {
    private struct Draft: Equatable {
        let name: String
        let context: String
        let start: String
        let end: String
    }

    @Environment(\.dismiss) private var dismiss
    let client: NativeClient
    let player: WavecasePlayback
    let page: DemoPage
    let version: DemoPage.Version
    let reply: NativeFeedback?
    let range: ClosedRange<Double>?
    let onSave: () -> Void
    @State private var name = ""
    @State private var message = ""
    @State private var context = "Whole Version"
    @State private var start = "0:00"
    @State private var end = "0:00"
    @State private var failure: String?
    @State private var working = false
    @State private var discard = false
    @State private var previewOnly = false
    @State private var baseline: Draft?

    private var draft: Draft { Draft(name: name, context: context, start: start, end: end) }
    private var hasChanges: Bool { !message.isEmpty || baseline.map { $0 != draft } == true }

    private var currentPosition: Double? {
        player.item?.sameSource(as: page.item(version, client: client)) == true ? player.elapsed : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(page.track.title).font(.headline)
                    Text([page.track.artist, version.name].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                } footer: {
                    if page.owner {
                        Text(reply?.linkId == nil ? "Only owners can see this discussion." : "Visible to everyone with this share link.")
                    } else {
                        Text("Visible to everyone with this share link.")
                    }
                }
                if !page.owner {
                    Section {
                        TextField("Your name", text: $name)
                    } footer: { Text("Your name is unverified.") }
                }
                if reply == nil {
                    Section("Comment Context") {
                        Picker("About", selection: $context) {
                            Text("Whole Version").tag("Whole Version")
                            Text("A Moment").tag("A Moment")
                            Text("A Range").tag("A Range")
                        }
                        .disabled(version.duration == nil)
                        if context != "Whole Version" {
                            TextField("From (m:ss)", text: $start).keyboardType(.numbersAndPunctuation)
                            if context == "A Range" {
                                TextField("To (m:ss)", text: $end).keyboardType(.numbersAndPunctuation)
                            }
                            if let currentPosition {
                                Button("Use Current Position") {
                                    start = timestamp(currentPosition)
                                    if context == "A Range" { end = start }
                                }
                            }
                        }
                    }
                }
                Section("Your Feedback") {
                    TextField("What stands out?", text: $message, axis: .vertical)
                        .lineLimit(4...12)
                        .accessibilityIdentifier("feedback-body")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                if working { ProgressView("Posting…") }
            }
            .navigationTitle(reply == nil ? "Add Feedback" : "Reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { discard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") { Task { await submit() } }
                        .disabled(working || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled(working || hasChanges)
            .confirmationDialog("Discard feedback?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard Feedback", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .alert("Preview only", isPresented: $previewOnly) {
                Button("OK") { dismiss() }
            } message: { Text("Nothing was sent or saved.") }
        }
        .onAppear {
            guard baseline == nil else { return }
            name = page.owner ? "Owner" : ConsumerIdentity.name(for: client)
            if let range {
                context = range.lowerBound == range.upperBound ? "A Moment" : "A Range"
                start = timestamp(range.lowerBound)
                end = timestamp(range.upperBound)
            } else {
                start = timestamp(currentPosition ?? 0)
                end = start
            }
            baseline = draft
        }
    }

    private func timestamp(_ seconds: Double) -> String {
        let centiseconds = max(0, Int((seconds * 100).rounded(.down)))
        return "\(centiseconds / 6000):\(String(format: "%02d.%02d", centiseconds / 100 % 60, centiseconds % 100))"
    }

    private func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1, let seconds = Double(parts[0]), seconds.isFinite, seconds >= 0 { return seconds }
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
              let seconds = Double(parts[1]), seconds.isFinite, 0..<60 ~= seconds else { return nil }
        return Double(minutes) * 60 + seconds
    }

    private func submit() async {
        if page.preview { previewOnly = true; return }
        guard !working else { return }
        var first: Double?
        var last: Double?
        if reply == nil && context != "Whole Version" {
            guard let duration = version.duration, let seconds = parse(start), seconds <= duration else {
                failure = "Choose a start within this version."
                return
            }
            first = seconds
            if context == "A Range" {
                guard let end = parse(end), end >= seconds, end <= duration else {
                    failure = "Choose an end after the start within this version."
                    return
                }
                last = end
            }
        }
        working = true
        failure = nil
        defer { working = false }
        do {
            let input = FeedbackSubmission(browser: page.owner ? nil : ConsumerIdentity.browser(for: client),
                name: name, body: message, secret: ConsumerIdentity.secret(for: client),
                threadId: reply?.threadId ?? reply?.id, start: first, end: last)
            let _: NativeResult = try await client.postJSON("feedback/\(version.id)", body: input, query: page.scopeQuery)
            if !page.owner { ConsumerIdentity.setName(name, for: client) }
            onSave()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

struct DemoShareEditor: View {
    @Environment(\.dismiss) private var dismiss
    let client: NativeClient
    let page: DemoPage
    let link: DemoPage.Share?
    let onSave: () -> Void
    @State private var label = ""
    @State private var active = true
    @State private var download = false
    @State private var visibility = "onward"
    @State private var version = ""
    @State private var busy = false
    @State private var issue: String?
    @State private var discard = false
    @State private var delete = false

    private var versions: [DemoPage.Version] { page.versions.filter { $0.state == "ready" || $0.state == "missing" } }
    private var dirty: Bool {
        label != (link?.label ?? "") || active != (link?.active ?? true) ||
            download != (link?.download ?? false) || visibility != (link == nil ? "onward" : "keep") || !version.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Private label", text: $label)
                Picker("Versions", selection: $visibility) {
                    if link != nil { Text("Keep Current Access").tag("keep") }
                    Text("All Versions").tag("all")
                    Text("Starting Version and Later").tag("onward")
                    Text("One Version").tag("single")
                }
                if visibility == "onward" || visibility == "single" {
                    Picker("Version", selection: $version) {
                        Text(visibility == "single" ? "Select a Version" : "Most Recent Published").tag("")
                        ForEach(versions) { Text($0.name).tag($0.id) }
                    }
                }
                Toggle("Allow downloads", isOn: $download)
                if link != nil { Toggle("Link active", isOn: $active) }
                if link != nil { Button("Delete Link", role: .destructive) { delete = true } }
                if let issue { Text(issue).foregroundStyle(.red) }
                if busy { ProgressView() }
            }
            .navigationTitle(link == nil ? "New Share Link" : "Edit Share Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { discard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(link == nil ? "Create" : "Save") { Task { await save() } }
                        .disabled(busy || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (visibility == "single" && version.isEmpty))
                }
            }
            .interactiveDismissDisabled(dirty || busy)
            .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
            }
            .confirmationDialog("Delete \(link?.label ?? "this link")?", isPresented: $delete, titleVisibility: .visible) {
                Button("Delete Link", role: .destructive) { Task { await save(deleting: true) } }
            } message: {
                Text("This permanently removes the link, its feedback, activity and reupload requests.")
            }
        }
        .onAppear {
            label = link?.label ?? ""
            active = link?.active ?? true
            download = link?.download ?? false
            visibility = link == nil ? "onward" : "keep"
        }
    }

    private func save(deleting: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let fields = deleting ? ["intent": "delete-link", "link": link?.id ?? "", "confirm": "delete"] :
                ["intent": link == nil ? "create-link" : "link", "link": link?.id ?? "", "label": label,
                 "active": active ? "on" : "", "download": download ? "on" : "",
                 "visibility": visibility, "from": visibility == "keep" ? "unchanged" : version]
            let _: NativeResult = try await client.post("demo/\(page.track.id)", fields: fields)
            onSave()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct NativeDemoDownload: View {
    struct Details: Decodable {
        struct Format: Decodable { let bytes: Double?; let bitDepths: [Int]; let sampleRates: [Int] }
        let wav: Format?
        let flac: Format?
        let mp3: Format
        let original: Format
        let originalPreserved: Bool?
    }

    @Environment(\.dismiss) private var dismiss
    let client: NativeClient
    let page: DemoPage
    let version: DemoPage.Version
    @State private var details: Details?
    @State private var loadingDetails = true
    @State private var format = ""
    @State private var email = ""
    @FocusState private var emailFocused: Bool
    @State private var file: URL?
    @State private var issue: String?
    @State private var downloadProgress: NativeTransferProgress?
    @State private var previewOnly = false
    @State private var task: Task<Void, Never>?

    private var preparing: Bool { downloadProgress != nil }

    private var formats: [String] {
        let lossless = details.map { $0.wav != nil } ?? version.wavDownload
        return lossless ? ["wav", "flac", "mp3", "original"] : ["mp3", "original"]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(page.track.title).font(.headline)
                    Text(version.name).foregroundStyle(.secondary)
                    Label("Pre-release version. Do not share.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    Picker("Format", selection: $format) {
                        ForEach(formats, id: \.self) { Text(formatName($0)).tag($0) }
                    }
                    if format == "original" && details?.originalPreserved == false {
                        Text("The stored master is available. The resolution of the original upload cannot be recovered.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if format == "mp3" { LabeledContent("Bit rate", value: "320 kbps") }
                    if let estimate {
                        if let bytes = estimate.bytes, bytes > 0, bytes < Double(Int64.max) {
                            LabeledContent("Estimated size", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                        }
                        if let bits = estimate.bitDepths.first { LabeledContent("Bit depth", value: "\(bits)-bit") }
                        if let rate = estimate.sampleRates.first { LabeledContent("Sample rate", value: "\(rate.formatted()) Hz") }
                        if estimate.bytes == nil { Text("Size is available after preparation.").foregroundStyle(.secondary) }
                    } else if loadingDetails {
                        ProgressView("Checking file details…")
                    } else { Text("Format and size details are unavailable.").foregroundStyle(.secondary) }
                }
                if !page.owner {
                    Section {
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress).textContentType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($emailFocused)
                    } footer: {
                        Text("The demo’s owners can see the email address with this download request. Wavecase does not verify the address or send email.")
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .disabled(preparing)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let downloadProgress {
                    NativeTransferProgressView(progress: downloadProgress, transfer: .zipDownload)
                } else if let file {
                    ShareLink(item: file) {
                        Label("Save or Share ZIP", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding()
                    .background(.bar)
                }
            }
            .navigationTitle("Download Version")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(file == nil ? "Cancel" : "Done") { task?.cancel(); dismiss() }
                }
                if file == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Download") {
                            guard task == nil else { return }
                            emailFocused = false
                            task = Task { await download() }
                        }
                        .disabled(preparing || (!page.owner && !email.contains("@")))
                    }
                }
            }
            .interactiveDismissDisabled(preparing)
            .alert("Preview only", isPresented: $previewOnly) {
                Button("OK") { dismiss() }
            } message: { Text("Nothing was sent or saved.") }
        }
        .task {
            format = formats[0]
            defer { loadingDetails = false }
            if let loaded: Details = try? await client.get("media/\(version.id)", query: page.scopeQuery + [.init(name: "download-info", value: "1")]) {
                details = loaded
                if !formats.contains(format) { format = formats[0] }
            }
        }
        .onDisappear {
            task?.cancel()
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
    }

    private var estimate: Details.Format? {
        switch format {
        case "wav": details?.wav
        case "flac": details?.flac
        case "mp3": details?.mp3
        default: details?.original
        }
    }

    private func formatName(_ value: String) -> String {
        if value == "original" { return details?.originalPreserved == false ? "Stored Master" : "Original" }
        return value.uppercased()
    }

    private func download() async {
        defer { task = nil }
        if page.preview { previewOnly = true; return }
        downloadProgress = .preparing
        issue = nil
        defer { downloadProgress = nil }
        var fields = ["email": email, "format": format]
        if let share = page.share {
            fields["share"] = share
            fields["browser"] = ConsumerIdentity.browser(for: client).uuidString
            fields["session"] = DemoTelemetry.session(for: share, client: client).uuidString
        }
        do {
            let result = try await client.download("media/\(version.id)", fields: fields, query: page.scopeQuery) {
                downloadProgress = $0
            }
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: result.deletingLastPathComponent())
                return
            }
            file = result
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}

@MainActor
enum DemoTelemetry {
    private struct Session {
        let id: UUID
        var lastActivity: Date
    }

    private static let idlePeriod: TimeInterval = 30 * 60
    private static var sessions: [String: Session] = [:]

    static func session(for share: String, client: NativeClient) -> UUID {
        let key = client.installation.id + "/s/" + share
        let now = Date.now
        sessions = sessions.filter { now.timeIntervalSince($0.value.lastActivity) < idlePeriod }
        let session = sessions[key]?.id ?? UUID()
        sessions[key] = Session(id: session, lastActivity: now)
        return session
    }

    private struct Payload: Encodable, Sendable {
        let id: UUID
        let occurredAt: String
        let browser: UUID
        let session: UUID
        let name: String?
        let kind: String
        let position: Double
        var end: Double? = nil
    }

    static func recordVisit(_ share: String, client: NativeClient) async {
        let input = Payload(id: UUID(), occurredAt: Date.now.ISO8601Format(),
                            browser: ConsumerIdentity.browser(for: client), session: session(for: share, client: client),
                            name: listenerName(client), kind: "visit", position: 0)
        await send(input, path: "visits/\(share)", client: client)
    }

    static func record(_ event: WavecasePlayback.Event, using client: NativeClient) async {
        guard event.item.installation == client.installation.origin,
              event.item.source.path.hasPrefix("/api/native/v1/media/"),
              let items = URLComponents(url: event.item.source, resolvingAgainstBaseURL: false)?.queryItems,
              !items.contains(where: { $0.name == "preview" && $0.value == "1" }),
              let share = items.first(where: { $0.name == "share" })?.value else { return }
        let input = Payload(id: event.id, occurredAt: event.occurredAt.ISO8601Format(),
                            browser: ConsumerIdentity.browser(for: client), session: session(for: share, client: client),
                            name: listenerName(client), kind: event.kind.rawValue,
                            position: event.position, end: event.end)
        await send(input, path: "events/\(event.item.id)", client: client, query: [.init(name: "share", value: share)])
    }

    private static func listenerName(_ client: NativeClient) -> String? {
        let value = ConsumerIdentity.name(for: client)
        return value.isEmpty ? nil : value
    }

    private static func send(_ input: Payload, path: String, client: NativeClient, query: [URLQueryItem] = []) async {
        for delay: Duration in [.zero, .milliseconds(500), .seconds(2)] {
            do {
                try await Task.sleep(for: delay)
                try await client.submitJSON(path, body: input, query: query)
                return
            } catch let error as URLError where error.code != .cancelled {
                continue
            } catch ConnectionError.http(let code, _) where (500...599).contains(code) || code == 429 {
                continue
            } catch { return }
        }
    }
}
