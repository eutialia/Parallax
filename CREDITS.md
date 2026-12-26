# Credits & Third-Party Attributions

This file mirrors the in-app screen at Settings → About Parallax
(`Packages/ParallaxFeatures/Sources/ParallaxFeatures/Acknowledgements.swift`, checked by
`scripts/check-acknowledgements.sh` in CI so neither can silently miss a dependency).

## Swift package dependencies

| Component | License | Role |
|-----------|---------|------|
| [jellyfin-sdk-swift](https://github.com/jellyfin/jellyfin-sdk-swift) | *none declared upstream*¹ | Jellyfin API client |
| [Get](https://github.com/kean/Get) | MIT | HTTP transport (via the Jellyfin SDK) |
| [Nuke](https://github.com/kean/Nuke) | MIT | Image loading & caching |
| [libsmb2](https://github.com/sahlberg/libsmb2) 7.0.0 as changed in the fork [libsmb2-SwiftSMB](https://github.com/RuiNelson/libsmb2-SwiftSMB) (its `MODS.md` lists the changes), packaged for SwiftPM by [SwiftSMB](https://github.com/RuiNelson/SwiftSMB) (Apache-2.0; its PathWorks dependency is resolved but not linked) | LGPL-2.1 | SMB2/3 client |
| — embedded with libsmb2: [BearSSL](https://bearssl.org) AES-GCM | MIT | SMB3 encryption |
| [FFmpeg](https://ffmpeg.org) 8.1, prebuilt by [FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) (patches and build script in that repository) | LGPL-2.1 | Reads media containers so files AVPlayer cannot open reach it as HLS |
| — embedded with FFmpeg: [dav1d](https://code.videolan.org/videolan/dav1d) (BSD-2-Clause), [libzvbi](https://github.com/zapping-vbi/zvbi) teletext decoder (LGPL-2.1, two of its files MIT), [zimg](https://github.com/sekrit-twc/zimg) (WTFPL) | per component | Loaded by FFmpeg at launch |
| [SwiftNIO](https://github.com/apple/swift-nio) (+ swift-atomics, swift-collections, swift-system, swift-nio-transport-services) | Apache-2.0 | Local HTTP bridge for SMB playback |
| [libass](https://github.com/libass/libass) 0.17.5, prebuilt by [mpvkit/libass-build](https://github.com/mpvkit/libass-build) (build scripts MIT) | ISC | Client-side ASS/SSA subtitle renderer |
| — bundled with libass: [FreeType](https://freetype.org) (FTL), [HarfBuzz](https://github.com/harfbuzz/harfbuzz) (MIT), [FriBidi](https://github.com/fribidi/fribidi) (LGPL-2.1), [libunibreak](https://github.com/adah1972/libunibreak) (zlib) | per component | Font loading, shaping, BiDi, line breaking |

¹ The official Jellyfin Swift SDK currently publishes no license file. The Jellyfin
project distributes it for building clients, so the practical risk is small.

## Bundled fonts

| Component | License | Role |
|-----------|---------|------|
| [Noto Sans / Noto Serif](https://github.com/notofonts/latin-greek-cyrillic) 2.015 (Regular; Serif also SemiBold) | SIL OFL 1.1 | Subtitle typeface — Latin, Greek, Cyrillic (Vietnamese and Latin Extended included) |
| [Noto Sans CJK / Noto Serif CJK](https://github.com/notofonts/noto-cjk) 2.004 / 2.003 (Regular OTC) | SIL OFL 1.1 | Subtitle typeface — pan-CJK, JP/KR/SC/TC/HK faces (© Adobe) |
| [Noto per-script faces](https://notofonts.github.io) (Regular) | SIL OFL 1.1 | Subtitle typefaces — Thai, Arabic (Naskh), Hebrew, Devanagari, Bengali, Tamil, Telugu, Kannada, Malayalam, Gujarati, Oriya, Gurmukhi, Sinhala, Khmer, Lao, Myanmar, Georgian, Armenian |

All 40 files are shipped **unmodified** (verified against the upstream git blob hashes).
They live in the `ParallaxSubtitles` framework's `Fonts/` directory; the one shared OFL
text — which names every family it covers — ships separately as
`Parallax/Resources/Licenses/ofl-noto.txt`, because libass scans that font directory and
would try to open a `.txt` as a typeface.

No single file covers every script, so coverage is a routing problem rather than a
fallback one: the renderer classifies each run of a cue by Unicode script and names the
face for it explicitly (`ASS_FONTPROVIDER_NONE` leaves libass nothing to fall back to).

LGPL note (libsmb2, FFmpeg, libzvbi, FriBidi): Parallax meets the LGPL relink requirement. The whole app is
open source, so anyone can modify these libraries and rebuild them from this repository. FFmpeg
and libzvbi are also linked dynamically, as separate frameworks inside the app bundle.

## Jellyfin icon (`JellyfinGlyph`)

The Jellyfin mark shown beside the "Jellyfin Server" option (the Add Server menu in
Settings and the logged-out source picker) comes from the
[jellyfin-ux](https://github.com/jellyfin/jellyfin-ux) repository.

- **Source:** `logos/SVG/jellyfin-icon--flat-on-dark.svg`
- **© Jellyfin contributors**, licensed under
  [CC-BY-SA-4.0](https://creativecommons.org/licenses/by-sa/4.0/).
- Used **unmodified**, rendered as a monochrome template glyph solely to indicate
  interoperability with Jellyfin servers (nominative use). It is not Parallax's own
  brand mark; the app's identity is its own `BrandIcon`.
