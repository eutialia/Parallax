import Foundation
import JellyfinAPI
import ParallaxCore

/// Translates `DeviceCapabilities` into the Jellyfin SDK wire-format `DeviceProfile`.
///
/// ## Two-tier DirectPlay authoring (Phase 5)
///
/// The profile encodes two direct-play tiers:
///
/// 1. **AVKit tier** — the containers (`mp4,mov`) and codecs probed into `capabilities.avPlayer`.
///    When a file is in a non-AVKit container (e.g. MKV) but carries an AVKit-compatible
///    video codec, no entry matches → the server remuxes to HLS and the AVKit path
///    handles it (preserving HDR/DV/Atmos).
///
/// 2. **Transcode floor** — HLS fallback for anything direct play does not cover, in the codecs
///    `AVPlayerSupport.hlsVideoCodecs` and `hlsAudioCodecs` list.
///
/// ## `hls` divergence (preserved)
///
/// `hls` is NOT in the DirectPlay container strings. It is a transcode delivery format,
/// not a source container. `AVPlayerSupport.containers` lists `.hls` because AVPlayer plays
/// it; the translator subtracts it so it never reaches the wire profile.
enum DeviceProfileTranslator {
    static func deviceProfile(from capabilities: DeviceCapabilities) -> DeviceProfile {
        var directPlayProfiles = [DirectPlayProfile]()

        // 1. AVKit tier — hardware-native direct play
        directPlayProfiles.append(avKitDirectPlay(from: capabilities))

        // Serialize the device's max bitrate. Sending nil does NOT mean
        // "unlimited" — Jellyfin then applies an 8 Mbps default, which forces a
        // full re-encode (1080p + HDR→SDR tone-map) of any 4K HDR source rather
        // than a stream-copy. With the real ceiling declared, the server copies
        // the bitstream when it fits (verified: a 4K HDR10/PQ HLS variant is
        // offered once the budget ≥ source bitrate). Same value for static
        // (direct-play) and streaming (transcode/remux) so neither path is
        // silently throttled to the default.
        let maxBitrate = Int(capabilities.maxBitrate.rawValue)
        // containerProfiles/id/name/maxStaticMusicBitrate/musicStreamingTranscodingBitrate are
        // left nil by design: video-only client, server defaults suffice.
        return DeviceProfile(
            codecProfiles: codecProfiles(for: capabilities),
            directPlayProfiles: directPlayProfiles,
            maxStaticBitrate: maxBitrate,
            maxStreamingBitrate: maxBitrate,
            subtitleProfiles: subtitleProfiles(for: capabilities),
            transcodingProfiles: [transcodingProfile(for: capabilities)]
        )
    }

    // MARK: — Private: DirectPlay tiers

    private static func avKitDirectPlay(from capabilities: DeviceCapabilities) -> DirectPlayProfile {
        let videoCodecs = capabilities.avPlayer.videoCodecs
            .map(\.rawValue).sorted().joined(separator: ",")
        let audioCodecs = capabilities.avPlayer.audioCodecs
            .map(\.rawValue).sorted().joined(separator: ",")
        // Subtract .hls — it is a transcode delivery format, not a direct-play source
        // container, so it must not reach the Jellyfin wire profile.
        let containers = capabilities.avPlayer.containers.subtracting([.hls])
            .map(\.rawValue).sorted().joined(separator: ",")

        return DirectPlayProfile(
            audioCodec: audioCodecs,
            container: containers,
            type: .video,
            videoCodec: videoCodecs
        )
    }

    // MARK: — Private: Transcode floor

    private static func transcodingProfile(for capabilities: DeviceCapabilities) -> TranscodingProfile {
        TranscodingProfile(
            protocol: .hls,
            audioCodec: capabilities.avPlayer.hlsAudioCodecs.map(\.rawValue).joined(separator: ","),
            // fMP4, NOT mpegts — even though mpegts would fix the subtitle desync.
            // AVPlayer only decodes HEVC in fMP4; Apple's HLS spec bans HEVC-in-TS, so
            // a `ts` transcode black-screens every HEVC remux/transcode while audio +
            // subs keep playing (verified on device 2026-06-26; cf. Swiftfin#1805). A
            // video-copy remux still restarts at a keyframe on seek (see
            // `PlayerViewModel.seek(to:)`).
            container: "mp4",
            context: .streaming,
            // Client-side subtitle rendering: we fetch each text subtitle as a
            // sidecar VTT and draw it ourselves through one overlay
            // we fully control — own styling today, user-customizable
            // size/position/color later — so the server must NOT embed a legible
            // group for AVPlayer to auto-select underneath it.
            enableSubtitlesInManifest: false,
            // Request up to 7.1 (8ch) on every transcode. Audio channel layout
            // is output-side: iOS/tvOS hand AVPlayer the full multichannel bed
            // and downmix for the speaker / spatialize for AirPods / re-render
            // on route change — live, free, no re-negotiation. So we never clamp
            // channels to the current route (that would strand a mid-playback
            // headphone switch on a stereo stream); we always deliver the widest
            // bed and let the OS adapt. Without this Jellyfin defaults the
            // transcode to 5.1 and downmixes 7.1 sources.
            maxAudioChannels: "8",
            // Serve the playlist as soon as two segments exist instead of the
            // server's larger default wait — AVPlayer needs about that much to
            // start anyway, so the extra segments only delayed first frame.
            minSegments: 2,
            // Measured: the server holds its first answer until one whole segment is written, about
            // 2 s at its default length and under 1 s at this one. A copied stream is still cut only
            // at keyframes, so a file whose keyframes are further apart gains nothing.
            segmentLength: 2,
            type: .video,
            videoCodec: capabilities.avPlayer.hlsVideoCodecs.map(\.rawValue).joined(separator: ",")
        )
    }

    // MARK: — Private: SubtitleProfiles

    private static func subtitleProfiles(for capabilities: DeviceCapabilities) -> [SubtitleProfile] {
        // Text subtitles are delivered EXTERNAL only — never in-manifest. Advertising
        // `vtt/.hls` made the server embed the source's *default* subtitle as an
        // in-manifest WebVTT track on a transcode (even with no subtitle requested);
        // AVPlayer auto-selected and rendered it mis-timed (jellyfin#16647), stacked
        // under our own sidecar overlay and impossible to turn off. With external-only
        // the transcode manifest carries no legible group, and each text sub is fetched
        // as a correctly-timed sidecar VTT (see PlaybackInfoService.subtitleStreamURLs).
        var profiles: [SubtitleProfile] = [
            SubtitleProfile(format: "vtt", method: .external),
            SubtitleProfile(format: "srt", method: .external),
        ]

        // ASS stays external — a text format, fetched + drawn client-side like VTT/SRT.
        profiles.append(SubtitleProfile(format: "ass", method: .external))

        // PGS/VobSub/DVD/DVB are IMAGE formats — there is no text to hand back as a
        // sidecar VTT, so `.external` could never actually match server-side (it
        // silently fell through to the server's own terminal fallback, which already
        // IS burn-in). Declaring `.encode` makes that explicit: the server renders
        // the subtitle into the video and the client just gets a plain HLS stream
        // with no sub track to select. It's the only way an image sub is ever
        // selectable on the transcode path (PlaybackInfoService/PlayerViewModel gate
        // this behind an explicit user pick — burn-in forces a full re-encode, and
        // can even turn an HDR source SDR server-side; jellyfin-tizen#202 — so it's
        // opt-in, never a default). Direct play never asks the server for these: an
        // image sub there is the engine's own embedded track, if AVPlayer exposes one.
        //
        // One profile per REAL codec identifier: the server matches a profile by
        // string equality against the stream's own codec, so the short marketing
        // spellings this used to send ("pgs", "vobsub") could never match the
        // "pgssub"/"hdmv_pgs_subtitle"/"dvdsub"/… a server actually reports. The
        // list is shared with `MediaStreamInfo.isImageSubtitle`, so what the app
        // calls an image sub and what the profile declares can't drift apart.
        profiles.append(
            contentsOf: MediaStreamInfo.imageSubtitleCodecs.map {
                SubtitleProfile(format: $0, method: .encode)
            }
        )

        return profiles
    }

    // MARK: — Private: CodecProfiles

    private static func codecProfiles(for capabilities: DeviceCapabilities) -> [CodecProfile] {
        // Keep the server from direct-playing a stream the hardware can't decode.
        //
        // H.264: gate on VideoProfile (the approach Swiftfin's AVKit profile and
        // jellyfin-web both ship), so the server transcodes what the decoder
        // rejects (kVTVideoDecoderBadDataErr / -8969 → black video) instead of
        // serving it. "high 10" is allowed where the probe decoded a 10-bit frame,
        // as on an M4; "high 4:2:2" and "high 4:4:4" are not probed and stay out. Profile
        // gating catches the whole undecodable class, not just bit depth.
        //
        // HEVC: 10-bit (Main 10) IS hardware-decodable, so cap on bit depth —
        // 12-bit masters transcode. Gate the profile too: VideoToolbox decodes
        // Main/Main10 only, not the Range Extensions (RExt) or Screen Content
        // Coding (SCC) profiles some encoders emit for 4:4:4/4:2:2 or
        // lossless-leaning masters. Without the profile gate, a RExt/SCC stream
        // still passes the bit-depth check (it's often 8- or 10-bit), the
        // server stream-copies it, and AVPlayer black-screens on the
        // undecodable bitstream — Swiftfin gates the same way. HDR itself is
        // left to the server/AVPlayer tone-mapping path.
        //
        // isRequired:false matches the ecosystem; for a probed stream the
        // condition gates regardless, and false only avoids a needless transcode
        // when the server couldn't read the profile/bit depth.
        //
        // Width/Height cap every video codec at capabilities.maxResolution —
        // e.g. a source above the device's declared ceiling (4K today) gets
        // downscaled server-side instead of direct-played oversized.
        //
        // VideoRangeType gates which HDR flavours may be DELIVERED AS-IS
        // (direct play / the AVKit remux tier stream-copies the source video).
        // Dolby Vision without a decodable base layer is the killer: a DV remux
        // passes the bit-depth gate as plain HEVC, AVPlayer accepts the manifest,
        // then the video decoder rejects every sample. Profile 7 (`DOVIWithEL`)
        // is never decodable here; the With-HDR10/SDR/HLG variants carry a base
        // layer AVPlayer plays. Anything outside the list (incl. `DOVIInvalid`)
        // transcodes. Profile 5 (`DOVI`, bare — no fallback layer at all) is
        // ALSO never decodable by a base-layer path, but unlike the others it's
        // fine on hardware that can decode Dolby Vision natively — see the
        // conditional append below.
        //
        // The whitelist is otherwise deliberately STATIC — not conditional on
        // probed HDR support: per TN3145 AVPlayer tone-maps HDR optimally on
        // ANY Apple device, so HDR10/HLG are safe to deliver even to an SDR
        // display. Gating them on the probe condemned an Apple TV running its
        // UI in SDR to a server-side 4K tone-map re-encode that couldn't
        // sustain realtime — endless buffering with -12889 segment timeouts
        // (device-diagnosed 2026-06-10, `reason: VideoCodecNotSupported` on
        // plain HDR10 content).
        var hevcRanges = "SDR|HDR10|HDR10Plus|HLG|DOVIWithSDR|DOVIWithHDR10|DOVIWithHDR10Plus|DOVIWithHLG"
        // Bare P5 is the one HDR flavour that DOES need the probe: it has no
        // fallback base layer, so declaring it unconditionally would make the
        // server hand it to hardware that can't decode Dolby Vision at all.
        // `LiveCapabilityProbe.hdrSupport()` only reports `.dolbyVision` when
        // VideoToolbox confirms hardware DV decode — see that file for why the
        // once-standard `AVPlayer.availableHDRModes` check no longer applies
        // (deprecated iOS/tvOS 26). Apple hardware decodes P5 straight out of
        // fMP4, so once declared, the server stream-copies it instead of
        // force-re-encoding the way it does for clients that don't declare DOVI.
        if capabilities.hdr.contains(.dolbyVision) {
            hevcRanges += "|DOVI"
        }

        let resolutionConditions = [
            ProfileCondition(
                condition: .lessThanEqual,
                isRequired: false,
                property: .width,
                value: String(capabilities.maxResolution.width)
            ),
            ProfileCondition(
                condition: .lessThanEqual,
                isRequired: false,
                property: .height,
                value: String(capabilities.maxResolution.height)
            ),
        ]

        // Apple's AV1 decoder handles Main profile only, and the probe's MIME check
        // cannot see profiles.
        let av1Profile = CodecProfile(
            codec: "av1",
            conditions: [
                ProfileCondition(
                    condition: .equalsAny,
                    isRequired: false,
                    property: .videoProfile,
                    value: "main"
                ),
                ProfileCondition(
                    condition: .lessThanEqual,
                    isRequired: false,
                    property: .videoBitDepth,
                    value: "10"
                ),
                ProfileCondition(
                    condition: .equalsAny,
                    isRequired: false,
                    property: .videoRangeType,
                    value: "SDR|HDR10|HDR10Plus|HLG"
                ),
            ] + resolutionConditions,
            type: .video
        )

        return [
            CodecProfile(
                codec: "h264",
                conditions: [
                    ProfileCondition(
                        condition: .equalsAny,
                        isRequired: false,
                        property: .videoProfile,
                        value: "high|main|baseline|constrained baseline"
                            + (capabilities.avPlayer.decodesH264High10 ? "|high 10" : "")
                    ),
                    // H.264 HDR isn't an AVPlayer thing; DV-on-AVC (profile 9)
                    // only passes with an SDR base. Swiftfin parity.
                    ProfileCondition(
                        condition: .equalsAny,
                        isRequired: false,
                        property: .videoRangeType,
                        value: "SDR|DOVIWithSDR"
                    ),
                ] + resolutionConditions,
                type: .video
            ),
            CodecProfile(
                codec: "hevc",
                conditions: [
                    ProfileCondition(
                        condition: .lessThanEqual,
                        isRequired: false,
                        property: .videoBitDepth,
                        value: "10"
                    ),
                    // Deliberately not the server's "main 10" spelling. On a match, Jellyfin
                    // narrows the transcode's hevc-profile to the source's own profile, labels
                    // its SDR re-encode fallback variant hvc1.2 (Main 10), and an HDR iPad's
                    // AVPlayer then picks that variant over the stream copy. The cost:
                    // Main 10 mp4/mov misses direct play and goes out as an HLS copy.
                    ProfileCondition(
                        condition: .equalsAny,
                        isRequired: false,
                        property: .videoProfile,
                        value: "main|main10"
                    ),
                    ProfileCondition(
                        condition: .equalsAny,
                        isRequired: false,
                        property: .videoRangeType,
                        value: hevcRanges
                    ),
                ] + resolutionConditions,
                type: .video
            ),
        ] + (capabilities.avPlayer.videoCodecs.contains(.av1) ? [av1Profile] : [])
    }
}
