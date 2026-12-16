import AppIntents
import Foundation

enum ReaderRoute: String {
    case resume, downloads, code
}

#if !IS_WIDGET
import UIKit
import Combine

@MainActor
final class ReaderRouter: ObservableObject {
    static let shared = ReaderRouter()
    struct Request: Identifiable {
        let id = UUID()
        let route: ReaderRoute
        var text: String = ""
    }
    @Published var pending: Request?

    func send(_ route: ReaderRoute, text: String = "") {
        pending = Request(route: route, text: text)
    }

    func receiveSharedCode() {
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.jmdownloader.jmdownloader") else { return }
        let file = folder.appendingPathComponent("incoming-code.txt")
        guard let data = try? Data(contentsOf: file), data.count <= ComicDownloadCode.maximumLength,
              let value = String(data: data, encoding: .utf8) else { return }
        send(.code, text: value)
        try? FileManager.default.removeItem(at: file)
    }

    func shortcut(_ item: UIApplicationShortcutItem) -> Bool {
        guard let route = ReaderRoute(rawValue: item.type) else { return false }
        send(route)
        return true
    }
}

final class ReaderSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(ReaderRouter.shared.shortcut(shortcutItem))
    }
}

struct ContinueReadingIntent: AppIntent {
    static var title: LocalizedStringResource = "继续阅读"
    static var openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        ReaderRouter.shared.send(.resume)
        return .result()
    }
}

struct ImportLibraryCodeIntent: AppIntent {
    static var title: LocalizedStringResource = "导入下载码"
    static var openAppWhenRun: Bool = true
    @Parameter(title: "下载码") var code: String
    @MainActor func perform() async throws -> some IntentResult {
        guard code.utf8.count <= ComicDownloadCode.maximumLength else { throw ComicDownloadCode.Failure.invalid }
        ReaderRouter.shared.send(.code, text: code)
        return .result()
    }
}

struct ReaderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueReadingIntent(), phrases: ["在 \(.applicationName) 继续阅读"],
                    shortTitle: "继续阅读", systemImageName: "book")
        AppShortcut(intent: QuickDownloadIntent(), phrases: ["打开 \(.applicationName) 下载任务"],
                    shortTitle: "下载任务", systemImageName: "arrow.down.circle")
    }
}
#endif

struct QuickDownloadIntent: AppIntent {
    static var title: LocalizedStringResource = "快速下载"
    static var openAppWhenRun: Bool = true
    @MainActor func perform() async throws -> some IntentResult {
        #if !IS_WIDGET
        ReaderRouter.shared.send(.downloads)
        #endif
        return .result()
    }
}
