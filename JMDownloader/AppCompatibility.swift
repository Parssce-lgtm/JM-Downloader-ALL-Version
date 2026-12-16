import SwiftUI
import UIKit
import Combine

struct AppViewConfiguration: Equatable {
    let preferences: Preferences
    let account: String
    let alert: String?
    let connected: Bool
}

// Progress updates belong to the page. Rebuilding the native pager at every
// PDF tick can interrupt its in-flight paging animation.
@MainActor final class AppNavigationState: ObservableObject {
    @Published private(set) var configuration: AppViewConfiguration
    private var subscription: AnyCancellable?
    init(store: AppStore) {
        configuration = AppViewConfiguration(preferences: store.preferences, account: store.account, alert: store.alert, connected: store.connected)
        subscription = store.$preferences.combineLatest(store.$account, store.$alert, store.$clients)
            .map { AppViewConfiguration(preferences: $0, account: $1, alert: $2, connected: $3[$1] != nil) }
            .removeDuplicates().dropFirst().sink { [weak self] in self?.configuration = $0 }
    }
}

enum AppAppearance {
    static var forceTraditional: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--traditional-ui-fixture")
        #else
        return false
        #endif
    }
    static var systemDescription: String {
        let version = UIDevice.current.systemVersion
        if #available(iOS 26.0, *), !forceTraditional { return String(format: tr("iOS %@ · 液态玻璃"), version) }
        return String(format: tr("iOS %@ · 传统 SwiftUI"), version)
    }
}

// Layout uses the available safe-area viewport, not model names or inches.
struct AppLayout: Equatable {
    static let libraryControlRowHeight: CGFloat = 32
    static let statusHeaderHeight = libraryControlRowHeight * 2 + 6
    let width: CGFloat
    let height: CGFloat
    var contentWidth: CGFloat { min(max(0, width), 600) }
    var sideInset: CGFloat { contentWidth <= 375 ? 12 : 16 }
    // Equal side and bottom insets let the floating shape resolve its bottom
    // corners concentrically with the display. Leave room for the home gesture.
    func noticeInset(bottomSafeArea: CGFloat) -> CGFloat {
        max(min(24, max(16, contentWidth * 0.05)), min(24, max(0, bottomSafeArea) * 0.5 + 3))
    }
    var cardWidth: CGFloat { max(0, contentWidth - sideInset * 2) }
    var thumbnailCardWidth: CGFloat { max(13, (cardWidth - 18) / 3) }
    var previewHeight: CGFloat { max(140, min(420, height * 0.65)) }
}
private struct AppLayoutKey: EnvironmentKey {
    static let defaultValue = AppLayout(width: 390, height: 750)
}
extension EnvironmentValues {
    var appLayout: AppLayout {
        get { self[AppLayoutKey.self] }
        set { self[AppLayoutKey.self] = newValue }
    }
}

// Explicit icon styling also covers labels exported into native context menus.
struct MonochromeControlLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            configuration.icon
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(uiColor: .label))
        }.labelStyle(.titleAndIcon)
    }
}

struct AppButton: View {
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let action: () -> Void
    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.role = role; self.action = action
    }
    var body: some View { Button(role: role, action: action) { Label(title, systemImage: systemImage).labelStyle(MonochromeControlLabelStyle()) } }
}

struct AppEmptyView: View {
    let title: String
    let systemImage: String
    var description: Text?
    init(_ title: String, systemImage: String, description: Text? = nil) {
        self.title = title; self.systemImage = systemImage; self.description = description
    }
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 42)).foregroundStyle(.secondary)
            Text(tr(title)).font(.headline)
            if let description { description.font(.subheadline).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChangeCompatibility<Value: Equatable>: ViewModifier {
    let value: Value
    let action: (Value, Value) -> Void
    @State private var previous: Value
    init(value: Value, action: @escaping (Value, Value) -> Void) {
        self.value = value; self.action = action; _previous = State(initialValue: value)
    }
    func body(content: Content) -> some View {
        content.onChange(of: value) { next in
            let old = previous; previous = next; action(old, next)
        }
    }
}

private struct ComicBrightnessKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    var comicBrightnessMultiplier: Double {
        get { self[ComicBrightnessKey.self] }
        set { self[ComicBrightnessKey.self] = newValue }
    }
}

private struct ComicImageBrightness: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.comicBrightnessMultiplier) private var multiplier

    func body(content: Content) -> some View {
        if colorScheme == .dark && multiplier < 1 {
            content.colorMultiply(Color(white: multiplier))
        } else {
            content
        }
    }
}

private struct LibraryScrollFade: ViewModifier {
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(36, max(0, geometry.contentOffset.y + geometry.contentInsets.top)).rounded()
            } action: { _, value in height = value }
            .overlay(alignment: .top) {
                Rectangle().fill(.ultraThinMaterial)
                    .frame(height: height)
                    .mask(LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.6), location: 0.35),
                        .init(color: .black.opacity(0.12), location: 0.75),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .libraryTopFade(height)
        } else { content }
    }
}

enum AppFeedback { case success, error }
extension View {
    // Separate the neutral track from the native white thumb.
    func settingsSwitchTint() -> some View { tint(Color(white: 0.5)) }

    func comicImageBrightness() -> some View { modifier(ComicImageBrightness()) }

    func libraryControlRow() -> some View {
        font(.subheadline.weight(.medium)).foregroundStyle(.primary).frame(minHeight: AppLayout.libraryControlRowHeight)
    }

    @ViewBuilder func appTapAtLocation(_ action: @escaping (CGPoint) -> Void) -> some View {
        if #available(iOS 17.0, *) { onTapGesture(coordinateSpace: .local, perform: action) }
        else { onTapGesture(coordinateSpace: CoordinateSpace.local, perform: action) }
    }
    func libraryTopFade(_ height: CGFloat) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: height)
                Rectangle()
            }
        }
    }

    func libraryScrollEdges() -> some View {
        appHideBottomEdgeEffect()
            .modifier(LibraryScrollFade())
            .ignoresSafeArea(.container, edges: .bottom)
    }

    @ViewBuilder func pdfReaderTopFade(immersive: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectHidden(immersive, for: .top)
        } else {
            libraryTopFade(immersive ? 0 : 24)
        }
        #else
        libraryTopFade(immersive ? 0 : 24)
        #endif
    }

    @ViewBuilder func appHideBottomEdgeEffect() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .bottom) }
        else { self }
        #else
        self
        #endif
    }
    func onChangeCompat<Value: Equatable>(of value: Value, perform action: @escaping (Value, Value) -> Void) -> some View {
        modifier(ChangeCompatibility(value: value, action: action))
    }
    func appFeedback<Value: Equatable>(_ feedback: AppFeedback, trigger: Value) -> some View {
        onChangeCompat(of: trigger) { _, _ in
            UINotificationFeedbackGenerator().notificationOccurred(feedback == .success ? .success : .error)
        }
    }
    @ViewBuilder func appPulse(active: Bool) -> some View {
        if #available(iOS 17.0, *) { symbolEffect(.pulse, options: .repeating, isActive: active) }
        else { self }
    }
    @ViewBuilder func appCompactConfirmation() -> some View {
        if #available(iOS 16.4, *) { presentationCompactAdaptation(.popover) }
        else { presentationDetents([.height(160)]).presentationDragIndicator(.visible) }
    }
}
extension Animation {
    static var appTransition: Animation { .interactiveSpring(response: 0.32, dampingFraction: 0.88) }
}
