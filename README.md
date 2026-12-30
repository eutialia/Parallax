# Parallax

A native media player for iPhone, iPad, and Apple TV, built for [Jellyfin](https://jellyfin.org) servers and for SMB and WebDAV shares on a NAS. Swift and SwiftUI. Requires iOS, iPadOS, or tvOS 27.

## Screenshots

From the App Store listing.

| Subtitles | Home | Detail | Library |
|-----------|------|--------|---------|
| ![Subtitles](docs/screenshots/iphone-subtitles.jpg) | ![Home](docs/screenshots/iphone-home.jpg) | ![Detail](docs/screenshots/iphone-detail.jpg) | ![Library](docs/screenshots/iphone-library.jpg) |

| iPad home | iPad detail |
|-----------|-------------|
| ![iPad home](docs/screenshots/ipad-home.jpg) | ![iPad detail](docs/screenshots/ipad-detail.jpg) |

![Apple TV](docs/screenshots/tv-home.jpg)

## Features

- Sign in to multiple Jellyfin servers, with a password or Quick Connect
- Continue Watching, Next Up, watched state, and favorites stay in sync across every screen
- Plays files directly when the format is compatible and falls back to remux or transcode when it isn't
- Browses SMB and WebDAV shares and plays straight from them, with Bonjour discovery for SMB. No media server required.
- Plays MKV, AVI, WMV, RMVB, TS, and other files that Apple's player can't open from a share. Parallax repackages them on the device, and converts the audio or video only when the device can't decode it.
- Thumbnails while you scrub, and a shelf of episodes, chapters, or the folder's other videos under the seek bar
- Films on a share keep their place, show progress in the folder, and lead into the next video
- One audio and subtitle language for every source, external subtitle matching, and subtitle styling with a live preview
- iPad sidebar layout, Liquid Glass, BlurHash artwork placeholders

## Known limitations

Problems Parallax can't fix on its own, or could only fix with trade-offs it doesn't want to make:

- **Jellyfin 12.0 or newer is required.** Parallax refuses older servers when you add them.
- **No seamless quality switching.** Jellyfin serves one rendition per session; there is no adaptive ladder to move across. Changing quality opens a new stream, with a brief reload.
- **TrueHD Atmos doesn't survive transcoding.** Apple's player can't take a TrueHD bitstream, so the server re-encodes it to AAC 5.1. Spatial audio still works, but the Atmos object metadata is gone. Dolby Digital Plus (E-AC-3) Atmos passes through intact.
- **Dual-layer Dolby Vision (profile 7) plays as HDR10.** Apple hardware can't use the enhancement layer, so the server sends the HDR10 base layer.
- **Older formats are converted.** Apple's decoder can't open VC-1, MPEG-2, WMV, RealVideo, and similar older formats. A Jellyfin server transcodes them. From a share, Parallax converts them on the device.
- **Picture subtitles on a share aren't drawn yet.** PGS, VobSub, and DVB subtitles in a file on an SMB or WebDAV share don't show. Text subtitles (SRT, ASS, WebVTT) do. On Jellyfin, the server burns picture subtitles into the video.

## Get it

Parallax is on the [App Store][app-store]. The App Store build is compiled from this repository; the price covers the Apple developer membership and ongoing development.

To build it yourself you need Xcode 27. Clone the repo, open `Parallax.xcodeproj`, and run; simulator builds work as-is. For device builds, supply your signing team once (it stays out of git): `echo 'DEVELOPMENT_TEAM = YOURTEAMID' > Config/Signing.local.xcconfig`. App logic lives in the local Swift packages under `Packages/`; the app target is UI and wiring.

## License

Parallax is open source under the [GNU GPLv3](LICENSE).

You can read, build, modify, and run it, and redistribute it under the GPL's terms. One consequence is worth spelling out: Apple's App Store terms are incompatible with the GPL, so only the copyright holder can publish this app there. If someone else uploads Parallax or a derivative to the App Store, paid or free, that violates the license and I will have it taken down. If you just want the app without building it, buy the [App Store version][app-store].

## Contributing

Bug reports and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Contributions need a small extra license grant so the App Store build can keep shipping. It's explained there.

## Credits

Third-party components and attributions are listed in [CREDITS.md](CREDITS.md).

[app-store]: https://apps.apple.com/app/id6796474963
