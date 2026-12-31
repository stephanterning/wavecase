import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct WavecasePlayerControls: View {
    enum Layout {
        case standard
        case demo(download: (() -> Void)?)
    }

    let player: WavecasePlayback
    var representedItem: WavecaseAudioItem? = nil
    var onDownload: (() -> Void)? = nil
    var layout: Layout = .standard
    @State private var preview: Double?

    private var representsPlayback: Bool {
        guard let representedItem else { return player.item != nil }
        return player.item?.sameSource(as: representedItem) == true
    }

    private var representedDuration: Double {
        let seconds = representsPlayback ? player.duration : representedItem?.duration ?? 0
        return seconds.isFinite ? max(0, seconds) : 0
    }

    private var position: Double { representsPlayback ? player.displayedPosition : 0 }
    private var playing: Bool { representsPlayback && player.isPlaying }
    private var preparingRepresentedItem: Bool {
        representedItem.map { player.loadingItem?.sameSource(as: $0) == true } ?? false
    }
    private var playbackButtonLabel: String {
        if preparingRepresentedItem && !representsPlayback { return "Cancel loading" }
        return playing ? "Pause" : "Play"
    }
    private var playbackButtonSymbol: String {
        if preparingRepresentedItem && !representsPlayback { return "xmark" }
        return playing ? "pause.fill" : "play.fill"
    }
    private var hasRelevantError: Bool {
        guard let representedItem else { return true }
        return player.errorItem?.sameSource(as: representedItem) == true
    }

    private var isDemo: Bool {
        if case .demo = layout { return true }
        return false
    }

    var body: some View {
        VStack(spacing: isDemo ? 4 : 10) {
            VStack(spacing: 0) {
                PlaybackPositionSlider(
                    duration: representedDuration, position: position, preciseSeeking: isDemo,
                    onPreview: { preview = $0 }, onCommit: commit
                )
                .frame(minHeight: 44)
                .id(representedItem?.source ?? player.item?.source)

                if !isDemo { timelineLabels }
            }
            switch layout {
            case .standard:
                standardTransport
            case let .demo(download):
                demoTransport(download: download)
            }
            if isPreparing {
                ProgressView(player.isBuffering ? "Buffering…" : "Preparing audio…")
                    .font(.footnote)
            }
            if let error = player.error, hasRelevantError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: representedItem?.source) { preview = nil }
        .onChange(of: player.item?.source) { preview = nil }
    }

    private var timelineLabels: some View {
        let elapsed = preview ?? position
        let remaining = ceil(max(0, representedDuration - elapsed))
        return LabeledContent {
            Text("−\(wavecasePlaybackTime(remaining))")
        } label: {
            Text(wavecasePlaybackTime(elapsed))
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private var standardTransport: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                backwardButton
                transportButtons
                forwardButton
                repeatButton
                downloadButton
                audioOutput
            }
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    transportButtons
                    repeatButton
                    downloadButton
                }
                HStack(spacing: 8) {
                    backwardButton
                    forwardButton
                    audioOutput
                }
            }
        }
    }

    private func demoTransport(download: (() -> Void)?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                playButton(compact: true)
                compactTimeReadout.fixedSize()
                Spacer(minLength: 0)
                demoActions(download: download)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    playButton(compact: true)
                    Spacer(minLength: 0)
                    demoActions(download: download)
                }
                compactTimeReadout
            }
        }
    }

    private var compactTimeReadout: some View {
        Text("\(wavecasePlaybackTime(preview ?? position)) / \(wavecasePlaybackTime(representedDuration))")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func demoActions(download: (() -> Void)?) -> some View {
        repeatButton
        if let download {
            playbackButton("Download Version", image: "tray.and.arrow.down", action: download)
        }
    }

    @ViewBuilder
    private var transportButtons: some View {
        if representsPlayback, player.hasPrevious {
            playbackButton("Previous track", image: "backward.end.fill", action: player.previous)
        }
        playButton(compact: false)
        if representsPlayback, player.hasNext {
            playbackButton("Next track", image: "forward.end.fill", action: player.next)
        }
    }

    private func playButton(compact: Bool) -> some View {
        Button {
            if representsPlayback { player.togglePlayback() }
            else if preparingRepresentedItem { player.cancelPreparation() }
            else if let representedItem { player.play(representedItem) }
        } label: {
            Label(playbackButtonLabel, systemImage: playbackButtonSymbol)
                .labelStyle(.iconOnly)
                .font(compact ? .title3.weight(.semibold) : nil)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.circle)
        .disabled(!representsPlayback && representedItem == nil)
    }

    private var backwardButton: some View {
        playbackButton("Back 15 seconds", image: "gobackward.15") { commit(max(0, position - 15)) }
            .disabled(representedDuration <= 0)
    }

    private var forwardButton: some View {
        playbackButton("Forward 15 seconds", image: "goforward.15") { commit(min(representedDuration, position + 15)) }
            .disabled(representedDuration <= 0)
    }

    private var repeatButton: some View {
        WavecaseRepeatButton(player: player)
    }

    private var audioOutput: some View {
        AudioRoutePicker()
            .frame(width: 44, height: 44)
    }

    @ViewBuilder
    private var downloadButton: some View {
        if let onDownload {
            playbackButton("Download Version", image: "tray.and.arrow.down", action: onDownload)
        }
    }

    private var isPreparing: Bool {
        guard let representedItem else { return player.loadingItem != nil || player.isBuffering }
        return player.loadingItem?.sameSource(as: representedItem) == true || (representsPlayback && player.isBuffering)
    }

    private func commit(_ seconds: Double) {
        if representsPlayback { player.seek(to: seconds) }
        else if let representedItem { player.switchVersion(to: representedItem, at: seconds) }
    }

    private func playbackButton(_ title: String, image: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: image)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }
}

/// UIKit distinguishes a released slider from a touch cancelled by the system.
/// VoiceOver and keyboard adjustments go through the same native control.
private struct PlaybackPositionSlider: UIViewRepresentable {
    let duration: Double
    let position: Double
    let preciseSeeking: Bool
    let onPreview: (Double?) -> Void
    let onCommit: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.sliderStyle = .thumbless
        slider.minimumTrackTintColor = .secondaryLabel
        slider.isContinuous = true
        slider.accessibilityLabel = preciseSeeking ? "Precise playback position" : "Playback position"
        if preciseSeeking {
            slider.accessibilityHint = "Seeks without opening feedback. Use the waveform to mark a moment for feedback."
        }
        slider.accessibilityIdentifier = "playback.position"
        slider.addTarget(context.coordinator, action: #selector(Coordinator.begin(_:)), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.change(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.commit(_:)), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(context.coordinator, action: #selector(Coordinator.cancel(_:)), for: .touchCancel)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        slider.isEnabled = duration > 0 && context.environment.isEnabled
        if !coordinator.tracking {
            slider.value = duration > 0 ? Float(min(1, max(0, position / duration))) : 0
        }
        coordinator.updateValueLabel(slider)
    }

    @MainActor
    final class Coordinator: NSObject {
        var owner: PlaybackPositionSlider
        var tracking = false
        private var changed = false

        init(owner: PlaybackPositionSlider) { self.owner = owner }

        @objc func begin(_ slider: UISlider) {
            tracking = true
            changed = false
            owner.onPreview(seconds(slider))
        }

        @objc func change(_ slider: UISlider) {
            updateValueLabel(slider)
            if tracking {
                changed = true
                owner.onPreview(seconds(slider))
            } else {
                owner.onCommit(seconds(slider))
            }
        }

        @objc func commit(_ slider: UISlider) {
            guard tracking else { return }
            tracking = false
            owner.onPreview(nil)
            if changed { owner.onCommit(seconds(slider)) }
        }

        @objc func cancel(_ slider: UISlider) {
            tracking = false
            changed = false
            owner.onPreview(nil)
            slider.value = owner.duration > 0 ? Float(min(1, max(0, owner.position / owner.duration))) : 0
            updateValueLabel(slider)
        }

        func updateValueLabel(_ slider: UISlider) {
            slider.accessibilityValue = "\(wavecasePlaybackTime(seconds(slider))) of \(wavecasePlaybackTime(owner.duration))"
            #if DEBUG && targetEnvironment(simulator)
            // The UI test runner can't read the app's Now Playing center directly.
            if ProcessInfo.processInfo.environment["WAVECASE_QA_NOW_PLAYING"] == "1",
               let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
               let time = info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double,
               let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double {
                slider.accessibilityValue?.append(", Now Playing: \(time) at \(rate)")
            }
            #endif
        }

        private func seconds(_ slider: UISlider) -> Double { Double(slider.value) * owner.duration }
    }
}

private struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.accessibilityIdentifier = "playback.output"
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct WavecaseRepeatButton: View {
    @Bindable var player: WavecasePlayback

    var body: some View {
        Toggle(isOn: $player.repeatOne) {
            Label("Repeat track", systemImage: player.repeatOne ? "repeat.1" : "repeat")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .toggleStyle(.button)
        .accessibilityValue(player.repeatOne ? Text("On") : Text("Off"))
    }
}

struct WavecaseMiniPlayer: View {
    let player: WavecasePlayback
    var open: () -> Void = {}
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let item = player.item {
            let status = player.isBuffering ? "Buffering…" : player.error
            let subtitle = item.version ?? (item.artist.isEmpty ? nil : item.artist)
            let time = "\(wavecasePlaybackTime(player.displayedPosition)) of \(wavecasePlaybackTime(player.duration))"
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Button(action: open) {
                        HStack(spacing: 10) {
                            if let artwork = player.artwork, !typeSize.isAccessibilitySize {
                                Image(uiImage: artwork)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 34, height: 34)
                                    .clipShape(.rect(cornerRadius: 6))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(typeSize.isAccessibilitySize ? status ?? item.title : item.title)
                                    .font(.subheadline.weight(.semibold))
                                if !typeSize.isAccessibilitySize, let detail = status ?? subtitle {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel([item.title, subtitle].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityHint("Opens Now Playing")
                    .accessibilityValue([status, time].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityAction(named: "Back 15 seconds") { player.step(by: -15) }
                    .accessibilityAction(named: "Forward 15 seconds") { player.step(by: 15) }
                    .accessibilityIdentifier("now-playing-item")
                    Button(player.isPlaying ? "Pause" : "Play",
                           systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                           action: player.togglePlayback)
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .buttonStyle(.borderless)
                    if placement != .inline && !typeSize.isAccessibilitySize {
                        if player.hasNext {
                            Button("Next track", systemImage: "forward.end.fill", action: player.next)
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .buttonStyle(.borderless)
                        }
                        WavecaseRepeatButton(player: player)
                    }
                }
                if placement != .inline && player.duration > 0 {
                    ProgressView(value: min(1, max(0, player.displayedPosition / player.duration)))
                        .progressViewStyle(.linear)
                        .tint(Color.secondary)
                        .padding(.bottom, 3)
                        .accessibilityHidden(true)
                        .transaction { $0.animation = nil }
                }
            }
            .padding(.horizontal, 12)
        } else if let loading = player.loadingItem {
            HStack(spacing: 10) {
                ProgressView().accessibilityLabel("Preparing audio")
                Text(loading.title)
                    .font(.subheadline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel loading", systemImage: "xmark", action: player.cancelPreparation)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
        }
    }
}

struct WavecaseNowPlaying: View {
    private struct Download: Identifiable {
        let page: DemoPage
        let version: DemoPage.Version
        var id: String { version.id }
    }

    let player: WavecasePlayback
    var client: NativeClient?
    var openDemo: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var demo: DemoPage?
    @State private var download: Download?

    var body: some View {
        NavigationStack {
            if let item = player.item {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Group {
                            if let artwork = player.artwork {
                                Image(uiImage: artwork).resizable().scaledToFit()
                            } else {
                                Rectangle().fill(.quaternary)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay { Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.secondary) }
                            }
                        }
                                .frame(maxWidth: 280)
                                .clipShape(.rect(cornerRadius: 14))
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.title2.bold())
                            if !item.artist.isEmpty { Text(item.artist).foregroundStyle(.secondary) }
                            if let version = item.version { Text(version).font(.subheadline).foregroundStyle(.secondary) }
                        }
                        WavecasePlayerControls(player: player, onDownload: downloadAction(for: item))
                        if let client, let demo, demo.versions.count > 1 {
                            DisclosureGroup("Compare Versions") {
                                ForEach(demo.versions) { version in
                                    let target = demo.item(version, client: client)
                                    let status = target.sameSource(as: item) ? "Selected"
                                        : (version.ready ? version.status.capitalized : "Audio unavailable")
                                    Button {
                                        player.switchVersion(to: target)
                                    } label: {
                                        LabeledContent(version.name, value: status)
                                            .frame(minHeight: 44)
                                    }
                                    .accessibilityAddTraits(target.sameSource(as: item) ? .isSelected : [])
                                    .disabled(!version.ready)
                                }
                            }
                        }
                        if !player.upcomingTracks.isEmpty {
                            DisclosureGroup("Up Next") {
                                ForEach(player.upcomingTracks) { track in
                                    Button {
                                        player.playQueuedTrack(track.id)
                                    } label: {
                                        LabeledContent(track.title, value: track.duration.map(wavecasePlaybackTime) ?? "")
                                            .frame(minHeight: 44)
                                    }
                                }
                            }
                        }
                        if let id = item.workspaceDemoID, let openDemo {
                            Button("Open Demo", systemImage: "waveform") {
                                dismiss()
                                openDemo(id)
                            }
                        }
                    }
                    .frame(maxWidth: 460)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .navigationTitle("Now Playing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            } else {
                ContentUnavailableView("Nothing Playing", systemImage: "music.note",
                                       description: player.error.map { Text($0) })
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            }
        }
        .task(id: player.item?.source) { await loadDemo() }
        .sheet(item: $download) { value in
            if let client { NativeDemoDownload(client: client, page: value.page, version: value.version) }
        }
    }

    private func downloadAction(for item: WavecaseAudioItem) -> (() -> Void)? {
        guard let client, let demo,
              let version = demo.versions.first(where: { $0.canDownload && demo.item($0, client: client).sameSource(as: item) })
        else { return nil }
        return { download = Download(page: demo, version: version) }
    }

    private func loadDemo() async {
        guard let client, let item = player.item, item.source.path.hasPrefix("/api/native/v1/media/"),
              item.installation == client.installation.origin, item.authorization == client.authorization
        else { demo = nil; return }
        if demo?.versions.contains(where: { demo?.item($0, client: client).sameSource(as: item) == true }) != true { demo = nil }
        let query = URLComponents(url: item.source, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let preview = query.filter { $0.name == "preview" }
        let path: String
        if let share = query.first(where: { $0.name == "share" })?.value {
            path = "share/\(share)"
        } else if let id = item.workspaceDemoID {
            path = "demo/\(id)"
        } else {
            return
        }
        let loaded: DemoPage? = try? await client.get(path, query: preview)
        if !Task.isCancelled { demo = loaded }
    }
}

func wavecasePlaybackTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let total = Int(seconds)
    return "\(total / 60):" + String(format: "%02d", total % 60)
}
