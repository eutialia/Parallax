import Testing

/// What a case needs that GitHub's Macs do not have. The `CI` test plan leaves these cases out, and
/// the `Packages` plan runs them.
extension Tag {
    /// Docker, which starts the real server the case signs in to. A virtual Mac cannot run it.
    @Tag public static var needsContainer: Self
    /// The HEVC encoder a delivery converts video with.
    @Tag public static var needsVideoEncoder: Self
    /// A machine fast enough to show every picture of a playing file on time.
    @Tag public static var playsInRealTime: Self
}
