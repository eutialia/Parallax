/// A license text the app bundles as a plain-text resource under `Resources/Licenses/`. The raw value
/// is the resource's base name; the texts are verbatim upstream LICENSE files (copyright lines
/// included), so the MIT/Apache "text must accompany redistributions" terms are met by the app
/// binary itself.
public nonisolated enum LicenseDoc: String, Hashable, Sendable {
    case gpl3 = "gpl-3.0"
    case lgpl21 = "lgpl-2.1"
    case apache2 = "apache-2.0"
    case mitNuke = "mit-nuke"
    case mitGet = "mit-get"
    case ccBySa4 = "cc-by-sa-4.0"
    case iscLibass = "isc-libass"
    case oflNoto = "ofl-noto"

    public var displayName: String {
        switch self {
        case .gpl3: "GNU General Public License v3"
        case .lgpl21: "GNU Lesser General Public License v2.1"
        case .apache2: "Apache License 2.0"
        case .mitNuke, .mitGet: "MIT License"
        case .ccBySa4: "Creative Commons BY-SA 4.0"
        case .iscLibass: "ISC License"
        case .oflNoto: "SIL Open Font License 1.1"
        }
    }
}

/// One credited third-party component on the About screen. Mirrors CREDITS.md; the CI drift check
/// (`scripts/check-acknowledgements.sh`) fails when a `Package.resolved` identity appears in the
/// dependency graph without being listed in an entry's `packageIdentities` here.
public nonisolated struct Acknowledgement: Identifiable, Hashable, Sendable {
    public let name: String
    /// `Package.resolved` identities this entry covers (empty for non-SPM credits like artwork).
    let packageIdentities: [String]
    public let role: String
    /// Display label for the license; kept separate from `license` because jellyfin-sdk-swift has
    /// no upstream license file to bundle.
    let licenseName: String
    public let license: LicenseDoc?
    /// Upstream home, shown as plain text (tvOS has no browser, so nothing here is a tappable link).
    let url: String
    public var id: String { name }

    /// The About row's line under the name: the license, then where the component lives.
    public var rowSubtitle: String { "\(licenseName) · \(url)" }
    /// Whether the row opens the license's full text. A credit with none bundled opens nothing.
    public var opensLicense: Bool { license != nil }
    /// What VoiceOver says a row that opens its license does.
    public static let opensLicenseHint = "Shows the full license text"
    /// The license page's heading: the component and what it does here.
    public var licenseHeading: String { "\(name) · \(role)" }
    /// The license page's line under the heading: where the component lives, and its license.
    public var licenseSource: String { "\(url) · \(license?.displayName ?? licenseName)" }

    /// Parallax's own entry — drives the About screen's License row, so the GPL text screen
    /// carries the same attribution header as every third-party one.
    public static let parallax = Acknowledgement(
        name: "Parallax",
        packageIdentities: [],
        role: "This app",
        licenseName: "GPLv3",
        license: .gpl3,
        url: "github.com/eutialia/Parallax"
    )

    public static let all: [Acknowledgement] = [
        Acknowledgement(
            name: "jellyfin-sdk-swift",
            packageIdentities: ["jellyfin-sdk-swift"],
            role: "Jellyfin API client",
            licenseName: "No license declared upstream",
            license: nil,
            url: "github.com/jellyfin/jellyfin-sdk-swift"
        ),
        Acknowledgement(
            name: "Get",
            packageIdentities: ["get"],
            role: "HTTP transport, via the Jellyfin SDK",
            licenseName: "MIT",
            license: .mitGet,
            url: "github.com/kean/Get"
        ),
        Acknowledgement(
            name: "Nuke",
            packageIdentities: ["nuke"],
            role: "Image loading & caching",
            licenseName: "MIT",
            license: .mitNuke,
            url: "github.com/kean/Nuke"
        ),
        Acknowledgement(
            name: "libsmb2",
            packageIdentities: ["swiftsmb", "pathworks"],
            role: "SMB2/3 client, packaged by SwiftSMB, with BearSSL",
            licenseName: "LGPL-2.1",
            license: .lgpl21,
            url: "github.com/RuiNelson/libsmb2-SwiftSMB"
        ),
        Acknowledgement(
            name: "FFmpeg",
            // Prebuilt dynamic frameworks from FFmpegBuild, which also carries its patches
            // and the build script that reproduces them. dav1d (BSD-2-Clause), libzvbi's
            // teletext decoder (LGPL-2.1, two files MIT) and zimg (WTFPL) are embedded because
            // FFmpeg loads them. Their texts ship in the upstream repository linked from CREDITS.md.
            packageIdentities: ["ffmpegbuild"],
            role: "Reads media containers so files AVPlayer cannot open reach it as HLS, with dav1d, libzvbi and zimg",
            licenseName: "LGPL-2.1 (+ BSD-2-Clause / MIT / WTFPL components)",
            license: .lgpl21,
            url: "ffmpeg.org"
        ),
        Acknowledgement(
            name: "SwiftNIO",
            packageIdentities: [
                "swift-nio", "swift-nio-transport-services",
                "swift-atomics", "swift-collections", "swift-system",
            ],
            role: "Local HTTP bridge for SMB playback",
            licenseName: "Apache-2.0",
            license: .apache2,
            url: "github.com/apple/swift-nio"
        ),
        Acknowledgement(
            name: "libass",
            // Prebuilt static xcframeworks from mpvkit's libass-build (build scripts
            // MIT); the rendering stack it bundles carries each component's own
            // license — FreeType (FTL), HarfBuzz (MIT), FriBidi (LGPL-2.1, text
            // bundled above), libunibreak (zlib). Full texts ship in each upstream
            // repository linked from CREDITS.md.
            packageIdentities: ["libass-build"],
            role: "Client-side ASS/SSA subtitle renderer, with FreeType, HarfBuzz, FriBidi and libunibreak",
            licenseName: "ISC (+ FTL / MIT / LGPL-2.1 / zlib components)",
            license: .iscLibass,
            url: "github.com/libass/libass"
        ),
        Acknowledgement(
            name: "Noto fonts",
            // Bundled unmodified inside ParallaxSubtitles (the files ship in the
            // framework's Fonts/ directory; the license text ships here, because
            // libass scans that directory and would try to open a .txt as a face).
            // One entry and one license text: every Noto release is under the same
            // OFL, and the covered families are named inside that text.
            packageIdentities: [],
            role: "Subtitle typefaces: Noto Sans/Serif, Noto Sans/Serif CJK (© Adobe), and one face each for other writing systems",
            licenseName: "SIL OFL 1.1",
            license: .oflNoto,
            url: "notofonts.github.io"
        ),
        Acknowledgement(
            name: "Jellyfin icon",
            packageIdentities: [],
            role: "“Works with Jellyfin” glyph, © Jellyfin contributors, used unmodified",
            licenseName: "CC-BY-SA-4.0",
            license: .ccBySa4,
            url: "github.com/jellyfin/jellyfin-ux"
        ),
    ]
}
