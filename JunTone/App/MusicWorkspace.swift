import AppKit
import Combine
import Observation

/// One workspace owns playback and access reconciliation across both windows.
@MainActor
@Observable
final class MusicWorkspace {
    let index: SQLiteLibraryIndex
    let metadata: TrackMetadataService
    let library: MusicLibraryModel
    let playback: PlaybackModel
    let output: AudioOutputModel
    let equalizer: EqualizerModel
    let systemPlayback: SystemPlayback
    let playbackSession: PlaybackSessionController
    let playlists: PlaylistModel
    let history: PlaybackHistoryModel
    let lyrics: LyricsModel
    var pendingFolderAdd = false
    var songInformation: SongInformation?
    func showInfo(_ info: SongInformation) { songInformation = info }

    let appearance = AppearanceModel()
    let layout = WorkspaceLayoutModel()
    let listeningPreferences = ListeningPreferencesModel()
    let recordingSettings = RecordingSettings()
    let onlineLyricsSettings = OnlineLyricsSettings()
    let onlineLyricsService = OnlineLyricsService()
    @ObservationIgnored lazy var listening = ListeningSurfaces(workspace: self)
    var isQueueVisible: Bool {
        get { layout.value.panel == .queue }
        set {
            guard newValue != isQueueVisible else { return }
            layout.setPanel(newValue ? .queue : nil)
        }
    }
    var isLyricsVisible: Bool {
        get { layout.value.panel == .lyrics }
        set {
            guard newValue != isLyricsVisible else { return }
            layout.setPanel(newValue ? .lyrics : nil)
        }
    }
    @ObservationIgnored private var observers: [AnyCancellable] = []

    func restorePlaybackIfReady() {
        // An unreadable index is not evidence that the old queue is empty.
        guard !library.isWorking, library.errorMessage == nil else { return }
        playbackSession.restoreIfNeeded { [weak library] in library?.library ?? MusicLibrarySnapshot() }
    }

    init() {
        let index = SQLiteLibraryIndex()
        let metadata = TrackMetadataService()
        let engine = NativeAudioEngine(managedOutput: true)
        self.output = AudioOutputModel(engine: engine)
        self.equalizer = EqualizerModel(engine: engine)
        let playback = PlaybackModel(engine: engine, preferences: PlaybackModePreferences(), volumePreferences: PlaybackVolumePreferences())
        let library = MusicLibraryModel(service: MusicLibraryService(index: index, metadata: metadata), sourcesChanged: { [weak playback] bookmarks in
            playback?.reconcileSources(bookmarks)
        }, tracksExcluded: { [weak playback] ids in
            playback?.excludeTracks(ids)
        })
        playback.replayGain = ReplayGainModel(engine: engine) { [weak library] in
            library?.library ?? MusicLibrarySnapshot()
        }
        self.index = index; self.metadata = metadata
        self.playback = playback; self.library = library
        self.systemPlayback = SystemPlayback(model: playback, library: library)
        self.playbackSession = PlaybackSessionController(model: playback)
        self.playlists = PlaylistModel(store: index)
        let history = PlaybackHistoryModel(store: index)
        self.history = history
        playback.didStartTrack = { [weak history, weak library] track in
            history?.record(track, metadata: library?.library.metadata[track.id] ?? TrackMetadata())
        }
        self.lyrics = LyricsModel()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.publisher(for: name).sink { [weak library] _ in
                Task { @MainActor in library?.restoreIfNeeded(); library?.checkAvailability() }
            })
        }
        observers.append(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak library] _ in
            Task { @MainActor in library?.restoreIfNeeded(); library?.checkAvailability() }
        })
        observeLyricsRequest()
    }

    private func observeLyricsRequest() {
        let request: (Bool, LyricsRequest?) = withObservationTracking {
            let settings = listeningPreferences.value
            guard isLyricsVisible || settings.menuLyrics || settings.desktopLyrics else { return (false, nil) }
            guard let track = playback.selectedTrack else { return (true, nil) }
            let tags = library.library.metadata[track.id] ?? TrackMetadata()
            return (true, LyricsRequest(track: track, title: tags.displayTitle(for: track), artist: tags.artist,
                                        musicBookmark: track.sourceID.flatMap { library.playbackBookmarks[$0] }))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLyricsRequest() }
        }
        if request.0 { lyrics.configure(request.1) }
    }
}
