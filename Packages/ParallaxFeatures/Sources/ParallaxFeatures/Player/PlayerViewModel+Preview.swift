import CoreMedia
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxPlayback
import ParallaxSubtitles

#if DEBUG
extension PlayerViewModel {
    /// What the debug panel shows now. The panel asks again every 750 ms while it is open.
    public func debugPanel() async -> PlaybackDebugPanel {
        let engine = await engine?.debugSnapshot() ?? .empty
        let bridge = await fileDelivery?.activity()
        let source: PlaybackDebugPanel.Source = if let resolved {
            .jellyfin(resolved, diagnostics.transcodeDelivery, probeExhausted: diagnostics.deliveryProbeExhausted)
        } else if let fileDelivery {
            .file(fileDelivery.facts)
        } else {
            .opening
        }
        let burnsIn = selectedSubtitleTrack?.id.jellyfinStreamIndex.map(serverBurnsInSubtitle(at:)) ?? false
        return PlaybackDebugPanel(.init(
            source: source, open: diagnostics.lastOpen, startupMillis: diagnostics.startupMillis,
            engine: engine, bridge: bridge, audio: selectedAudioTrack, subtitle: selectedSubtitleTrack,
            serverBurnsInSubtitle: burnsIn, drawsSubtitlesItself: subtitleRenderer != nil,
            sidecar: sidecarSubtitleInfo))
    }
}

// MARK: - Preview support

/// A view model frozen in a live `.playing` state with representative tracks, for the
/// HUD `#Preview`s (`PlayerControlsView`). No engine, no network: the display fields are
/// set directly. The injected deps are inert stubs never exercised (playback never
/// starts), so this render exercises the chrome layout alone.
extension PlayerViewModel {
    @MainActor
    public static func previewPlaying() -> PlayerViewModel {
        let vm = PlayerViewModel(
            deviceProfileBuilder: DeviceProfileBuilder(probe: PreviewCapabilityProbe()),
            clock: ContinuousClock(),
            server: nil,
            engineFactory: { fatalError("preview VM never starts playback") },
            audioSession: PreviewAudioSession(),
            nowPlaying: PreviewNowPlaying(),
            subtitleFetch: { _ in .rejected },
            fileResumeStore: FileResumeStore(defaults: .standard, now: Date.init),
            trackPreferences: TrackPreferences(store: SettingsStore(defaults: .standard), accounts: { [] }, saveToAccount: { _, _ in }),
            openLog: Log.retained(category: "PlayerOpen")
        )
        vm.itemTitle = "The Grand Budapest Hotel"
        vm.surface = .playing
        vm.isPlaying = true
        vm.desiredPlaying = true   // the transport glyph reads intent, so the preview must set it
        vm.currentDuration = CMTime(seconds: 5_460, preferredTimescale: 600)   // 1:31:00
        vm.currentPosition = CMTime(seconds: 1_920, preferredTimescale: 600)   // 0:32:00
        let audio = AudioTrack(id: .jellyfinStream(1), displayName: "English",
                               languageCode: "eng", detailLabel: "TrueHD · 7.1")
        vm.availableAudioTracks = [audio]
        vm.selectedAudioTrack = audio
        let subtitle = SubtitleTrack(id: .jellyfinStream(2), displayName: "English",
                                     languageCode: "eng", isForced: false,
                                     detailLabel: "SRT · External", isExternal: true)
        vm.availableSubtitleTracks = [subtitle]
        vm.selectedSubtitleTrack = subtitle
        // A chaptered movie so the HUD previews render the Chapters tab and its shelf.
        // `playingItem` is the only source of `chapters` (a computed pass-through); the
        // display title still comes from `itemTitle` above, so this doesn't disturb it.
        let movie = Movie(
            id: ItemID(rawValue: "preview-movie"),
            title: "The Grand Budapest Hotel", overview: nil, year: 2014,
            runtime: .seconds(5_460), communityRating: nil, officialRating: nil, genres: [],
            primaryTag: nil, backdropTags: [], logoTag: nil, thumbTag: nil,
            userData: UserItemData(played: false, playbackPositionTicks: 0, playCount: 0, isFavorite: false)
        )
        vm.playingItem = .movie(MovieDetail(
            movie: movie, tagline: nil, studios: [], directors: [], people: [],
            chapters: [
                Chapter(index: 0, name: "Opening", start: .seconds(0)),
                Chapter(index: 1, name: "The Lobby", start: .seconds(900)),
                Chapter(index: 2, name: "Finale", start: .seconds(5_400))
            ]
        ))
        return vm
    }
}

private struct PreviewAudioSession: AudioSessionControlling {
    func activate() async throws {}
    func deactivate() async {}
}

private struct PreviewCapabilityProbe: CapabilityProbe {
    func hdrSupport() -> HDRSupport { .none }
    func avPlayerSupport() -> AVPlayerSupport {
        AVPlayerSupport(containers: [.mp4, .mov, .hls], videoCodecs: [.h264, .hevc], audioCodecs: [.aac, .ac3, .eac3])
    }
}

private final class PreviewNowPlaying: NowPlayingUpdating {
    func configure(
        onSeek: @escaping @MainActor (CMTime) -> Void,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void,
        onToggle: @escaping @MainActor () -> Void
    ) {}
    func update(position: CMTime, duration: CMTime, rate: Double, defaultRate: Double, title: String) {}
    func clear() {}
}
#endif
