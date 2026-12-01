/// A titled group of rows on a list screen. It exists only with rows in it: an empty group would
/// draw its title over nothing.
public nonisolated struct RowGroup<Row> {
    public let title: String
    public let footer: String?
    public let rows: [Row]

    public init?(title: String, footer: String? = nil, rows: [Row]) {
        guard !rows.isEmpty else { return nil }
        self.title = title
        self.footer = footer
        self.rows = rows
    }
}

extension RowGroup: Equatable where Row: Equatable {}
extension RowGroup: Sendable where Row: Sendable {}
