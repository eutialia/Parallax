import JellyfinAPI

/// The segment kinds a player shows no button for, which a server with an intro-skipper or a
/// commercial detector still marks.
extension FakeJellyfinServer {
    /// `title` carries a preview from `start` to `end` seconds in.
    @discardableResult
    public func preview(of title: String, from start: Int, to end: Int) -> Self {
        mutate(title) { item in item.markers.append((.preview, start, end)) }
        return self
    }

    /// `title` carries a commercial break from `start` to `end` seconds in.
    @discardableResult
    public func commercial(of title: String, from start: Int, to end: Int) -> Self {
        mutate(title) { item in item.markers.append((.commercial, start, end)) }
        return self
    }
}
