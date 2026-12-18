import CoreGraphics
import Foundation
import ParallaxCore
import ParallaxJellyfin

/// A chapter in the Chapters shelf: its picture, and under it what it is called and where it
/// starts.
public nonisolated struct PlayerChapterCard: Equatable, Identifiable, Sendable {
    public let id: Chapter.ID
    /// The chapter's name, then its start, "1:02:10".
    public let text: TileText
    /// The playhead is in this chapter.
    public let isSelected: Bool
    /// Nil when there is no picture to show: the card shows a plain box reading `number`.
    public let picture: PlayerChapterPicture?
    /// Its place in the film, "1" for the first.
    public let number: String
    let chapter: Chapter
}

/// What a chapter card shows.
public nonisolated enum PlayerChapterPicture: Equatable, Sendable {
    /// The picture the server made of the chapter.
    case image(ImageRef)
    /// The film's frame at the chapter's start, which `PlayerViewModel.chapterFrame(for:pixelHeight:)`
    /// reads: a Jellyfin trickplay frame, or a frame decoded from a share film.
    case frame
}

/// The Episodes shelf: the series' seasons, the one shown, and the episodes of each season asked
/// for, as far as they have loaded.
public nonisolated struct PlayerSeasonShelf: Equatable, Sendable {
    public enum Episodes: Equatable, Sendable {
        case loading
        case loaded([Episode])
        /// What to tell the user; choosing the season again retries.
        case failed(String)
    }

    public internal(set) var seasons: [Season]
    public internal(set) var shown: ItemID
    var loads: [ItemID: Episodes]

    /// What the season menu reads: the shown season's name, while there is more than one season
    /// to choose.
    var menuTitle: String? {
        guard seasons.count > 1 else { return nil }
        return seasons.first { $0.id == shown }?.name
    }
    /// The shown season's episodes.
    public var episodes: Episodes { loads[shown] ?? .loading }
}

extension PlayerViewModel {
    /// The shelf's tabs: Episodes for a Jellyfin episode, Videos for a share film whose folder
    /// holds another video, Chapters for anything with chapters. A tab with nothing in it is
    /// absent. Chapters waits for the player to accept commands, as the chips do: a chapter seeks
    /// within the stream, and while it loads there is nothing to seek.
    public var shelfTabs: [PlayerShelfTab] {
        [
            playingEpisode != nil ? .episodes : nil,
            listedVideos.count > 1 ? .videos : nil,
            chapters.isEmpty || !acceptsPlaybackCommands ? nil : .chapters,
        ].compactMap(\.self)
    }

    /// The episode or share film playing, which its card shows selected.
    public var playingEntryID: ItemID? { playingVideo?.id ?? playingEpisode?.id }

    var playingEpisode: Episode? {
        if case .episode(let detail) = playingItem { detail.episode } else { nil }
    }

    /// The Videos shelf: the folder's videos in the grid's sort.
    public var shelfVideos: [Item] { listedVideos }

    /// A video card's tile, read as the folder's grid reads it. The playing film's line opens
    /// with "Playing".
    public func tile(for video: Item) async -> FileTile {
        guard let tile = await shareFolder?.tile(video) else { return listedTile(for: video) }
        return video.id == playingEntryID ? tile.playing() : tile
    }

    /// A video card before its tile is read. The playing film's is read only when playback
    /// ends, unless the grid already had it.
    public func listedTile(for video: Item) -> FileTile {
        let tile = FileTile(listed: video)
        return video.id == playingEntryID ? tile.playing() : tile
    }

    /// An episode card's tile, as the series page shows it. The playing episode's line opens
    /// with "Playing".
    public func tile(for episode: Episode) -> SeriesDetailViewModel.EpisodeTile {
        let tile = SeriesDetailViewModel.EpisodeTile(episode)
        return episode.id == playingEntryID ? tile.playing() : tile
    }

    /// The Chapters shelf, the chapter under the playhead selected, its start after "Playing". A chapter's picture is the
    /// one the server made of it, else the film's frame at its start.
    public var chapterCards: [PlayerChapterCard] {
        let current = currentChapterID
        let itemID = playingItem?.id
        let frame: PlayerChapterPicture? = scrubPreviews.offersFrames ? .frame : nil
        return chapters.enumerated().map { place, chapter in
            var picture = frame
            if let itemID, let tag = chapter.imageTag {
                picture = .image(ImageRef(itemID: itemID, kind: .chapter(index: chapter.index), tag: tag))
            }
            let text = TileText.underArt(
                PlayerMenu.chapterName(chapter), leading: formatPlaybackTime(chapter.start.fractionalSeconds), trailing: nil)
            let isSelected = chapter.id == current
            return PlayerChapterCard(
                id: chapter.id, text: isSelected ? text.playing() : text,
                isSelected: isSelected, picture: picture, number: String(place + 1), chapter: chapter)
        }
    }

    /// The film's frame at `card`'s start, for a card `pixelHeight` pixels tall.
    public func chapterFrame(for card: PlayerChapterCard, pixelHeight: Int) async -> CGImage? {
        await scrubPreviews.still(at: card.chapter.start, targetPixelHeight: pixelHeight)
    }

    /// A shelf opened. The Videos shelf lists the folder again, so a file added or removed since
    /// shows; the Episodes shelf shows the playing episode's season, loading it fresh.
    func shelfOpened(_ tab: PlayerShelfTab) {
        switch tab {
        case .videos: shareFolder?.relist()
        case .episodes: openEpisodes()
        case .chapters: break
        }
    }

    /// Shows `season`'s episodes in the Episodes shelf, without changing what plays. A season
    /// whose episodes failed loads again.
    public func showSeason(_ season: ItemID) {
        seasonShelf?.shown = season
        loadEpisodes(of: season)
    }

    private func openEpisodes() {
        guard let episode = playingEpisode, let library = server?.library else { return }
        let known = seasonShelf
        seasonShelf = PlayerSeasonShelf(seasons: known?.seasons ?? [], shown: episode.seasonID, loads: known?.loads ?? [:])
        loadEpisodes(of: episode.seasonID)
        guard known?.seasons.isEmpty ?? true else { return }
        // Without the seasons the shelf shows the playing season alone, with no menu.
        seasonsLoadTask?.cancel()
        seasonsLoadTask = Task { [weak self] in
            guard let seasons = try? await library.seasons(of: episode.seriesID), !Task.isCancelled else { return }
            self?.seasonShelf?.seasons = seasons
        }
    }

    /// Fetches a season's episodes. Episodes already shown stay up while they load again.
    private func loadEpisodes(of season: ItemID) {
        guard let library = server?.library else { return }
        if case .loaded = seasonShelf?.loads[season] {} else { seasonShelf?.loads[season] = .loading }
        seasonLoadTasks[season]?.cancel()
        let generation = (seasonLoadGeneration[season] ?? 0) &+ 1
        seasonLoadGeneration[season] = generation
        seasonLoadTasks[season] = Task { [weak self] in
            let episodes: PlayerSeasonShelf.Episodes
            do {
                episodes = .loaded(try await library.episodes(of: season))
            } catch is CancellationError {
                return
            } catch {
                episodes = .failed((error as? AppError)?.userMessage ?? "Couldn't load these episodes.")
            }
            guard let self, !Task.isCancelled, self.seasonLoadGeneration[season] == generation else { return }
            self.seasonLoadTasks.removeValue(forKey: season)
            self.seasonShelf?.loads[season] = episodes
        }
    }
}
