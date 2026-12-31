import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

@MainActor
@Observable
final class WavecasePlayback {
    struct Event: Sendable {
        enum Kind: String, Sendable {
            case play, interval, seek, pause, ended
            case versionChanged = "version-changed"
        }

        let kind: Kind
        let item: WavecaseAudioItem
        let position: Double
        let end: Double?
        let id = UUID()
        let occurredAt = Date()
    }

    private(set) var item: WavecaseAudioItem?
    private(set) var loadingItem: WavecaseAudioItem?
    private(set) var isPlaying = false
    var isBuffering: Bool { resuming != nil }
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    private(set) var error: String?
    private(set) var errorItem: WavecaseAudioItem?
    private(set) var artwork: UIImage?
    private(set) var hasPrevious = false
    private(set) var hasNext = false
    var repeatOne = UserDefaults.standard.bool(forKey: "wavecase.repeatOne") {
        didSet {
            UserDefaults.standard.set(repeatOne, forKey: "wavecase.repeatOne")
            applyRepeat()
        }
    }

    @ObservationIgnored var eventHandler: ((Event) -> Void)?
    @ObservationIgnored var accessLostHandler: ((WavecaseAudioItem) -> Void)?

    // Retain at most the audible source and one candidate or recent version.
    // A failed candidate leaves the installed player and queue available.
    @ObservationIgnored private var current: PreparedAudio?
    @ObservationIgnored private var recent: (item: WavecaseAudioItem, audio: PreparedAudio)?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var transitionID = UUID()
    @ObservationIgnored private var preparing: PreparedAudio?
    @ObservationIgnored private var pictureLoad: Task<Void, Never>?
    @ObservationIgnored private var accessCheck: Task<Void, Never>?
    private var resuming: Task<Void, Never>?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var seekID = UUID()
    private var seekTarget: Double?
    var displayedPosition: Double { seekTarget ?? elapsed }
    @ObservationIgnored private var queue: ReleaseQueue?
    @ObservationIgnored private var endReached = false
    @ObservationIgnored private var retryTransition: (() -> Void)?
    @ObservationIgnored private var needsReload = false
    // Audio session changes can block. Serialize activation and deactivation
    // off the UI and resource-loading queues, including on iOS 26.
    private let sessionQueue = DispatchQueue(label: "Wavecase.AudioSession", qos: .userInitiated)
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var firstAudibleStart = true
    @ObservationIgnored private var audibleStartPosition = 0.0
    @ObservationIgnored private var intervalStart: Double?
    @ObservationIgnored private var lastAudiblePosition: Double?
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var interruptions: [NSObjectProtocol] = []
    @ObservationIgnored private var commands: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var lastPublishedRate: Double?

    func play(_ item: WavecaseAudioItem, at seconds: Double? = nil) {
        if let installed = self.item, item.sameSource(as: installed) {
            refreshMetadata(from: item)
            cancelTransition()
            if let seconds {
                isPlaying = true
                seek(to: seconds, resumeAfter: true)
            } else {
                resume()
            }
            return
        }
        prepare(item, at: seconds ?? 0, switchingVersion: false, newQueue: nil, playing: true)
    }

    func playQueue(
        _ items: [WavecaseAudioItem], startingAt index: Int = 0,
        onPlay: ((WavecaseAudioItem) -> Void)? = nil
    ) {
        guard items.indices.contains(index) else { return }
        let selected = items[index]
        let playable = items[index...].prefix { $0.sharesScope(with: selected) }
        prepare(selected, at: 0, switchingVersion: false, newQueue: ReleaseQueue(items: Array(playable), onPlay: onPlay), playing: true)
    }

    func refreshMetadata(from updated: WavecaseAudioItem) {
        guard let item, item.sameSource(as: updated), item != updated else { return }
        self.item = updated
        if item.artwork != updated.artwork {
            pictureLoad?.cancel()
            artwork = nil
            loadArtwork(for: updated)
        }
        publishNowPlaying()
    }

    func switchVersion(to item: WavecaseAudioItem, at seconds: Double? = nil) {
        if let installed = self.item, item.sameSource(as: installed) {
            if loadingItem != nil { cancelPreparation() }
            if let seconds { seek(to: seconds) }
            return
        }
        let fromSameDemo = self.item.map { item.sharesScope(with: $0) } ?? false
        let requestedPendingSource = loadingItem?.sharesScope(with: item) == true
        prepare(
            item, at: seconds, switchingVersion: fromSameDemo,
            newQueue: nil, playing: (fromSameDemo || requestedPendingSource) && isPlaying
        )
    }

    func togglePlayback() {
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        resumeAfterInterruption = false
        if loadingItem != nil && (current == nil || endReached) {
            isPlaying = true
            return
        }
        if let retryTransition {
            retryTransition()
            return
        }
        guard let current, let item else {
            if loadingItem != nil { isPlaying = true }
            return
        }
        if endReached, let queue {
            playQueue(queue.items, onPlay: queue.onPlay)
            return
        }
        if needsReload {
            prepare(item, at: endReached ? 0 : elapsed, switchingVersion: false, newQueue: queue, playing: true)
            return
        }
        if endReached {
            isPlaying = true
            firstAudibleStart = true
            seek(to: 0, resumeAfter: true)
            return
        }
        if current.player.timeControlStatus == .playing || resuming != nil { return }
        error = nil
        errorItem = nil
        isPlaying = true
        resume(current, item: item, afterStall: false)
    }

    private func resume(_ audio: PreparedAudio, item: WavecaseAudioItem, afterStall: Bool) {
        resuming = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { resuming = nil } }
            do {
                if !afterStall { try await audio.resource.revalidate() }
                try Task.checkCancellation()
                try await audio.waitForBuffer(at: elapsed, afterStall: afterStall)
                guard !Task.isCancelled, current === audio, isPlaying else { return }
                if !audioSessionActive {
                    await activateAudioSession(for: item)
                    guard !Task.isCancelled, current === audio, isPlaying else { return }
                }
                // A delayed pause can leave the media clock past the last
                // delivered sample. Resume at the confirmed playhead instead.
                if audio.player.currentTime().seconds > elapsed + 0.25, audio.hasBufferedAudio(at: elapsed) {
                    audio.start(atPreparedPosition: elapsed)
                } else {
                    audio.player.play()
                }
                publishNowPlaying()
            } catch {
                guard !Task.isCancelled, current === audio else { return }
                if case let AudioResource.Failure.accessLost(session) = error {
                    learnedAccessLoss(for: item, session: session)
                } else if afterStall {
                    playbackFailed(for: audio)
                } else {
                    isPlaying = false
                    self.error = "Audio could not resume. Check the connection and try again."
                    errorItem = item
                    publishNowPlaying()
                    releaseSessionIfIdleInBackground()
                }
            }
        }
    }

    func cancelPreparation() {
        guard loadingItem != nil else { return }
        cancelTransition()
        isPlaying = current.map { $0.player.timeControlStatus != .paused || resuming != nil } ?? false
        if current == nil { unregisterSystemPlayback() }
    }

    func pause() {
        resumeAfterInterruption = false
        pause(record: true)
    }

    func seek(to seconds: Double) { seek(to: seconds, resumeAfter: false) }

    func step(by seconds: Double) { seek(to: (seekTarget ?? elapsed) + seconds) }

    func previous() { advanceQueue(by: -1, automatic: false) }
    func next() { advanceQueue(by: 1, automatic: false) }

    var upcomingTracks: [WavecaseAudioItem] {
        guard let queue else { return [] }
        return Array(queue.items.dropFirst(queue.index + 1))
    }

    func playQueuedTrack(_ id: String) {
        guard var queue, let index = queue.items.firstIndex(where: { $0.id == id }), index > queue.index else { return }
        queue.index = index
        prepare(queue.items[index], at: 0, switchingVersion: false, newQueue: queue, playing: true)
    }

    func stop() {
        stopPlayback()
        error = nil
        errorItem = nil
    }

    private func prepare(
        _ candidate: WavecaseAudioItem,
        at position: Double?,
        switchingVersion: Bool,
        newQueue: ReleaseQueue?,
        playing: Bool
    ) {
        cancelTransition()
        observeAudioSession()
        resumeAfterInterruption = false
        retryTransition = nil
        let id = transitionID
        loadingItem = candidate
        isPlaying = playing
        error = nil
        errorItem = nil
        transition = Task { [weak self] in
            guard let self else { return }
            var prepared: PreparedAudio?
            do {
                let audio = try await prepareAudio(candidate, retainCandidate: { audio in
                    prepared = audio
                    preparing = audio
                })

                let alignedStart = try await alignPreparedAudio(audio, position: position, preserve: switchingVersion)
                try Task.checkCancellation()
                if isPlaying && !audioSessionActive { await activateAudioSession(for: candidate) }
                try Task.checkCancellation()
                guard transitionID == id else { audio.close(); return }
                preparing = nil
                install(audio, item: candidate, switchingVersion: switchingVersion, queue: newQueue, alignedStart: alignedStart)
            } catch {
                prepared?.close()
                guard transitionID == id, !Task.isCancelled else { return }
                preparing = nil
                loadingItem = nil
                transition = nil
                isPlaying = current.map { $0.player.timeControlStatus != .paused || resuming != nil } ?? false
                if current == nil { unregisterSystemPlayback() }
                releaseSessionIfIdleInBackground()
                if case let AudioResource.Failure.accessLost(session) = error {
                    learnedAccessLoss(for: candidate, session: session)
                } else {
                    if case AudioResource.Failure.preparing = error {
                        self.error = "Audio is still preparing. Try again shortly."
                    } else {
                        self.error = "Audio could not be loaded. Try again."
                    }
                    errorItem = candidate
                    if current == nil || endReached {
                        retryTransition = { [weak self] in
                            self?.prepare(candidate, at: position, switchingVersion: switchingVersion,
                                          newQueue: newQueue, playing: playing)
                        }
                    }
                    publishNowPlaying()
                }
            }
        }
    }

    private func prepareAudio(
        _ candidate: WavecaseAudioItem, retainCandidate: (PreparedAudio) -> Void
    ) async throws -> PreparedAudio {
        if let recent, recent.item.sameSource(as: candidate) {
            self.recent = nil
            retainCandidate(recent.audio)
            try await recent.audio.resource.revalidate()
            return recent.audio
        }
        recent?.audio.close()
        recent = nil
        let resource = try AudioResource(item: candidate) { [weak self] session in
            self?.learnedAccessLoss(for: candidate, session: session)
        }
        let asset = resource.makeAsset()
        let audio = PreparedAudio(resource: resource, asset: asset)
        retainCandidate(audio)
        // AVPlayer cannot predict network throughput when our resource loader
        // supplies the bytes. Recover from starvation using actual loaded time.
        audio.player.automaticallyWaitsToMinimizeStalling = false
        audio.player.actionAtItemEnd = .pause
        audio.player.allowsExternalPlayback = false
        try await resource.revalidate()
        async let end = asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw AudioResource.Failure.unavailable }
        let measuredDuration = try await end.seconds
        guard measuredDuration.isFinite, measuredDuration > 0 else {
            throw AudioResource.Failure.unavailable
        }
        audio.duration = measuredDuration
        audio.activeItem.audioMix = try playbackMix(track: track, gainDB: candidate.gainDB)
        audio.activeItem.preferredForwardBufferDuration = 20
        audio.player.insert(audio.activeItem, after: nil)
        try await audio.waitUntilReady()
        return audio
    }

    private func alignPreparedAudio(_ audio: PreparedAudio, position: Double?, preserve: Bool) async throws -> Double? {
        // Network and decoder setup happen while the outgoing player still runs.
        // Every reseek is followed by a fresh preroll before switching sources.
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var target = switchPoint(explicit: position, preserve: preserve, length: audio.duration)
        while true {
            let before = switchPoint(explicit: nil, preserve: preserve, length: audio.duration)
            guard await audio.seek(to: target) else { throw AudioResource.Failure.unavailable }
            try Task.checkCancellation()
            if isPlaying { try await audio.prime() }
            try Task.checkCancellation()
            guard preserve, position == nil else { return nil }
            let updated = switchPoint(explicit: nil, preserve: true, length: audio.duration)
            let outgoingMoves = current?.player.timeControlStatus == .playing && seekTarget == nil
            if outgoingMoves, isPlaying, audio.hasBufferedAudio(at: updated) { return updated }
            let tolerance = outgoingMoves ? 0.015 : 0.0001
            if abs(updated - target) <= tolerance { return nil }
            guard ContinuousClock.now < deadline else { throw AudioResource.Failure.unavailable }
            let advance = updated - before
            if outgoingMoves, (0...0.35).contains(advance), updated + advance < audio.duration {
                target = updated + advance
            } else {
                target = updated
            }
        }
    }

    private func switchPoint(explicit: Double?, preserve: Bool, length: Double) -> Double {
        let preferred = explicit ?? (preserve ? seekTarget ?? current?.player.currentTime().seconds ?? 0 : 0)
        guard preferred.isFinite, preferred >= 0 else { return 0 }
        if explicit != nil { return min(preferred, length) }
        return preferred < length ? preferred : 0
    }

    private func install(
        _ audio: PreparedAudio, item: WavecaseAudioItem, switchingVersion: Bool,
        queue: ReleaseQueue?, alignedStart: Double?
    ) {
        flushInterval()
        let alreadyStarted = needsReload && self.item?.sameSource(as: item) == true && !endReached && !firstAudibleStart
        cancelSeek()
        cancelResume()
        if switchingVersion, !needsReload, let current, let outgoing = self.item {
            current.freezeForReuse()
            recent = (outgoing, current)
        } else {
            current?.close()
        }
        accessCheck?.cancel()
        pictureLoad?.cancel()
        self.item = item
        current = audio
        self.queue = queue
        hasPrevious = queue.map { $0.index > 0 } ?? false
        hasNext = queue.map { $0.index + 1 < $0.items.count } ?? false
        elapsed = alignedStart ?? max(0, audio.player.currentTime().seconds.isFinite ? audio.player.currentTime().seconds : 0)
        duration = audio.duration
        endReached = false
        needsReload = false
        firstAudibleStart = !alreadyStarted
        audibleStartPosition = min(elapsed, duration)
        artwork = nil
        lastPublishedRate = nil
        loadingItem = nil
        transition = nil
        startObserving(audio)
        registerSystemPlayback()
        applyRepeat()
        if switchingVersion { emit(.versionChanged, position: elapsed) }
        if isPlaying {
            if let alignedStart {
                audio.start(atPreparedPosition: alignedStart)
            } else {
                audio.player.play()
            }
        }
        publishNowPlaying()
        loadArtwork(for: item)
        checkAccess(for: audio, item: item)
    }

    private func pause(record: Bool) {
        let wasPlaying = isPlaying
        if let current, resuming == nil { tick(current.player.currentTime().seconds, audio: current) }
        cancelResume()
        isPlaying = false
        current?.player.pause()
        flushInterval()
        if record && wasPlaying && !firstAudibleStart { emit(.pause, position: elapsed) }
        publishNowPlaying()
        releaseSessionIfIdleInBackground()
    }

    private func seek(to seconds: Double, resumeAfter: Bool) {
        guard let current, seconds.isFinite, duration > 0 else { return }
        retryTransition = nil
        let position = max(0, min(seconds, duration))
        // A slider can deliver the same target on release and value change.
        // Don't cancel the in-flight seek to start an identical one.
        guard resumeAfter || seekTarget != position else { return }
        if needsReload, let item {
            prepare(item, at: position, switchingVersion: false, newQueue: queue,
                    playing: isPlaying && position < duration)
            return
        }
        if seeking == nil { tick(current.player.currentTime().seconds, audio: current) }
        let restart = resumeAfter || resuming != nil
        cancelResume()
        cancelSeek()
        flushInterval()
        let id = seekID
        seekTarget = position
        seeking = Task { [weak self] in
            let succeeded = await current.seek(to: position)
            guard let self, seekID == id, self.current === current else { return }
            seeking = nil
            seekTarget = nil
            guard !Task.isCancelled else { return }
            if succeeded {
                endReached = position >= duration
                elapsed = position
                audibleStartPosition = position
                emit(.seek, position: position)
            } else {
                error = "The playback position could not be changed. Try again."
                errorItem = item
            }
            if isPlaying && position < duration && succeeded && (restart || current.player.timeControlStatus == .paused) {
                resume()
            } else if position >= duration && succeeded {
                pause(record: false)
            } else {
                if !succeeded && current.player.timeControlStatus != .playing {
                    isPlaying = false
                    current.player.pause()
                }
                publishNowPlaying()
            }
        }
    }

    private func advanceQueue(by step: Int, automatic: Bool) {
        guard var queue else { return }
        let index = queue.index + step
        guard queue.items.indices.contains(index) else { return }
        queue.index = index
        prepare(queue.items[index], at: 0, switchingVersion: false, newQueue: queue, playing: automatic || isPlaying)
    }

    private func applyRepeat() {
        current?.setRepeat(repeatOne)
        updateAvailableCommands()
    }

    private func reachedEnd(_ audio: PreparedAudio) {
        guard current === audio, seeking == nil, !endReached, isPlaying else { return }
        recordAudibleProgress(to: duration)
        flushInterval()
        emit(.ended, position: duration)
        if repeatOne, audio.isLooping {
            firstAudibleStart = true
            audibleStartPosition = 0
            // The queue can still report the outgoing item's end here. Start
            // at zero until the periodic observer supplies the new item's time.
            elapsed = 0
            publishNowPlaying()
            return
        }
        cancelResume()
        endReached = true
        elapsed = duration
        if loadingItem == nil {
            if repeatOne, let item {
                prepare(item, at: 0, switchingVersion: false, newQueue: queue, playing: true)
                return
            }
            if hasNext {
                advanceQueue(by: 1, automatic: true)
                return
            }
            isPlaying = false
            deactivateAudioSession()
        }
        publishNowPlaying()
    }

    private func playbackFailed(for audio: PreparedAudio) {
        guard current === audio, !needsReload else { return }
        needsReload = true
        cancelResume()
        cancelSeek()
        if loadingItem == nil {
            pause(record: false)
            error = "Playback stopped. Choose Play to try again."
            errorItem = item
        }
    }

    private func learnedAccessLoss(for changed: WavecaseAudioItem, session: Bool) {
        let affected: (WavecaseAudioItem) -> Bool = { source in
            source.sameSource(as: changed) || (session && changed.authorization != nil
                && source.installation == changed.installation && source.authorization == changed.authorization)
        }
        if let item, affected(item) {
            stopPlayback()
        } else {
            if let recent, affected(recent.item) {
                recent.audio.close()
                self.recent = nil
            }
            if let loadingItem, affected(loadingItem) {
                cancelPreparation()
            }
        }
        error = session ? "Your session has ended. Sign in again to play audio." : "This audio is no longer available."
        errorItem = changed
        accessLostHandler?(changed)
    }

    private func cancelTransition() {
        transitionID = UUID()
        transition?.cancel()
        transition = nil
        loadingItem = nil
        preparing?.close()
        preparing = nil
    }

    private func cancelSeek() {
        seekID = UUID()
        seeking?.cancel()
        current?.player.currentItem?.cancelPendingSeeks()
        seeking = nil
        seekTarget = nil
    }

    private func cancelResume() {
        resuming?.cancel()
        resuming = nil
    }

    private func stopPlayback() {
        flushInterval()
        cancelTransition()
        cancelSeek()
        cancelResume()
        pictureLoad?.cancel()
        pictureLoad = nil
        accessCheck?.cancel()
        accessCheck = nil
        current?.close()
        current = nil
        recent?.audio.close()
        recent = nil
        item = nil
        queue = nil
        retryTransition = nil
        artwork = nil
        elapsed = 0
        duration = 0
        hasNext = false
        hasPrevious = false
        isPlaying = false
        endReached = false
        needsReload = false
        firstAudibleStart = true
        audibleStartPosition = 0
        resumeAfterInterruption = false
        unregisterSystemPlayback()
        deactivateAudioSession()
    }

    private func checkAccess(for audio: PreparedAudio, item: WavecaseAudioItem) {
        accessCheck = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(15))
                    try await audio.resource.revalidate()
                    try Task.checkCancellation()
                } catch let AudioResource.Failure.accessLost(session) {
                    guard !Task.isCancelled, self?.current === audio else { return }
                    self?.learnedAccessLoss(for: item, session: session)
                    return
                } catch {
                    // A failed network check does not imply a revocation. Every
                    // subsequent media range still requires server authorization.
                }
            }
        }
    }

    private func startObserving(_ audio: PreparedAudio) {
        audio.observe(
            tick: { [weak self, weak audio] time in
                guard let audio, self?.current === audio else { return }
                self?.tick(time, audio: audio)
            }, transportChanged: { [weak self, weak audio] in
                guard let self, let audio, self.current === audio else { return }
                // Only the periodic observer advances the published position.
                self.tick(self.elapsed, audio: audio)
                self.publishNowPlaying()
            }, stalled: { [weak self, weak audio] in
                if let audio { self?.waitForRefill(audio) }
            }, finished: { [weak self, weak audio] in
                if let audio { self?.reachedEnd(audio) }
            }, failed: { [weak self, weak audio] in
                if let audio { self?.playbackFailed(for: audio) }
            }
        )
    }

    private func tick(_ time: Double, audio: PreparedAudio) {
        guard isPlaying, time.isFinite, seeking == nil, resuming == nil, !endReached, !needsReload else { return }
        let previous = elapsed
        elapsed = min(max(0, time), duration)
        let actual = audio.player.timeControlStatus == .playing
        if actual {
            recordAudibleProgress(to: elapsed)
        } else {
            flushInterval()
            audibleStartPosition = elapsed
        }
        let actualRate = actual ? Double(audio.player.rate) : 0
        // A queue wrap need not change rate. Report a backwards jump even if
        // it precedes the end notification, then confirm the new timeline
        // once a full second has played, away from the zero-time handoff.
        let wrapped = elapsed < previous
        let started = previous < 1 && elapsed >= 1
        if lastPublishedRate != actualRate || (actual && (wrapped || started)) { publishNowPlaying() }
        if actual {
            // The media clock can run past the last delivered samples before
            // AVPlayer reports a stall. Stop just before the contiguous audio ends.
            if let end = audio.bufferedEnd(at: elapsed), end < duration - 0.05, end - elapsed < 1.5 {
                waitForRefill(audio)
            }
        } else if audio.player.timeControlStatus == .waitingToPlayAtSpecifiedRate ||
                    audio.player.currentItem?.isPlaybackBufferEmpty == true {
            waitForRefill(audio)
        }
    }

    private func waitForRefill(_ audio: PreparedAudio) {
        guard current === audio, let item, isPlaying, !endReached, !needsReload, audioSessionActive,
              seeking == nil, resuming == nil else { return }
        flushInterval()
        audio.player.pause()
        resume(audio, item: item, afterStall: true)
    }

    private func recordAudibleProgress(to position: Double) {
        // A loop may publish its new near-zero time before the item-end
        // notification. Leave the old interval intact until the end arrives.
        if let previous = lastAudiblePosition, position < previous { return }
        if firstAudibleStart {
            guard position > audibleStartPosition else { return }
            emit(.play, position: audibleStartPosition)
            if let item { queue?.onPlay?(item) }
            firstAudibleStart = false
        }
        var start = intervalStart ?? min(position, audibleStartPosition)
        while position - start >= 10 {
            emit(.interval, position: start, end: start + 10)
            start += 10
        }
        intervalStart = start
        lastAudiblePosition = position
    }

    private func flushInterval() {
        if let start = intervalStart, let end = lastAudiblePosition, end > start {
            emit(.interval, position: start, end: end)
        }
        if let lastAudiblePosition { audibleStartPosition = lastAudiblePosition }
        intervalStart = nil
        lastAudiblePosition = nil
    }

    private func emit(_ kind: Event.Kind, position: Double, end: Double? = nil) {
        guard let item else { return }
        eventHandler?(Event(kind: kind, item: item, position: position, end: end))
    }
}

private struct ReleaseQueue {
    let items: [WavecaseAudioItem]
    let onPlay: ((WavecaseAudioItem) -> Void)?
    var index = 0
}

@MainActor
private final class PreparedAudio {
    let resource: AudioResource
    private(set) var activeItem: AVPlayerItem
    let player = AVQueuePlayer()
    var duration: Double = 0
    var isLooping: Bool { player.actionAtItemEnd == .advance }
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []

    init(resource: AudioResource, asset: AVURLAsset) {
        self.resource = resource
        activeItem = AVPlayerItem(asset: asset)
    }

    func waitUntilReady() async throws {
        let timeout = ContinuousClock.now.advanced(by: .seconds(20))
        while activeItem.status == .unknown {
            guard ContinuousClock.now < timeout else { throw AudioResource.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard activeItem.status == .readyToPlay else { throw AudioResource.Failure.unavailable }
    }

    func prime() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while player.status == .unknown {
            guard ContinuousClock.now < deadline else { throw AudioResource.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(50))
        }
        do {
            let timeout = cancelIfUnresponsive()
            defer { timeout.cancel() }
            guard player.status == .readyToPlay, await player.preroll(atRate: 1) else {
                throw AudioResource.Failure.unavailable
            }
        }
        // A successful preroll can represent just the first packet. Allow a
        // slow connection to get ahead before starting the media clock.
        try await waitForBuffer(at: player.currentTime().seconds, afterStall: false)
    }

    func waitForBuffer(at position: Double, afterStall: Bool) async throws {
        let started = ContinuousClock.now
        while true {
            let waited = started.duration(to: .now)
            guard let item = player.currentItem, item.status != .failed, player.status != .failed,
                  waited < .seconds(40) else {
                throw AudioResource.Failure.unavailable
            }
            // Some formats expose no time ranges at preroll. After a stall,
            // require real audio even if the buffer-full flag is stale.
            if let end = bufferedEnd(at: position) {
                if end >= duration - 0.05 || end - position >= (afterStall ? 8 : 4) { return }
                if waited >= .seconds(2), item.isPlaybackBufferFull, end - position >= 2 { return }
            } else if !afterStall {
                return
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    func seek(to time: Double) async -> Bool {
        let timeout = cancelIfUnresponsive()
        defer { timeout.cancel() }
        return await player.seek(to: CMTime(seconds: time, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // Cancelling a Swift task alone does not finish a pending AVPlayer operation.
    private func cancelIfUnresponsive() -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(40))
            guard !Task.isCancelled else { return }
            self?.player.currentItem?.cancelPendingSeeks()
            self?.player.cancelPendingPrerolls()
        }
    }

    func bufferedEnd(at position: Double) -> Double? {
        guard let item = player.currentItem else { return nil }
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            if range.start.seconds <= position + 0.001, range.end.seconds >= position {
                return range.end.seconds
            }
        }
        return nil
    }

    func hasBufferedAudio(at position: Double, ahead: Double = 0.04) -> Bool {
        guard let end = bufferedEnd(at: position) else { return false }
        return end >= min(duration - 0.05, position + ahead)
    }

    func start(atPreparedPosition position: Double) {
        // The destination has already been decoded near this point. Set its
        // media clock directly so no second asynchronous seek can delay handoff.
        player.setRate(1, time: CMTime(seconds: position, preferredTimescale: 48_000), atHostTime: .invalid)
    }

    func setRepeat(_ enabled: Bool) {
        player.actionAtItemEnd = enabled ? .advance : .pause
        if enabled {
            queueNextPass()
        } else {
            for item in player.items().dropFirst() { player.remove(item) }
        }
    }

    // Keep one successor. Reusing the same AVURLAsset can evict the playing
    // tail as the queue reads the opening samples. Share authorization and
    // revision checks, but give each pass its own AVFoundation buffer.
    private func queueNextPass() {
        guard isLooping, player.items().count == 1, let active = player.currentItem else { return }
        let next = AVPlayerItem(asset: resource.makeAsset())
        next.audioMix = active.audioMix
        next.preferredForwardBufferDuration = active.preferredForwardBufferDuration
        player.insert(next, after: active)
    }

    func observe(
        tick: @escaping @MainActor (Double) -> Void,
        transportChanged: @escaping @MainActor @Sendable () -> Void,
        stalled: @escaping @MainActor @Sendable () -> Void,
        finished: @escaping @MainActor () -> Void,
        failed: @escaping @MainActor @Sendable () -> Void
    ) {
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.observeCurrentItem(failed: failed) }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.statusObservation != nil else { return }
                transportChanged()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { value in
            MainActor.assumeIsolated { tick(value.seconds) }
        }
        let center = NotificationCenter.default
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification,
                     AVPlayerItem.playbackStalledNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let reported = notification.object as? AVPlayerItem
                MainActor.assumeIsolated {
                    guard let self, (reported?.asset as? AVURLAsset)?.resourceLoader.delegate === self.resource else { return }
                    if name == AVPlayerItem.didPlayToEndTimeNotification {
                        if self.isLooping || (reported?.currentTime().seconds ?? 0) >= self.duration - 0.05 { finished() }
                    } else if reported === self.player.currentItem {
                        if name == AVPlayerItem.playbackStalledNotification { stalled() } else { failed() }
                    }
                }
            })
        }
    }

    private func observeCurrentItem(failed: @escaping @MainActor @Sendable () -> Void) {
        guard itemObservation != nil else { return }
        if let item = player.currentItem { activeItem = item }
        queueNextPass()
        itemStatusObservation = player.currentItem?.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] reported, _ in
            Task { @MainActor in
                guard self?.player.currentItem === reported, reported.status == .failed else { return }
                failed()
            }
        }
    }

    func freezeForReuse() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        itemObservation = nil
        itemStatusObservation = nil
        for token in notifications { NotificationCenter.default.removeObserver(token) }
        notifications.removeAll()
        player.pause()
        player.cancelPendingPrerolls()
        setRepeat(false)
    }

    func close() {
        freezeForReuse()
        player.currentItem?.cancelPendingSeeks()
        activeItem.asset.cancelLoading()
        player.removeAllItems()
        resource.close()
    }
}

extension WavecasePlayback {
    private func registerSystemPlayback() {
        guard commands.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { $0.resume() }
        register(center.pauseCommand) { $0.pause() }
        register(center.stopCommand) { $0.stop() }
        register(center.togglePlayPauseCommand) { $0.togglePlayback() }
        register(center.previousTrackCommand) { $0.previous() }
        register(center.nextTrackCommand) { $0.next() }
        registerSkip(center.skipForwardCommand, direction: 1)
        registerSkip(center.skipBackwardCommand, direction: -1)
        register(center.changePlaybackPositionCommand, event: { event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime,
                  seconds.isFinite else { return nil }
            return { $0.seek(to: seconds) }
        })
        register(center.changeRepeatModeCommand, event: { event in
            guard let mode = (event as? MPChangeRepeatModeCommandEvent)?.repeatType,
                  mode == .one || mode == .off else { return nil }
            let repeatOne = mode == .one
            return { $0.repeatOne = repeatOne }
        })
        // Target registration alone doesn't disable unsupported system commands.
        center.changeShuffleModeCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.enableLanguageOptionCommand.isEnabled = false
        center.disableLanguageOptionCommand.isEnabled = false
        center.ratingCommand.isEnabled = false
        center.likeCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false
        updateAvailableCommands()
    }

    private typealias PlayCommand = @MainActor @Sendable (WavecasePlayback) -> Void
    private typealias RemoteEvent = @Sendable (MPRemoteCommandEvent) -> PlayCommand?

    private func registerSkip(_ command: MPSkipIntervalCommand, direction: Double) {
        command.preferredIntervals = [15]
        register(command, event: { event in
            guard let interval = (event as? MPSkipIntervalCommandEvent)?.interval,
                  interval.isFinite, interval > 0 else { return nil }
            return { $0.step(by: direction * interval) }
        })
    }

    private func register(_ command: MPRemoteCommand, perform: @escaping PlayCommand) {
        register(command, event: { _ in perform })
    }

    private func register(_ command: MPRemoteCommand, event: @escaping RemoteEvent) {
        let handler = Self.remoteHandler(player: self, event: event)
        commands.append((command, command.addTarget(handler: handler)))
    }

    // MediaPlayer can deliver a remote command away from the main queue. Read
    // the event there, then send only the resolved action back to playback.
    private nonisolated static func remoteHandler(
        player: WavecasePlayback, event: @escaping RemoteEvent
    ) -> @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { [weak player] input in
            guard let player, input.command.isEnabled else { return .noActionableNowPlayingItem }
            guard let perform = event(input) else { return .commandFailed }
            Task { @MainActor in
                guard player.item != nil else { return }
                perform(player)
            }
            return .success
        }
    }

    private func updateAvailableCommands() {
        guard item != nil else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.stopCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = duration > 0
        center.skipForwardCommand.isEnabled = duration > 0
        center.skipBackwardCommand.isEnabled = duration > 0
        center.previousTrackCommand.isEnabled = hasPrevious
        center.nextTrackCommand.isEnabled = hasNext
        center.changeRepeatModeCommand.isEnabled = true
        center.changeRepeatModeCommand.currentRepeatType = repeatOne ? .one : .off
    }

    private func unregisterSystemPlayback() {
        for (command, token) in commands {
            command.removeTarget(token)
            command.isEnabled = false
        }
        commands.removeAll()
        for notification in interruptions { NotificationCenter.default.removeObserver(notification) }
        interruptions.removeAll()
        lastPublishedRate = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func publishNowPlaying() {
        guard let item, let current else { return }
        let rate = current.player.timeControlStatus == .playing ? Double(current.player.rate) : 0
        lastPublishedRate = rate
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyArtist: item.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExcludeFromSuggestions: true
        ]
        if let version = item.version { info[MPMediaItemPropertyAlbumTitle] = version }
        if let queue {
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.items.count
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = queue.index
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(
                boundsSize: artwork.size, requestHandler: Self.artworkProvider(artwork)
            )
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MediaPlayer asks for artwork from a background access queue. Construct
    // this provider outside the main actor and capture only the immutable image.
    private nonisolated static func artworkProvider(_ image: UIImage) -> @Sendable (CGSize) -> UIImage {
        { _ in image }
    }

    private func activateAudioSession(for source: WavecaseAudioItem) async {
        let activated = await withCheckedContinuation { continuation in
            sessionQueue.async {
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
                    try session.setActive(true)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
        if activated {
            audioSessionActive = true
            if !isPlaying { deactivateAudioSession() }
        } else if !Task.isCancelled && isPlaying {
            isPlaying = false
            error = "The playback audio session could not be started. Try again."
            errorItem = source
        }
    }

    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        sessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func releaseSessionIfIdleInBackground() {
        if !isPlaying && UIApplication.shared.applicationState == .background { deactivateAudioSession() }
    }

    private func interrupted(reason: AVAudioSession.InterruptionReason?) {
        audioSessionActive = false
        resumeAfterInterruption = isPlaying && reason != .routeDisconnected
        pause(record: true)
    }

    private func interruptionEnded(shouldResume: Bool) {
        let resumeRequested = resumeAfterInterruption
        resumeAfterInterruption = false
        if resumeRequested && shouldResume { resume() }
    }

    private func observeAudioSession() {
        guard interruptions.isEmpty else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        interruptions.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseSessionIfIdleInBackground() }
        })
        interruptions.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                MainActor.assumeIsolated { self?.pause() }
            }
        })
        interruptions.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let source = self.item ?? self.loadingItem
                self.audioSessionActive = false
                self.stopPlayback()
                self.error = "The device reset audio playback. Choose a track to continue."
                self.errorItem = source
            }
        })

        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            interruptions.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: session, queue: .main) { [weak self] notification in
                guard let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                      context.source == .system else { return }
                MainActor.assumeIsolated { self?.interrupted(reason: context.interruptionContext?.reason) }
            })
            interruptions.append(center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: .main) { [weak self] notification in
                guard let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext else { return }
                MainActor.assumeIsolated { self?.interruptionEnded(shouldResume: context.recommendation == .shouldResume) }
            })
            return
        }
        #endif

        interruptions.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] notification in
            let info = notification.userInfo
            let type = info?[AVAudioSessionInterruptionTypeKey] as? UInt
            let reason = (info?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self?.interrupted(reason: reason)
                } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                    self?.interruptionEnded(shouldResume: options.contains(.shouldResume))
                }
            }
        })
    }

    private func loadArtwork(for candidate: WavecaseAudioItem) {
        guard let url = candidate.artwork, isWavecaseMediaURL(url, on: candidate.installation) else { return }
        pictureLoad = Task { [weak self] in
            guard let data = await Self.artworkData(at: url, authorization: candidate.authorization),
                  !Task.isCancelled, let self, let item, item.sameSource(as: candidate),
                  let image = UIImage(data: data) else { return }
            artwork = image
            publishNowPlaying()
        }
    }

    @concurrent
    private static func artworkData(at url: URL, authorization: String?) async -> Data? {
        let session = wavecaseMediaSession()
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == url, http.mimeType?.hasPrefix("image/") == true,
              http.expectedContentLength <= 5_000_000 else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < 5_000_000 else { return nil }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }
}
