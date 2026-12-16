import ParallaxCore

nonisolated extension Array where Element == PlayerViewModel.PlaylistEntry {
    /// The entries before and after the one with `id`: nil at the list's ends, and both nil when
    /// it isn't in the list.
    func neighbours(of id: ItemID) -> (previous: Element?, next: Element?) {
        guard let index = firstIndex(where: { $0.id == id }) else { return (nil, nil) }
        return (index > startIndex ? self[index - 1] : nil, index + 1 < endIndex ? self[index + 1] : nil)
    }
}
