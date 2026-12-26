import Foundation

/// Font facts callers need to reason about how libass will SIZE text.
public enum SubtitleFontMetrics {

    /// The divisor libass' VSFilter-style sizing applies to `family`: the OS/2
    /// win box (usWinAscent+usWinDescent) over the em, read from the bundled
    /// face carrying that family. A font declaring a 1.45 box renders an em at
    /// 69% of the requested size — so a caller that wants "the size that
    /// RENDERS equals the size I tuned" must multiply its scale by this factor.
    /// 1 for a family the bundle doesn't carry, which libass resolves through
    /// `default_family` anyway.
    public static func emBoxFactor(forFamily family: String) -> Double {
        SubtitleFontBundle.emBox(forFamily: family) ?? 1
    }
}
