import ActivityKit

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let percent: Int
        let total: Int
        let finished: Bool
    }
}
