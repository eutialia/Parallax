import Foundation
import ParallaxCore
import ParallaxJellyfin
import ParallaxPlayback

/// Builds the `PlayableAsset` the engine loads.
enum PlayerAssetFactory {
    /// A Jellyfin stream as the server resolved it.
    static func asset(
        for resolved: ResolvedPlayback,
        httpUserAgent: String? = nil,
        linkQuality: LinkQuality? = nil
    ) -> PlayableAsset {
        let streamBitrate = Self.estimatedStreamBitrate(for: resolved)
        let startupBuffer = StartupBufferPolicy.targetSeconds(
            link: linkQuality,
            streamBitrateBitsPerSecond: streamBitrate,
            isTranscode: resolved.method == .transcode
        )
        // Only emit a display-criteria hint for direct play: on transcodes `mediaStreams`
        // describes the source file, whereas the server may tone-map HDR to SDR or alter rate.
        let displayHint: PlayableAsset.DisplayCriteriaHint? = if resolved.method == .directPlay {
            PlayableAsset.DisplayCriteriaHint.from(mediaStreams: resolved.mediaStreams)
        } else {
            nil
        }
        return PlayableAsset(
            url: resolved.url,
            // Jellyfin's HLS transcode serves a full-timeline playlist and ignores
            // StartTimeTicks for the offset, so every method resumes by seeking client-side.
            startTime: resolved.startTime,
            mediaStreams: resolved.mediaStreams,
            defaultAudioStreamIndex: resolved.defaultAudioStreamIndex,
            defaultSubtitleStreamIndex: resolved.defaultSubtitleStreamIndex,
            engineSubtitlesDisabled: resolved.clientRendersAllSubtitles,
            httpUserAgent: httpUserAgent,
            preferredStartupBufferSeconds: startupBuffer,
            displayHint: displayHint
        )
    }

    /// A browsed SMB or WebDAV file, resolved by the caller.
    static func asset(for fileItem: FilePlaybackItem) -> PlayableAsset {
        let startupBuffer = StartupBufferPolicy.targetSeconds(
            link: fileItem.linkQuality,
            streamBitrateBitsPerSecond: fileItem.estimatedBitrateBitsPerSecond,
            isTranscode: false
        )
        return PlayableAsset(
            url: fileItem.url,
            startTime: fileItem.startTime,
            listsChapterTrack: fileItem.chapters.isEmpty && fileItem.delivery?.bridgedBecause == nil,
            preferredStartupBufferSeconds: startupBuffer,
            displayHint: fileItem.displayHint
        )
    }

    /// Sums the primary video and active audio bitrates reported by Jellyfin. Returns `nil`
    /// whenever the video bitrate is missing so an audio-only bitrate never impersonates the
    /// whole stream and inflates headroom.
    private static func estimatedStreamBitrate(for resolved: ResolvedPlayback) -> Double? {
        guard let videoRate = resolved.mediaStreams.first(where: { $0.kind == .video })?.bitRate,
              videoRate > 0
        else { return nil }
        let audioStream = resolved.defaultAudioStreamIndex.flatMap { idx in
            resolved.mediaStreams.first(where: { $0.kind == .audio && $0.index == idx })
        } ?? resolved.mediaStreams.first(where: { $0.kind == .audio })
        let audioRate = max(0, audioStream?.bitRate ?? 0)
        return Double(videoRate + audioRate)
    }
}
