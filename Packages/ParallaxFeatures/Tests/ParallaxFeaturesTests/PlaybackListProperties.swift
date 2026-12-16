import Testing

/// The list of videos around the one playing, as pure functions of a listing and a sort.
@Suite("Playback list properties")
struct PlaybackListProperties {
    @Test("the share list is the folder's videos in the sort's order, and a new listing gives what a fresh build does",
          .disabled("Pending"))
    func incrementalEqualsFresh() {}

    @Test("previous and next are the playing item's neighbours in the list, and nil at its ends", .disabled("Pending"))
    func neighbours() {}
}
