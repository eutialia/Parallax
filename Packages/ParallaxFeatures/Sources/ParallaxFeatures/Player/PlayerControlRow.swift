import CoreMedia
import Foundation
import ParallaxCore
import ParallaxPlayback

/// One chip in the player's control row: the menu it opens and what it reads.
public nonisolated struct PlayerChip: Equatable, Identifiable, Sendable {
    public let menu: PlayerTrackMenuKind
    /// What the chip reads beside its symbol. Nil when the symbol says it all: subtitles off,
    /// normal speed.
    public let label: String?
    /// The dimmed words beside the label: the audio track's channel layout, or whether a
    /// subtitle track is Forced or SDH.
    public let detail: String?
    public let accessibilityLabel: String
    /// The pick behind the chip is still loading.
    public let isLoading: Bool
    /// Bumps each time a pick behind the chip failed and was put back.
    public let failureCount: Int

    public var id: PlayerTrackMenuKind { menu }
}

/// One of the player's track menus, as its panel lists it.
public nonisolated struct PlayerMenu: Equatable, Sendable {
    public let kind: PlayerTrackMenuKind
    public let rows: [PlayerMenuRow]
    /// Lines under the rows that explain a badge or a dimmed row.
    public let footnotes: [String]

    init(kind: PlayerTrackMenuKind, rows: [PlayerMenuRow], footnotes: [String] = []) {
        self.kind = kind
        self.rows = rows
        self.footnotes = footnotes
    }

    /// The row the panel opens scrolled to: the selected one, else the first.
    public var leadingRowID: PlayerMenuRow.ID? {
        (rows.first(where: \.isSelected) ?? rows.first)?.id
    }

    /// The row first focus lands on: the same pick among the rows that can be picked.
    public var focusRowID: PlayerMenuRow.ID? {
        let pickable = rows.filter(\.isEnabled)
        return (pickable.first(where: \.isSelected) ?? pickable.first)?.id
    }
}

/// A row in one of the player's track menus.
public nonisolated struct PlayerMenuRow: Equatable, Identifiable, Sendable {
    /// One identity per row, for the panel's scroll position and its focus alike.
    public enum ID: Hashable, Sendable {
        case subtitlesOff
        case track(TrackID)
        case rate(Double)
        case chapter(Chapter.ID)
    }

    /// What picking the row does.
    enum Choice: Equatable, Sendable {
        case audio(AudioTrack)
        case subtitle(SubtitleTrack?)
        case rate(Float)
        case chapter(Chapter)
    }

    public let id: ID
    public let title: String
    /// The line under the title: what the track is made of.
    public let detail: String?
    /// The chapter's number, in the column where the other menus tick.
    public let number: String?
    /// The chapter's start, at the row's end.
    public let time: String?
    /// Facts that bear on the choice: Forced, SDH, a burn-in, a transcode's cost.
    public let badges: [String]
    public let isSelected: Bool
    /// False for a track the device can't decode: it is listed but can't be picked.
    public let isEnabled: Bool
    /// The row's subtitle is being fetched.
    public let isLoading: Bool
    let choice: Choice

    init(
        id: ID, title: String, detail: String? = nil, number: String? = nil, time: String? = nil,
        badges: [String] = [], isSelected: Bool, isEnabled: Bool = true, isLoading: Bool = false,
        choice: Choice
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.number = number
        self.time = time
        self.badges = badges
        self.isSelected = isSelected
        self.isEnabled = isEnabled
        self.isLoading = isLoading
        self.choice = choice
    }

    /// What VoiceOver hears in place of the tick while the row loads.
    public var loadingLabel: String? { isLoading ? "Loading" : nil }
}

nonisolated extension PlayerMenu {
    public static func audio(_ tracks: [AudioTrack], selected: TrackID?) -> PlayerMenu {
        let rows = tracks.map { track in
            PlayerMenuRow(
                id: .track(track.id),
                title: track.displayName,
                detail: audioDetail(track),
                badges: track.isTranscode ? [transcodeBadge(track)] : [],
                isSelected: track.id == selected,
                isEnabled: !track.isUnsupported,
                choice: .audio(track)
            )
        }
        let targets = Set(tracks.filter(\.isTranscode).map { $0.transcodeTarget ?? "AAC" })
        let footnotes = [
            targets.contains("AAC") ? "Lossless and surround tracks are transcoded to AAC on this device." : nil,
            targets.contains("FLAC") ? "Some tracks are converted to FLAC on this device." : nil,
            tracks.contains(where: \.isUnsupported)
                ? "Some tracks use a format this device can't decode." : nil,
        ]
        return PlayerMenu(kind: .audio, rows: rows, footnotes: footnotes.compactMap(\.self))
    }

    /// What a transcoded track is delivered as, and in how many channels when that is known:
    /// "→ AAC 5.1".
    private static func transcodeBadge(_ track: AudioTrack) -> String {
        (["→", track.transcodeTarget ?? "AAC"] + [TrackDisplay.channelLayout(track.transcodeChannels)].compactMap(\.self))
            .joined(separator: " ")
    }

    /// The marker leads: the line truncates, and on a narrow panel "TrueHD · 7.1 · Not supported"
    /// loses exactly the words that carry the meaning.
    private static func audioDetail(_ track: AudioTrack) -> String? {
        guard track.isUnsupported else { return track.detailLabel }
        return track.detailLabel.map { "Not supported · \($0)" } ?? "Not supported"
    }

    public static func subtitles(_ tracks: [SubtitleTrack], selected: TrackID?, loading: TrackID?) -> PlayerMenu {
        let off = PlayerMenuRow(id: .subtitlesOff, title: "Off", isSelected: selected == nil, choice: .subtitle(nil))
        let rows = tracks.map { track in
            PlayerMenuRow(
                id: .track(track.id),
                title: track.displayName,
                detail: track.detailLabel,
                badges: [
                    track.isForced ? "Forced" : nil,
                    track.isSDH ? "SDH" : nil,
                    track.isBurnedIn ? "Burn-in" : nil,
                ].compactMap(\.self),
                isSelected: track.id == selected,
                isLoading: track.id == loading,
                choice: .subtitle(track)
            )
        }
        let footnotes = [
            tracks.contains(where: \.isExternal)
                ? "External subtitles are matched by filename or fetched automatically." : nil,
            tracks.contains(where: \.isBurnedIn)
                ? "Image subtitles are burned into the video, which re-encodes the stream." : nil,
        ]
        return PlayerMenu(kind: .subtitles, rows: [off] + rows, footnotes: footnotes.compactMap(\.self))
    }

    public static func speed(_ rates: [Float], selected: Float) -> PlayerMenu {
        PlayerMenu(kind: .speed, rows: rates.map { rate in
            PlayerMenuRow(id: .rate(Double(rate)), title: rateLabel(rate), isSelected: rate == selected,
                          choice: .rate(rate))
        })
    }

    public static func chapters(_ chapters: [Chapter], current: Chapter.ID?) -> PlayerMenu {
        PlayerMenu(kind: .chapters, rows: chapters.map { chapter in
            PlayerMenuRow(
                id: .chapter(chapter.id),
                title: chapterName(chapter),
                number: "\(chapter.index + 1)",
                time: formatPlaybackTime(chapter.start.fractionalSeconds),
                isSelected: chapter.id == current,
                choice: .chapter(chapter)
            )
        })
    }

    /// "1.5×": the speed chip and the speed menu read one label.
    static func rateLabel(_ rate: Float) -> String {
        Double(rate).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    /// The chapter's name, or its number when the server named it nothing but blanks.
    static func chapterName(_ chapter: Chapter) -> String {
        shownName(of: chapter) ?? "Chapter \(chapter.index + 1)"
    }

    static func shownName(of chapter: Chapter) -> String? {
        chapter.name.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}

extension PlayerViewModel {
    /// The speeds the speed menu offers.
    public nonisolated static let playbackRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    /// The control row's chips. The row appears once the player accepts commands, as one complete
    /// set: lists that land at different beats of a load must not insert chips one by one. Audio
    /// and Subtitles show only when there are tracks, Chapters only when there are chapters.
    public var chips: [PlayerChip] {
        guard acceptsPlaybackCommands else { return [] }
        let audio = availableAudioTracks.isEmpty ? nil : PlayerChip(
            menu: .audio,
            label: selectedAudioTrack?.displayName ?? "Audio",
            detail: selectedAudioTrack?.channelLabel,
            accessibilityLabel: selectedAudioTrack.map { "Audio, \($0.displayName)" } ?? "Audio",
            isLoading: false,
            failureCount: 0
        )
        let subtitleTags = selectedSubtitleTrack.flatMap { track in
            let tags = [track.isForced ? "Forced" : nil, track.isSDH ? "SDH" : nil].compactMap(\.self)
            return tags.isEmpty ? nil : tags.joined(separator: " · ")
        }
        let subtitleWords = ([selectedSubtitleTrack?.displayName ?? "Off"] + [subtitleTags].compactMap(\.self))
            .joined(separator: ", ")
        let loading = loadingSubtitleTrackID != nil
        let subtitles = availableSubtitleTracks.isEmpty ? nil : PlayerChip(
            menu: .subtitles,
            label: selectedSubtitleTrack?.displayName,
            detail: subtitleTags,
            accessibilityLabel: loading ? "Subtitles, \(subtitleWords), loading" : "Subtitles, \(subtitleWords)",
            isLoading: loading,
            failureCount: subtitleFetchFailureTick
        )
        let rate = PlayerMenu.rateLabel(playbackRate)
        let speed = PlayerChip(menu: .speed, label: playbackRate == 1 ? nil : rate, detail: nil,
                               accessibilityLabel: "Playback speed, \(rate)", isLoading: false, failureCount: 0)
        let chapters = chapters.isEmpty ? nil : PlayerChip(
            menu: .chapters, label: "Chapters", detail: nil, accessibilityLabel: "Chapters",
            isLoading: false, failureCount: 0)
        return [audio, subtitles, speed, chapters].compactMap(\.self)
    }

    /// The menu a chip opens, as its panel lists it.
    public func menu(_ kind: PlayerTrackMenuKind) -> PlayerMenu {
        switch kind {
        case .audio:
            .audio(availableAudioTracks, selected: selectedAudioTrack?.id)
        case .subtitles:
            .subtitles(availableSubtitleTracks, selected: selectedSubtitleTrack?.id, loading: loadingSubtitleTrackID)
        case .speed:
            .speed(Self.playbackRates, selected: playbackRate)
        case .chapters:
            .chapters(chapters, current: currentChapterID)
        }
    }

    /// Shows the fetch a subtitle row is about to start, on the tap's own turn: the panel closes
    /// on that turn, and the pick suspends before it fetches.
    func armIndicator(for row: PlayerMenuRow) {
        if case .subtitle(let track) = row.choice { armSubtitleFetchIndicator(for: track) }
    }

    /// Does what the row says: switches the track, sets the speed, or seeks to the chapter.
    func choose(_ row: PlayerMenuRow) async {
        switch row.choice {
        case .audio(let track): await selectAudioTrack(track)
        case .subtitle(let track): await selectSubtitleTrack(track)
        case .rate(let rate): await setPlaybackRate(rate)
        case .chapter(let chapter): await seekToChapter(chapter)
        }
    }
}

/// What the contextual Skip / Next Episode button reads.
public nonisolated struct SegmentButton: Equatable, Sendable {
    public let title: String
    /// The episode it rolls into, when the server named it.
    public let subtitle: String?
    public let isNextEpisode: Bool

    public var accessibilityLabel: String { subtitle.map { "\(title), \($0)" } ?? title }
}

extension PlayerViewModel {
    /// The contextual button for the segment the playhead is in, or nil when it offers nothing.
    public var segmentButton: SegmentButton? {
        switch segmentPrompt {
        case .skip(let segment):
            SegmentButton(title: segment.kind == .recap ? "Skip Recap" : "Skip Intro", subtitle: nil, isNextEpisode: false)
        case .nextEpisode:
            SegmentButton(title: "Next Episode", subtitle: nextEpisode?.name, isNextEpisode: true)
        case nil:
            nil
        }
    }

    /// The contextual button was pressed: skip past the intro or recap, or play the next episode.
    /// The button goes down on the press, not when the seek or the reload lands.
    public func activateSegmentPrompt() {
        switch segmentPrompt {
        case .skip: Task { await skipActiveSegment() }
        case .nextEpisode: Task { await playNext() }
        case nil: return
        }
        segmentPromptGate.expirePrompt()
    }
}
