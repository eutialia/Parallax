import ParallaxCore

nonisolated extension Array where Element == Item {
    /// This list with `item` kept in it: as it is when the list holds it, else placed right after
    /// the nearest item before it in `earlier` that this list still holds, or first when none is.
    func keeping(_ item: Item, placedAsIn earlier: [Item]) -> [Item] {
        guard !contains(where: { $0.id == item.id }) else { return self }
        let before = earlier.prefix { $0.id != item.id }
        let anchor = before.last { candidate in contains { $0.id == candidate.id } }
        let at = anchor.flatMap { anchor in firstIndex { $0.id == anchor.id }.map { $0 + 1 } } ?? 0
        return Array(self[..<at]) + [item] + self[at...]
    }
}

nonisolated extension Array where Element == PlayerViewModel.PlaylistEntry {
    /// The entries before and after the one with `id`: nil at the list's ends, and both nil when
    /// it isn't in the list.
    func neighbours(of id: ItemID) -> (previous: Element?, next: Element?) {
        guard let index = firstIndex(where: { $0.id == id }) else { return (nil, nil) }
        return (index > startIndex ? self[index - 1] : nil, index + 1 < endIndex ? self[index + 1] : nil)
    }
}
