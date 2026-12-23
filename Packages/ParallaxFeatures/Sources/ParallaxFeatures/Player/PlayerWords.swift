import CoreMedia
import ParallaxCore

/// One button of the centre transport cluster, as VoiceOver names it.
public nonisolated struct PlayerTransportButton: Equatable, Sendable {
    public let accessibilityLabel: String
    public let isEnabled: Bool

    public init(accessibilityLabel: String, isEnabled: Bool) {
        self.accessibilityLabel = accessibilityLabel
        self.isEnabled = isEnabled
    }
}

/// What one of the player's failure scrims says, and the buttons it offers.
public nonisolated struct PlayerFailureScrim: Equatable, Sendable {
    public let title: String
    public let message: String
    /// The raw diagnostics block for support, when playback stopped.
    public let details: String?
    /// The primary button, when trying again can help.
    public let retry: String?
    /// The button that copies `details`. A device with no pasteboard leaves it out.
    public let copyDetails: String?
    /// The button that leaves the failure behind.
    public let dismiss: String

    /// What VoiceOver announces when the scrim appears.
    public var announcement: String { message.isEmpty ? title : "\(title). \(message)" }
}

/// What the scrub bar reads: the time at its head, the time left, and the bubble over the head.
public nonisolated struct PlayerTimeReadout: Equatable, Sendable {
    public let elapsed: String
    /// The time left with a leading minus, the whole length once the head reaches the end, and
    /// empty while the length is unknown.
    public let remaining: String
    /// The seconds `elapsed` and `remaining` read, for the digits to roll by.
    public let elapsedSeconds: Double
    public let remainingSeconds: Double
    /// The time the bubble over the head reads. Nil while the length is unknown.
    public let bubbleTime: String?
    /// The chapter the head is in, for the bubble.
    public let bubbleChapter: String?
}

extension PlayerViewModel {
    /// The play/pause button. It follows the user's intent, not the engine, so no transient beat
    /// can flip it.
    public var playPauseButton: PlayerTransportButton {
        PlayerTransportButton(accessibilityLabel: desiredPlaying ? "Pause" : "Play", isEnabled: true)
    }

    /// Previous, on an episode or a share film with other videos beside it; it can't be pressed
    /// on the list's first.
    public var previousButton: PlayerTransportButton? {
        guard supportsListNavigation else { return nil }
        return PlayerTransportButton(accessibilityLabel: shareFolder == nil ? "Previous episode" : "Previous video",
                                     isEnabled: previousInList != nil)
    }

    /// Next, on an episode or a share film with other videos beside it; it can't be pressed on
    /// the list's last.
    public var nextButton: PlayerTransportButton? {
        guard supportsListNavigation else { return nil }
        return PlayerTransportButton(accessibilityLabel: shareFolder == nil ? "Next episode" : "Next video",
                                     isEnabled: nextInList != nil)
    }

    /// The scrub bar's VoiceOver value: where the bar's head is, of the whole. Empty until the
    /// stream's length is known.
    public var scrubberAccessibilityValue: String {
        guard hasKnownDuration else { return "" }
        let duration = CMTimeGetSeconds(currentDuration)
        return "\(formatPlaybackTime(virtualFraction * duration)) of \(formatPlaybackTime(duration))"
    }

    /// What VoiceOver hears each time a subtitle pick fails and its chip shakes.
    var subtitleFailureAnnouncement: String { "Subtitle isn’t ready yet. Try again shortly." }

    /// The scrim over a player that stopped.
    public var stoppedScrim: PlayerFailureScrim? {
        guard case .failed(let error) = phase else { return nil }
        return PlayerFailureScrim(
            title: "Playback Stopped",
            message: error.userMessage,
            details: error.diagnosticDescription,
            retry: error.retryCanSucceed ? RetryWords.title : nil,
            copyDetails: "Copy Details",
            dismiss: "Close"
        )
    }

    /// The scrim over a track switch that failed while playback carried on.
    public var trackSwitchScrim: PlayerFailureScrim? {
        guard showsPlaybackOverlays else { return nil }
        return trackSwitchFailure.map {
            PlayerFailureScrim(
                title: $0.title, message: $0.message, details: nil,
                retry: RetryWords.title, copyDetails: nil, dismiss: "Keep Current Track"
            )
        }
    }

    /// What the scrub bar reads. Before the length is known it reads the live position alone.
    public var timeReadout: PlayerTimeReadout {
        guard hasKnownDuration else {
            let live = CMTimeGetSeconds(currentPosition)
            return PlayerTimeReadout(
                elapsed: formatPlaybackTime(live), remaining: "", elapsedSeconds: live, remainingSeconds: 0,
                bubbleTime: nil, bubbleChapter: nil
            )
        }
        let duration = CMTimeGetSeconds(currentDuration)
        let shown = virtualFraction * duration
        let left = max(0, duration - shown)
        let remaining = left > 0 ? left : duration
        return PlayerTimeReadout(
            elapsed: formatPlaybackTime(shown),
            remaining: left > 0 ? "-\(formatPlaybackTime(left))" : formatPlaybackTime(duration),
            elapsedSeconds: shown, remainingSeconds: remaining,
            bubbleTime: formatPlaybackTime(shown), bubbleChapter: chapterTitle(atSeconds: shown)
        )
    }

    /// Whether the video surface is up: everywhere but over a stop, which its scrim replaces.
    public var showsVideo: Bool {
        if case .failed = phase { false } else { true }
    }

    /// Whether the surface's picture is visible. A cold cover hides it: a stream that is ready
    /// but held for the slide-in, or that has not reported playing yet, already has its first
    /// frame on the layer, and the cold scrim is a wash that frame reads through. A reload keeps
    /// what it began over: the frame of a film that was playing, nothing of one that never did.
    public var showsPicture: Bool {
        switch surface {
        case .idle, .loading(.cold), .failed: false
        case .loading(.reload(_, let picture)): picture
        case .playing: true
        }
    }

    /// Whether the loading scrim covers the video: while the stream opens or reloads, and while a
    /// playing stream stalls.
    public var showsLoadingScrim: Bool {
        switch phase {
        case .idle, .loading: true
        case .playing: showsStallScrim
        case .failed: false
        }
    }

    /// Whether the subtitles, the skip button and a failed switch's scrim may show: only over a
    /// playing stream.
    public var showsPlaybackOverlays: Bool { phase == .playing }

    /// What VoiceOver reads for the loading scrim: its caption, then the track it is switching to.
    public var loaderAccessibilityLabel: String {
        loaderSubtitle.map { "\(loaderTitle), \($0)" } ?? loaderTitle
    }
}
