import AppKit
import MediaPlayer
import Observation

enum SystemPlaybackAction: Sendable {
    case play, pause, toggle, next, previous, seek(TimeInterval)

    @MainActor func isAvailable(on model: PlaybackModel) -> Bool {
        guard !model.isLoading, !model.isCommandRunning, model.selectedTrack != nil else { return false }
        switch self {
        case .play: return model.snapshot.state != .playing
        case .pause: return model.snapshot.state == .playing
        case .toggle: return true
        case .next: return model.canPlayNext
        case .previous: return model.canPlayPrevious
        case .seek(let seconds): return model.canSeek && seconds.isFinite && seconds >= 0 && seconds <= model.snapshot.duration
        }
    }

    @MainActor @discardableResult func perform(on model: PlaybackModel) -> Bool {
        guard isAvailable(on: model) else { return false }
        switch self {
        case .play, .pause, .toggle: model.togglePlayback()
        case .next: model.next()
        case .previous: model.previous()
        case .seek(let seconds): model.seek(to: seconds)
        }
        return true
    }
}

/// Own just this workspace's registration tokens. All playback mutations and
/// metadata publishing run on the main actor, including hardware commands.
@MainActor final class SystemPlayback {
    private let model: PlaybackModel
    private let library: MusicLibraryModel
    private var handlers: [(MPRemoteCommand, Any, SystemPlaybackAction)] = []
    private var publishedTrack: String?
    private var publishedState: PlaybackState?
    private var lastPosition = 0.0
    private var publishedAt = 0.0
    private var cachedTags: TrackMetadata?
    private var closed = false

    init(model: PlaybackModel, library: MusicLibraryModel) {
        self.model = model
        self.library = library
        observe()
    }

    private func observe() {
        guard !closed else { return }
        withObservationTracking {
            let snapshot = model.snapshot
            let track = model.selectedTrack
            let tags = track.flatMap { library.library.metadata[$0.id] } ?? TrackMetadata()
            _ = model.isLoading
            _ = model.isCommandRunning
            update(track: track, tags: tags, snapshot: snapshot)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func register() {
        let commands = MPRemoteCommandCenter.shared()
        bind(commands.playCommand, .play)
        bind(commands.pauseCommand, .pause)
        bind(commands.togglePlayPauseCommand, .toggle)
        bind(commands.nextTrackCommand, .next)
        bind(commands.previousTrackCommand, .previous)
        bind(commands.changePlaybackPositionCommand, .seek(0))
    }

    private func bind(_ command: MPRemoteCommand, _ action: SystemPlaybackAction) {
        let token = command.addTarget { @Sendable [weak self] event in
            let request: SystemPlaybackAction
            if case .seek = action {
                guard let change = event as? MPChangePlaybackPositionCommandEvent,
                      change.positionTime.isFinite else { return .commandFailed }
                request = .seek(change.positionTime)
            } else { request = action }
            Task { @MainActor in
                guard let self, !self.closed, self.publishedTrack != nil else { return }
                request.perform(on: self.model)
            }
            return .success
        }
        handlers.append((command, token, action))
    }

    private func update(track: LibraryTrack?, tags: TrackMetadata, snapshot: PlaybackSnapshot) {
        guard let track, snapshot.state == .playing || (snapshot.state == .paused && publishedTrack == track.id) else {
            if !model.isLoading { clear() }
            return
        }
        if handlers.isEmpty { register() }
        for (command, _, action) in handlers {
            let enabled = action.isAvailable(on: model)
            if command.isEnabled != enabled { command.isEnabled = enabled }
        }
        let playing = snapshot.state == .playing
        let now = ProcessInfo.processInfo.systemUptime
        let predicted = lastPosition + (playing ? now - publishedAt : 0)
        let changed = publishedTrack != track.id || tags != cachedTags
        guard changed || publishedState != snapshot.state || abs(predicted - snapshot.position) > 0.35 ||
                (!playing && lastPosition != snapshot.position) else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info = changed ? [:] : (center.nowPlayingInfo ?? [:])
        if changed {
            info[MPMediaItemPropertyTitle] = tags.displayTitle(for: track)
            info[MPMediaItemPropertyArtist] = tags.artist
            info[MPMediaItemPropertyAlbumTitle] = tags.album
            info[MPMediaItemPropertyArtwork] = tags.artwork.flatMap(Self.artwork)
        }
        info[MPMediaItemPropertyPlaybackDuration] = snapshot.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = snapshot.position
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
        publishedTrack = track.id
        publishedState = snapshot.state
        cachedTags = tags
        lastPosition = snapshot.position
        publishedAt = now
    }

    // MediaPlayer requests artwork on its own queue. Capture immutable bytes
    // only, without inheriting the workspace's main-actor isolation.
    nonisolated static func artwork(_ data: Data) -> MPMediaItemArtwork? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable size in
            NSImage(data: data) ?? NSImage(size: size)
        }
    }

    private func clear() {
        guard publishedTrack != nil else { return }
        for (command, token, _) in handlers { command.removeTarget(token) }
        handlers = []
        let center = MPNowPlayingInfoCenter.default()
        center.playbackState = .stopped
        center.nowPlayingInfo = nil
        publishedTrack = nil
        cachedTags = nil
    }

    func close() {
        closed = true
        clear()
    }
}
