import SwiftUI

/// The player's explicit failure scrim — the loud half of the design's "failures
/// are loud, fallbacks are silent". One layout for both flavors: an audio-switch
/// failure (playback already fell back to the previous track and continues
/// underneath; retry / keep) and a fatal playback failure (retry / copy details /
/// close, with the raw error in a monospace block for support). The dim never
/// intercepts touches, so live chrome underneath stays usable in the non-fatal
/// flavor; only the centred content takes hits.
///
/// Buttons are supplied by the owner (they differ per flavor and platform) and are the HUD's own
/// `PlayerGlassChip`, active for the primary action.
///
/// App target only: pure SwiftUI, no platform conditionals.
struct PlayerErrorScrim<Buttons: View>: View {
    var title: String
    var message: String
    /// Raw diagnostics for the monospace support block (fatal flavor only).
    var details: String? = nil
    /// What VoiceOver announces as the scrim appears.
    var announcement: String
    var metrics: PlayerMetrics
    @ViewBuilder var buttons: Buttons

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    var body: some View {
        ZStack {
            PlayerScrimStyle.dim(PlayerScrimStyle.errorDim)
            content
                .opacity(entered ? 1 : 0)
                .offset(y: entered ? 0 : PlayerScrimStyle.riseOffset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : PlayerScrimStyle.rise) { entered = true }
            // VoiceOver focus may be on the video surface (mid-scrub or HUD hidden),
            // so the scrim's appearance is otherwise silent — announce the failure.
            AccessibilityNotification.Announcement(AttributedString(announcement)).post()
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            column
                .frame(maxWidth: metrics.errorBodyMaxWidth)
            // Outside the body column's max-width so the row never compresses the
            // buttons into wrapping; it sizes to its natural width.
            HStack(spacing: metrics.chipRowGap) {
                buttons
            }
            .fixedSize()
            .padding(.top, metrics.errorButtonsTop)
        }
        .multilineTextAlignment(.center)
        .padding(Space.s26)
    }

    private var column: some View {
        VStack(spacing: 0) {
            Image(systemName: "exclamationmark.triangle")
                .font(.player(metrics.errorGlyphSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: metrics.errorChipSize, height: metrics.errorChipSize)
                .glassEffect(.regular, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.player(metrics.titleSize, weight: .bold))
                .foregroundStyle(.white)
                .padding(.top, metrics.errorTitleTop)
            Text(message)
                .font(.player(metrics.errorBodySize))
                .foregroundStyle(Color.playerSecondary)
                .lineSpacing(metrics.errorBodySize * 0.3)
                .padding(.top, metrics.errorBodyTop)
            if let details {
                Text(details)
                    .font(.player(metrics.errorDetailSize, design: .monospaced))
                    .foregroundStyle(Color.playerSecondary)
                    .lineSpacing(metrics.errorDetailSize * 0.5)
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
                    .padding(.horizontal, metrics.errorDetailPadX)
                    .padding(.vertical, metrics.errorDetailPadY)
                    .background(Color.playerFill, in: detailShape)
                    .overlay { detailShape.strokeBorder(Color.playerHairline, lineWidth: 1) }
                    .frame(maxWidth: metrics.errorDetailMaxWidth)
                    .padding(.top, metrics.errorDetailTop)
            }
        }
    }

    private var detailShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: metrics.errorDetailRadius, style: .continuous)
    }
}

#Preview("Playback Stopped") {
    GeometryReader { geo in
        let metrics = PlayerMetrics.forSurface(geo.size)
        PlayerErrorScrim(
            title: "Playback Stopped",
            message: "Couldn’t decode that file.",
            details: "playback: assetNotPlayable\nffmpeg: hevc — concealing errors in frame 18342",
            announcement: "Playback Stopped. Couldn’t decode that file.",
            metrics: metrics
        ) {
            PlayerGlassChip(systemImage: "arrow.clockwise", label: "Try Again", isActive: true,
                            metrics: metrics, accessibilityLabel: "Try Again") {}
            PlayerGlassChip(systemImage: nil, label: "Copy Details", metrics: metrics,
                            accessibilityLabel: "Copy Details") {}
            PlayerGlassChip(systemImage: nil, label: "Close", metrics: metrics,
                            accessibilityLabel: "Close") {}
        }
    }
    .background(.black)
    .environment(\.colorScheme, .dark)
}

// Over the HUD's own chips, which stay up under this flavor: the buttons and the chips are the
// same height.
#Preview("Couldn’t Switch Audio") {
    GeometryReader { geo in
        let metrics = PlayerMetrics.forSurface(geo.size)
        ZStack(alignment: .bottomLeading) {
            PlayerScrimStyle.previewBed
            HStack(spacing: metrics.chipRowGap) {
                PlayerGlassChip(systemImage: "waveform", label: "English", sub: "Stereo",
                                metrics: metrics, accessibilityLabel: "Audio") {}
                PlayerGlassChip(systemImage: "captions.bubble", label: "French",
                                metrics: metrics, accessibilityLabel: "Subtitles") {}
            }
            .padding(.horizontal, metrics.padX)
            .padding(.bottom, metrics.chipsBottom)
            PlayerErrorScrim(
                title: "Couldn’t Switch Audio",
                message: "The English · 5.1 source didn’t respond. Playback stayed on English · Stereo. Nothing was lost.",
                announcement: "Couldn’t Switch Audio. The English · 5.1 source didn’t respond.",
                metrics: metrics
            ) {
                PlayerGlassChip(systemImage: "arrow.clockwise", label: "Try Again", isActive: true,
                                metrics: metrics, accessibilityLabel: "Try Again") {}
                PlayerGlassChip(systemImage: nil, label: "Keep Current Track", metrics: metrics,
                                accessibilityLabel: "Keep Current Track") {}
            }
        }
    }
    .environment(\.colorScheme, .dark)
}
