import Testing

/// The list of videos around the one playing, as pure functions of a listing and a sort.
@Suite("Playback list properties")
struct PlaybackListProperties {
    @Test("previous and next are the playing item's neighbours in the list, and nil at its ends", .disabled("Pending"))
    func neighbours() {}
}
