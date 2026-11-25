import ActivityKit
import Foundation

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let percent: Int
        let total: Int
        let finished: Bool
        var title: String?
        var stage: Stage?
        var cover: Data?

        enum Stage: String, Codable, Hashable {
            case queued, preparing, downloading, exporting, paused

            var label: String {
                switch self {
                case .queued: "等待下载"
                case .preparing: "读取章节"
                case .downloading: "正在下载"
                case .exporting: "正在合成 PDF"
                case .paused: "等待继续"
                }
            }
        }

        var symbol: String { stage == .exporting ? "doc.badge.gearshape" : "arrow.down.circle" }
    }
}
