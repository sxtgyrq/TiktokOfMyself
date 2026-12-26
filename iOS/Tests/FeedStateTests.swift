import Foundation

// Exercise the same empty-state decisions as FeedView without a camera or LAN.
@main
struct FeedStateTests {
    @MainActor
    static func main() throws {
        let link = "http://192.168.0.1:57831/#" + String(repeating: "0", count: 48)
        let feed = Feed(api: LibraryAPI(link)!)
        let data = Data(#"{"items":[],"total":0,"libraryCount":1,"hiddenCount":1,"likedCount":0}"#.utf8)
        feed.stats = try JSONDecoder().decode(FeedPage.self, from: data)
        for mode in [Category.mix, .latest] {
            feed.mode = mode
            precondition(feed.allHiddenCount == 1)
            precondition(feed.stats?.visibleCount == 0)
        }
        for mode in [Category.liked, .hidden] {
            feed.mode = mode
            precondition(feed.allHiddenCount == nil)
        }
        feed.mode = .mix
        feed.query = "test"
        precondition(feed.allHiddenCount == nil)
        feed.query = ""
        feed.error = "offline"
        precondition(feed.allHiddenCount == nil)
        feed.error = nil
        feed.stats = FeedPage(items: [], total: 0, libraryCount: 0, hiddenCount: 0, likedCount: 0)
        precondition(feed.allHiddenCount == nil)
        feed.stats = FeedPage(items: [], total: 1, libraryCount: 2, hiddenCount: 1, likedCount: 0)
        precondition(feed.allHiddenCount == nil && feed.stats?.visibleCount == 1)
        print("Feed visibility checks passed")
    }
}
