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
    @State private var pendingAppearance: Task<Void, Never>?
    @State private var draftAppearance: Int?
    private let modes = ["跟随系统", "浅色", "深色"]

    var body: some View {
        Form {
            Section("外观") {
                AppearanceControl(selection: draftAppearance ?? currentAppearance,
                    onInteractionBegan: { pendingAppearance?.cancel() },
                    onInteractionCancelled: { applyAppearance(draftAppearance ?? currentAppearance) }) { index in
                    draftAppearance = index
                    applyAppearance(index)
                }
            }
        }.navigationTitle("主题设置").navigationBarTitleDisplayMode(.inline)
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
    let selection: Int
    let onInteractionBegan: () -> Void
    let onInteractionCancelled: () -> Void
    let onSelection: (Int) -> Void
    func makeUIView(context: Context) -> TrackingSegmentedControl {
        let control = TrackingSegmentedControl(frame: .zero)
        for (index, title) in ["跟随系统", "浅色", "深色"].enumerated() {
            control.insertSegment(withTitle: title, at: index, animated: false)
        }
        control.accessibilityIdentifier = "appearanceControl"
        control.accessibilityLabel = "显示模式"
        control.displaySelection(selection)
        control.selectionCommitted = onSelection
        control.interactionBegan = onInteractionBegan
        control.interactionCancelled = onInteractionCancelled
        return control
    }
    func updateUIView(_ control: TrackingSegmentedControl, context: Context) {
        control.selectionCommitted = onSelection
        control.interactionBegan = onInteractionBegan
        control.interactionCancelled = onInteractionCancelled
        control.displaySelection(selection)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TrackingSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: uiView.intrinsicContentSize.height)
    }
}
