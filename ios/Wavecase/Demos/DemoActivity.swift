import SwiftUI
import Charts

struct DemoActivityView: View {
    private struct Report: Decodable {
        struct Version: Decodable, Identifiable {
            let id: String
            let name: String
            let duration: Double?
        }
        let links: [DemoPage.Share]
        let versions: [Version]
        let events: [Row]
    }

    private struct Row: Decodable, Identifiable {
        struct Event: Decodable {
            let id: String
            let versionId: String?
            let linkId: String
            let browser: String
            let session: String
            let name: String?
            let kind: String
            let position: Double?
            let end: Double?
            let context: [String: String?]?
            let createdAt: String

            func contextValue(_ key: String) -> String? {
                guard let context else { return nil }
                return context[key] ?? nil
            }
        }
        let event: Event
        let label: String
        let version: String?
        var id: String { event.id }
    }

    let client: NativeClient
    let trackID: String
    @State private var report: Report?
    @State private var link: String
    @State private var browser = ""
    @State private var version = ""
    @State private var period = 30
    @State private var issue: String?
    @State private var confirm = false

    init(client: NativeClient, trackID: String, link: String? = nil) {
        self.client = client
        self.trackID = trackID
        _link = State(initialValue: link ?? "")
    }

    private var browserOptions: [(id: String, label: String)] {
        let linkRows = report?.events.filter { link.isEmpty || $0.event.linkId == link } ?? []
        return Dictionary(grouping: linkRows, by: \.event.browser).map { id, matches in
            let name = matches.lazy.compactMap(\.event.name).first { !$0.isEmpty }
            return (id, name ?? "Browser \(id.prefix(8))")
        }.sorted { ($0.label, $0.id) < ($1.label, $1.id) }
    }

    private var rows: [Row] {
        let since = Date.now.addingTimeInterval(-Double(period) * 86_400)
        return report?.events.filter {
            (link.isEmpty || $0.event.linkId == link) &&
            (browser.isEmpty || $0.event.browser == browser) &&
            (version.isEmpty || $0.event.versionId == version) &&
            (period == 0 || wavecaseDate($0.event.createdAt).map { $0 >= since } == true)
        } ?? []
    }

    var body: some View {
        List {
            if let report {
                Section("Scope") {
                    ActivityPeriodPicker("Period", selection: $period, week: 7, month: 30,
                                         all: 0, identifier: "demo-activity-period")
                    Picker("Share link", selection: $link) {
                        Text("All Links").tag("")
                        ForEach(report.links) { Text($0.active ? $0.label : "\($0.label) · Disabled").tag($0.id) }
                    }
                    Picker("Listener browser", selection: $browser) {
                        Text("All Browsers").tag("")
                        ForEach(browserOptions, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    Picker("Version", selection: $version) {
                        Text("All Versions").tag("")
                        ForEach(report.versions) { Text($0.name).tag($0.id) }
                    }
                }
                summary
                if link.isEmpty, !report.links.isEmpty {
                    Section("Share Links") {
                        ForEach(report.links) { item in
                            let activity = rows.filter { $0.event.linkId == item.id }
                            Button {
                                link = item.id
                            } label: {
                                LabeledContent(item.active ? item.label : "\(item.label) · Disabled",
                                               value: "\(activity.count(where: { $0.event.kind == "play" })) plays")
                            }
                        }
                    }
                }
                ForEach(report.versions.filter { version.isEmpty || version == $0.id }) { version in
                    if let duration = version.duration, duration > 0 {
                        Section(version.name) {
                            CoverageChart(duration: duration, intervals: rows.compactMap {
                                guard $0.event.versionId == version.id, $0.event.kind == "interval",
                                      let start = $0.event.position, let end = $0.event.end, start < end
                                else { return nil }
                                return start...end
                            })
                        }
                    }
                }
                downloads
                listeners
                Section {
                    Text("Times are shown in UTC. Browser identities, names and locations are unverified. Download requests count transfers started.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if issue == nil {
                ProgressView("Loading activity…")
            }
            if let issue {
                Text(issue).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
        }
        .navigationTitle("Listening Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if report != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Clear Listening Activity", systemImage: "trash", role: .destructive) { confirm = true }
                    } label: { Label("Activity options", systemImage: "ellipsis.circle") }
                }
            }
        }
        .confirmationDialog("Clear listening activity?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Clear Activity", role: .destructive) {
                Task {
                    do {
                        let _: NativeResult = try await client.post("demo/\(trackID)", fields: ["intent": "clear-analytics"])
                        await load()
                    } catch { issue = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Remove every visit, play, listening interval and download request for this demo. Feedback and share links remain.") }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: link) {
            if !browserOptions.contains(where: { $0.id == browser }) { browser = "" }
        }
    }

    private var summary: some View {
        Section("Summary") {
            if rows.isEmpty { Text("No recorded activity in this selection.").foregroundStyle(.secondary) }
            LabeledContent("Visits", value: rows.count(where: { $0.event.kind == "visit" }).formatted())
            LabeledContent("Plays", value: rows.count(where: { $0.event.kind == "play" }).formatted())
            LabeledContent("Browsers", value: Set(rows.map(\.event.browser)).count.formatted())
            let listening = rows.reduce(0.0) { total, row in
                guard row.event.kind == "interval", let start = row.event.position, let end = row.event.end else { return total }
                return total + max(0, end - start)
            }
            LabeledContent("Listening time", value: elapsedText(listening))
            LabeledContent("Download requests", value: rows.count(where: { $0.event.kind == "download-started" }).formatted())
            if let oldest = rows.last { LabeledContent("First activity", value: Self.utc(oldest.event.createdAt)) }
            if let latest = rows.first { LabeledContent("Latest activity", value: Self.utc(latest.event.createdAt)) }
        }
    }

    private var downloads: some View {
        Section("Download Requests") {
            ForEach(rows.filter { $0.event.kind == "download-started" }) { row in
                let email = row.event.contextValue("email") ?? row.event.name ?? "Unknown email"
                let summary = [row.version, row.event.contextValue("format"), row.label]
                    .compactMap { $0 }.joined(separator: " · ")
                NavigationLink {
                    List {
                        Section("Download Request") {
                            LabeledContent("Email", value: email)
                            LabeledContent("Name", value: row.event.name ?? "Unknown")
                            LabeledContent("Share link", value: row.label)
                            LabeledContent("Version", value: row.version ?? "Unknown")
                            LabeledContent("Format", value: row.event.contextValue("format")?.uppercased() ?? "Unknown")
                            LabeledContent("Time (UTC)", value: Self.utc(row.event.createdAt))
                        }
                        visitorContext(row.event)
                    }.navigationTitle("Download Request")
                } label: {
                    VStack(alignment: .leading) {
                        Text(email)
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                        Text(Self.utc(row.event.createdAt)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var listeners: some View {
        Section("Listener Activity") {
            let visitors = Dictionary(grouping: rows, by: { $0.event.linkId + ":" + $0.event.browser })
            ForEach(visitors.keys.sorted(), id: \.self) { id in
                if let items = visitors[id], let latest = items.first {
                    NavigationLink {
                        List {
                            visitorContext(latest.event)
                            let sessions = Dictionary(grouping: items, by: \.event.session)
                            let ordered = sessions.values.sorted { ($0.first?.event.createdAt ?? "") > ($1.first?.event.createdAt ?? "") }
                            ForEach(ordered, id: \.first?.event.session) { session in
                                Section {
                                    ForEach(session.reversed()) { row in
                                        VStack(alignment: .leading) {
                                            Text(row.event.kind.replacingOccurrences(of: "-", with: " ").capitalized)
                                            Text([row.version, row.event.position.map(elapsedText), Self.utc(row.event.createdAt)].compactMap { $0 }.joined(separator: " · "))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                } header: {
                                    Text(session.last.map { "Session · \(Self.utc($0.event.createdAt))" } ?? "Session")
                                }
                            }
                        }
                        .navigationTitle(latest.event.name ?? "Listener")
                    } label: {
                        LabeledContent(latest.event.name?.isEmpty == false ? latest.event.name! : "Listener",
                                       value: latest.label)
                    }
                }
            }
        }
    }

    private func visitorContext(_ event: Row.Event) -> some View {
        Section("Context") {
            ForEach([("IP address", "ip"), ("Country", "country"), ("Approximate city", "city"),
                     ("Device", "device"), ("Model", "deviceModel"), ("Operating system", "os"),
                     ("OS version", "osVersion"), ("Browser", "browser"), ("Browser version", "browserVersion"),
                     ("Referring website", "referrer")], id: \.1) { label, key in
                LabeledContent(label, value: event.contextValue(key) ?? "Unknown")
            }
        }
    }

    private static func utc(_ timestamp: String) -> String {
        guard let date = wavecaseDate(timestamp) else { return "Unknown" }
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .medium
        format.timeZone = TimeZone(secondsFromGMT: 0)
        return format.string(from: date) + " UTC"
    }

    private func load() async {
        do {
            let loaded: Report = try await client.get("activity/\(trackID)")
            report = loaded
            if !loaded.links.contains(where: { $0.id == link }) { link = "" }
            if !browserOptions.contains(where: { $0.id == browser }) { browser = "" }
            issue = nil
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}

struct ActivityPeriodPicker<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let week: Value
    let month: Value
    let all: Value
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var minimumSegmentWidth = 250.0
    @State private var narrow = false

    init(_ title: LocalizedStringKey, selection: Binding<Value>, week: Value, month: Value, all: Value, identifier: String) {
        self.title = title
        _selection = selection
        self.week = week
        self.month = month
        self.all = all
        self.identifier = identifier
    }

    var body: some View {
        let minimumWidth = minimumSegmentWidth
        Group {
            if narrow || typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
                    .accessibilityIdentifier(identifier)
            } else {
                picker.pickerStyle(.segmented)
                    .accessibilityIdentifier(identifier)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width < minimumWidth } action: { narrow = $0 }
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            Text("7 Days").tag(week)
            Text("30 Days").tag(month)
            Text("All Time").tag(all)
        }
    }
}

private struct CoverageChart: View {
    let duration: Double
    let intervals: [ClosedRange<Double>]
    private static let bucketCount = 26
    @State private var selection = 0

    private var sliderSelection: Binding<Double> {
        Binding(get: { Double(selection) }, set: select)
    }

    private var chartSelection: Binding<Double?> {
        Binding(get: { Double(selection) }, set: { value in
            if let value { select(value) }
        })
    }

    private func select(_ value: Double) {
        guard value.isFinite else { return }
        selection = Int(min(Double(Self.bucketCount - 1), max(0, value.rounded())))
    }

    private var buckets: [Int] {
        (0..<Self.bucketCount).map { index in
            let start = time(at: index)
            let end = time(at: index + 1)
            return intervals.count { $0.lowerBound < end && $0.upperBound > start }
        }
    }

    private var uniqueDuration: Double {
        var end = 0.0
        var total = 0.0
        for interval in intervals.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            total += max(0, min(interval.upperBound, duration) - max(interval.lowerBound, end))
            end = max(end, interval.upperBound)
        }
        return max(0, total)
    }

    var body: some View {
        let counts = buckets
        let selectedInterval = interval(selection, count: counts[selection])
        VStack(alignment: .leading) {
            Text("\(elapsedText(uniqueDuration)) of \(elapsedText(duration)) reached").font(.subheadline)
            Chart {
                ForEach(counts.indices, id: \.self) { index in
                    BarMark(x: .value("Interval", Double(index)), y: .value("Playback passes", counts[index]))
                        .foregroundStyle(index == selection ? Color.accentColor : Color.accentColor.opacity(0.35))
                }
                RuleMark(x: .value("Selected interval", Double(selection)))
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            .chartXScale(domain: -0.5...(Double(Self.bucketCount) - 0.5))
            .chartXSelection(value: chartSelection)
            .chartGesture { proxy in
                SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 75)
            .accessibilityHidden(true)
            Slider(value: sliderSelection, in: 0...Double(Self.bucketCount - 1), step: 1)
                .accessibilityLabel("Inspect listening interval")
                .accessibilityValue(selectedInterval)
                .accessibilityIdentifier("demo-coverage-slider")
            Text(selectedInterval)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("demo-coverage-interval")
        }
    }

    private func interval(_ index: Int, count: Int) -> String {
        let start = elapsedText(time(at: index))
        let end = elapsedText(time(at: index + 1))
        return "\(start)–\(end) · \(count) observed playback passes"
    }

    private func time(at boundary: Int) -> Double {
        duration * Double(boundary) / Double(Self.bucketCount)
    }
}
