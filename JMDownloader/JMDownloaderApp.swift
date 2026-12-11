import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppStore.shared.background.register()
        return true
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
                .task { store.start() }
                .onChangeCompat(of: language) { _, _ in store.background.refresh() }
                .onChangeCompat(of: scenePhase) { _, phase in
                    if phase == .active { store.background.endHandoff(); store.becameActive() }
                    else if phase == .background { store.background.enteredBackground(); store.persist() }
                }
        }
    }
}
