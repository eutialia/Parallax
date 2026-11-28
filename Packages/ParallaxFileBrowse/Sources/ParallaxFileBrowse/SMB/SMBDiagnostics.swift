import ParallaxCore

/// The SMB layer's retained-log channels.
///
/// Sign-ins, listings and flushes are recorded, each bracketed `→` on entry and `←` on return.
/// Reads are not: a scrolling wall issues thousands, and they would push everything else out of
/// the file.
enum SMBDiagnostics {
    static let pool = Log.retained(category: "SMBPool")
    static let lister = Log.retained(category: "SMBLister")
}
