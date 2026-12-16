import Foundation

enum AppLanguage: String, CaseIterable {
    case simplified = "zh-Hans"
    case english = "en"
    case russian = "ru"
    case japanese = "ja"
    case traditional = "zh-Hant"

    static let key = "interfaceLanguage"
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .simplified
    }

    var nativeName: String {
        switch self {
        case .simplified: "简体中文"
        case .english: "English"
        case .russian: "Русский"
        case .japanese: "日本語"
        case .traditional: "繁體中文"
        }
    }

    static let coreStrings = [
        "默认收藏": ["Default", "Основная", "デフォルト", "預設收藏"],
        "PicACG 收藏": ["PicACG Favorites", "Избранное PicACG", "PicACG のお気に入り", "PicACG 收藏"],
        "个性化": ["Personalization", "Персонализация", "パーソナライズ", "個人化"],
        "语言": ["Language", "Язык", "言語", "語言"],
        "外观": ["Appearance", "Оформление", "外観", "外觀"],
        "跟随系统": ["System", "Система", "システム", "跟隨系統"],
        "浅色": ["Light", "Светлая", "ライト", "淺色"],
        "深色": ["Dark", "Тёмная", "ダーク", "深色"],
        "显示模式": ["Display mode", "Режим экрана", "表示モード", "顯示模式"],
        "漫画下载占用": ["Downloaded comics", "Загруженные комиксы", "漫画の使用容量", "漫畫下載佔用"],
        "暂无已下载漫画": ["No downloaded comics", "Нет загруженных комиксов", "ダウンロード済みの漫画はありません", "暫無已下載漫畫"],
        "所选目录未能扫描，请重新授权；默认目录的扫描结果已保留。": ["Grant access to the selected folder again. Only the default folder is shown.", "Разрешите доступ к выбранной папке. Показана только папка по умолчанию.", "選択したフォルダへのアクセスを再許可してください。デフォルトのフォルダのみ表示しています。", "請重新授權所選目錄，目前只顯示預設目錄的結果。"],
        "无法读取下载目录。": ["Cannot read the download folder.", "Не удалось открыть папку загрузок.", "ダウンロードフォルダを読み込めません。", "無法讀取下載目錄。"]
    ]

    func translated(_ text: String) -> String {
        guard self != .simplified else { return text }
        guard let values = Self.coreStrings[text] ?? Self.libraryStrings[text] ?? Self.settingsStrings[text] ?? Self.messageStrings[text],
              let index = Self.allCases.dropFirst().firstIndex(of: self), values.indices.contains(index - 1) else { return text }
        return values[index - 1]
    }
}

func tr(_ text: String) -> String { AppLanguage.current.translated(text) }

extension AppLanguage {
    private static let savedMessageKeys: [String: String] = {
        var result = [String: String]()
        for (key, values) in messageStrings where !key.contains("%") {
            for value in values where result[value] == nil { result[value] = key }
        }
        return result
    }()

    func savedMessage(_ text: String) -> String {
        translated(Self.savedMessageKeys[text] ?? text)
    }

    func recommendationReason(_ reason: String) -> String {
        let key = "收藏标签匹配："
        for previous in Self.allCases {
            let prefix = previous.translated(key)
            if reason.hasPrefix(prefix) {
                let tags = String(reason.dropFirst(prefix.count)).components(separatedBy: previous.translated("、"))
                return translated(key) + tags.joined(separator: translated("、"))
            }
        }
        return savedMessage(reason)
    }
}

func folderName(_ name: String) -> String {
    name == "默认收藏" || name == "PicACG 收藏" ? tr(name) : name
}
