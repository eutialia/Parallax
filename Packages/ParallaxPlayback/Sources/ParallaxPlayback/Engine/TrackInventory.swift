import Foundation

public struct TrackInventory: Sendable, Hashable {
    public let audio: [AudioTrack]
    public let subtitles: [SubtitleTrack]
    /// The track each list is *currently* playing, as chosen by the engine's
    /// default selection. Lets the UI show a checkmark on the active track at
    /// start instead of an unselected menu. `nil` subtitle id means "Off".
    public let selectedAudioID: TrackID?
    public let selectedSubtitleID: TrackID?
    /// How many channels the audio being played has, as the engine decodes it: what a
    /// conversion delivered, which the source's count does not say. Nil when the engine cannot tell.
    public let playingAudioChannels: Int?

    public init(
        audio: [AudioTrack],
        subtitles: [SubtitleTrack],
        selectedAudioID: TrackID? = nil,
        selectedSubtitleID: TrackID? = nil,
        playingAudioChannels: Int? = nil
    ) {
        self.audio = audio
        self.subtitles = subtitles
        self.selectedAudioID = selectedAudioID
        self.selectedSubtitleID = selectedSubtitleID
        self.playingAudioChannels = playingAudioChannels
    }

    public static let empty = TrackInventory(audio: [], subtitles: [])
}
