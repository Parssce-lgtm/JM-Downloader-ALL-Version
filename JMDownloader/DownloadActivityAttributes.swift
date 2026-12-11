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
        var language: String?

        func localized(_ text: String) -> String {
            let words: [String: [String]] = [
                "漫画下载": ["Comics", "Комиксы", "漫画", "漫畫下載"],
                "等待下载": ["Queued", "В очереди", "待機中", "等待下載"],
                "读取章节": ["Reading chapters", "Загрузка глав", "章を読み込み中", "讀取章節"],
                "正在下载": ["Downloading", "Загрузка", "ダウンロード中", "正在下載"],
                "正在合成 PDF": ["Creating PDF", "Создание PDF", "PDF を作成中", "正在合成 PDF"],
                "等待继续": ["Paused", "Приостановлено", "一時停止中", "等待繼續"],
                "下载完成": ["Download complete", "Загрузка завершена", "ダウンロード完了", "下載完成"],
                "本批漫画已全部保存为 PDF": ["All comics saved as PDFs", "Все комиксы сохранены в PDF", "すべての漫画を PDF で保存しました", "本批漫畫已全部儲存為 PDF"]
            ]
            guard let language, let column = ["en", "ru", "ja", "zh-Hant"].firstIndex(of: language) else { return text }
            return words[text]?[column] ?? text
        }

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
