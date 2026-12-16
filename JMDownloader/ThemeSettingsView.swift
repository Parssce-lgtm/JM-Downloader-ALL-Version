import SwiftUI
import UIKit

extension Preferences {
    // Keep decoding legacy themeColor values, but never apply their old accent.
    var accent: Color { Color(uiColor: .label) }
    var colorScheme: ColorScheme? {
        switch appearance ?? "跟随系统" {
        case "浅色": .light
        case "深色": .dark
        default: nil
        }
    }
}

struct ThemeSettingsView: View {
    @ObservedObject var store: AppStore
    @AppStorage(AppLanguage.key) private var language = AppLanguage.simplified.rawValue
    @State private var pendingAppearance: Task<Void, Never>?
    @State private var draftAppearance: Int?
    @AppStorage("continueVisible") private var showRecent = true
    @AppStorage("randomVisible") private var showRandom = true
    @AppStorage("insightsVisible") private var showInsights = true
    @AppStorage("statisticsVisible") private var showStats = true
    private let modes = ["跟随系统", "浅色", "深色"]

    var body: some View {
        Form {
            Section(tr("外观")) {
                AppearanceControl(selection: draftAppearance ?? currentAppearance,
                    onInteractionBegan: { pendingAppearance?.cancel() },
                    onInteractionCancelled: { applyAppearance(draftAppearance ?? currentAppearance) }) { index in
                    draftAppearance = index
                    applyAppearance(index)
                }
            }
            Section {
                Picker(tr("语言"), selection: $language) {
                    ForEach(AppLanguage.allCases, id: \.rawValue) { option in
                        Text(verbatim: option.nativeName).tag(option.rawValue)
                    }
                }.pickerStyle(.menu).accessibilityIdentifier("interfaceLanguage")
            }
            Section(tr("PDF 预览")) {
                Toggle(tr("继续阅读"), isOn: $showRecent)
                Toggle(tr("随机阅读"), isOn: $showRandom)
                Toggle(tr("智能分组"), isOn: $showInsights)
                Toggle(tr("阅读统计"), isOn: $showStats)
            }.settingsSwitchTint()
        }.navigationTitle(tr("个性化")).navigationBarTitleDisplayMode(.inline)
            .tint(.primary)
    }

    private var currentAppearance: Int { modes.firstIndex(of: store.preferences.appearance ?? "跟随系统") ?? 0 }
    private func applyAppearance(_ index: Int) {
        guard modes.indices.contains(index) else { return }
        pendingAppearance?.cancel()
        pendingAppearance = Task { @MainActor in
            // Changing traits while the native pressed lens is settling interrupts
            // its optical transition. A new touch cancels this pending commit.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            var value = store.preferences
            guard value.appearance != modes[index] else { return }
            value.appearance = modes[index]
            store.savePreferences(value)
        }
    }
}

private struct AppearanceControl: UIViewRepresentable {
    @Environment(\.locale) private var locale
    let selection: Int
    let onInteractionBegan: () -> Void
    let onInteractionCancelled: () -> Void
    let onSelection: (Int) -> Void
    func makeUIView(context: Context) -> TrackingSegmentedControl {
        let control = TrackingSegmentedControl(frame: .zero)
        for (index, title) in ["跟随系统", "浅色", "深色"].enumerated() {
            control.insertSegment(withTitle: tr(title), at: index, animated: false)
        }
        control.accessibilityIdentifier = "appearanceControl"
        control.accessibilityLabel = tr("显示模式")
        control.displaySelection(selection)
        control.selectionCommitted = onSelection
        control.interactionBegan = onInteractionBegan
        control.interactionCancelled = onInteractionCancelled
        return control
    }
    func updateUIView(_ control: TrackingSegmentedControl, context: Context) {
        let selected = AppLanguage(rawValue: locale.identifier) ?? AppLanguage.current
        for (index, key) in ["跟随系统", "浅色", "深色"].enumerated() {
            let title = selected.translated(key)
            if control.titleForSegment(at: index) != title { control.setTitle(title, forSegmentAt: index) }
        }
        control.accessibilityLabel = tr("显示模式")
        control.selectionCommitted = onSelection
        control.interactionBegan = onInteractionBegan
        control.interactionCancelled = onInteractionCancelled
        control.displaySelection(selection)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TrackingSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: uiView.intrinsicContentSize.height)
    }
}
