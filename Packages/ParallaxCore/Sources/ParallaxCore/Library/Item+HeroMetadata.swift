public extension Item {
    /// The Home hero's year and runtime line, shown when the item has no overview blurb.
    var heroMetadataLine: String? {
        switch self {
        case .movie(let m):
            let parts = [m.year.map(String.init), DetailMetadata.runtime(m.runtime)].compactMap(\.self)
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .series(let s):
            return s.year.map(String.init)
        case .episode:
            // Episodes never headline a hero; they are only its hidden Play targets.
            return nil
        }
    }
}
