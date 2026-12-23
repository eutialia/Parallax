/// A titled group's header on a scrolling wall: its title, the count beside it, and what VoiceOver
/// reads for the two as one header.
public nonisolated struct SectionHeading: Equatable, Sendable {
    public let title: String
    /// Shown beside the title. Nil when the count means nothing yet: a section that failed to load
    /// has no number to report.
    public let count: Int?
    private let noun: String

    /// `noun` is what VoiceOver counts: "5 results", "1 item".
    public init(title: String, count: Int?, noun: String) {
        self.title = title
        self.count = count
        self.noun = noun
    }

    public init(title: String) { self.init(title: title, count: nil, noun: "") }

    /// "Shows, 5 results": one header stop instead of the title and then a stray number.
    public var accessibilityLabel: String {
        guard let count else { return title }
        return "\(title), \(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
