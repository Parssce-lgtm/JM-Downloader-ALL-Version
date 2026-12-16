import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppStore.shared.background.register()
        application.shortcutItems = [
            UIApplicationShortcutItem(type: "resume", localizedTitle: tr("继续阅读"), localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "book"), userInfo: nil),
            UIApplicationShortcutItem(type: "downloads", localizedTitle: tr("下载任务"), localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "arrow.down.circle"), userInfo: nil)
        ]
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { _ = ReaderRouter.shared.shortcut(item) }
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = ReaderSceneDelegate.self
        return config
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        let store = AppStore.shared
        store.start()
        store.engine.backgroundCompletion = completionHandler
    }
}

@main
struct JMDownloaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let store = AppStore.shared
    @StateObject private var navigation = AppNavigationState(store: AppStore.shared)
    @AppStorage(AppLanguage.key) private var language = AppLanguage.simplified.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @ViewBuilder private var appContent: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--native-picker-reference") {
            NativePickerReferenceView()
        } else { ContentView(store: store, navigation: navigation) }
        #else
        ContentView(store: store, navigation: navigation)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            appContent
                .environment(\.locale, Locale(identifier: language))
                .tint(navigation.configuration.preferences.accent)
                .labelStyle(MonochromeControlLabelStyle())
                .preferredColorScheme(navigation.configuration.preferences.colorScheme)
                .environment(\.comicBrightnessMultiplier, navigation.configuration.preferences.comicBrightnessMultiplier)
                .onAppear { PrivacyShield.shared.update(scenePhase) }
                .task {
                    store.start()
                    ReaderRouter.shared.receiveSharedCode()
                }
                .onOpenURL { url in
                    if url.scheme == "jmdownloader", let host = url.host, let route = ReaderRoute(rawValue: host) {
                        ReaderRouter.shared.send(route)
                    }
                }
                .onChangeCompat(of: language) { _, _ in store.background.refresh() }
                .onChangeCompat(of: scenePhase) { _, phase in
                    PrivacyShield.shared.update(phase)
                    if phase == .active { store.background.endHandoff(); store.becameActive(); ReaderRouter.shared.receiveSharedCode() }
                    else if phase == .background { store.background.enteredBackground(); store.persist() }
                }
        }
    }
}
