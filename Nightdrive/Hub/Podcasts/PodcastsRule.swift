import Foundation

/// Podcasts' collection (Nightdrive #5739, #5741; the Hub's docs/podcasts.md): the subscriptions, their episodes, Up
/// Next and how far each episode is, as Nightdrive's config/hub/lib/podcasts_rule.py has it.
///
/// - The Hub's own service fetches the feeds (feeds/, fetcher.json), so new episodes come with every computer off. The
///   app writes neither: what it fetched itself is kept beside the copy (PodcastsCopy's looks).
/// - A file changed on two devices is merged by PodcastsMerge, without an agreed version too, so what was here before
///   the Hub was set stays.
/// - Only an unsubscribing deletes (a subscription and its feed), so nothing goes to the kept folder's trash.
/// - `pulled` hears of what a sync brought: an episode started or heard elsewhere (PodcastPlayer), a queue to download.
struct PodcastsRule: HubRule {
    static let collection = "podcasts"

    let name = PodcastsRule.collection
    var pulled: @Sendable () -> Void = {}

    func accept(_ path: String) -> Bool { PodcastsMerge.kind(path) != nil }

    /// Up Next's is the only merge that asks what was agreed
    func keepsBase(_ path: String) -> Bool { path == PodcastsMerge.queue }

    func merge(_ path: String, base: Data, mine: Data, theirs: Data) -> Data? {
        PodcastsMerge.merge(path, base: base, mine: mine, theirs: theirs)
    }

    func mergeWithoutBase(_ path: String, mine: Data, theirs: Data) -> Data? {
        PodcastsMerge.merge(path, base: nil, mine: mine, theirs: theirs)
    }

    func refuses(_ path: String, _ data: Data) -> Bool { PodcastsMerge.parse(path, data) == nil }

    func putAway(_ path: String, in folder: HubFolder) throws {
        HubFolder.remove(folder.file(name, path))
        HubFolder.tidy(folder.files(name), path)
        pulled()
    }

    func afterPull(_ paths: [String], in folder: HubFolder) -> [String] {
        pulled()
        return []
    }
}
