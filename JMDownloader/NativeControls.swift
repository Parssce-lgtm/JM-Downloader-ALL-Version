import SwiftUI
import UIKit

// Let UIKit own the entire pressed/dragged glass interaction. Publishing each
// intermediate segment through the page binding can feed a stale page selection
// back into the control while its thumb is still under the user's finger.
struct LibraryTabControl: UIViewRepresentable {
    @Binding var selection: LibraryTab
    @Environment(\.locale) private var locale

    func makeUIView(context: Context) -> TrackingSegmentedControl {
        let control = TrackingSegmentedControl(frame: .zero)
        for (index, tab) in LibraryTab.allCases.enumerated() {
            control.insertSegment(withTitle: tr(tab.rawValue), at: index, animated: false)
        }
        control.accessibilityIdentifier = "libraryTabs"
        control.accessibilityLabel = tr("浏览类型")
        control.displaySelection(LibraryTab.allCases.firstIndex(of: selection)!)
        control.selectionCommitted = { index in
            guard LibraryTab.allCases.indices.contains(index) else { return }
            selection = LibraryTab.allCases[index]
        }
        return control
    }

    func updateUIView(_ control: TrackingSegmentedControl, context: Context) {
        if control.accessibilityLanguage != locale.identifier {
            control.accessibilityLanguage = locale.identifier
            control.accessibilityLabel = tr("浏览类型")
            for (index, tab) in LibraryTab.allCases.enumerated() {
                let title = tr(tab.rawValue)
                if control.titleForSegment(at: index) != title {
                    control.setTitle(title, forSegmentAt: index)
                }
            }
        }
        control.selectionCommitted = { index in
            guard LibraryTab.allCases.indices.contains(index) else { return }
            let tab = LibraryTab.allCases[index]
            if selection != tab { selection = tab }
        }
        control.displaySelection(LibraryTab.allCases.firstIndex(of: selection)!)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TrackingSegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width,
               height: uiView.intrinsicContentSize.height)
    }
}

final class TrackingSegmentedControl: UISegmentedControl {
    var selectionCommitted: ((Int) -> Void)?
    var interactionBegan: (() -> Void)?
    var interactionCancelled: (() -> Void)?
    private var interactionInProgress = false
    private var modelSelection = UISegmentedControl.noSegment
    private var touchGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(selectionChanged), for: .valueChanged)
        let observer = SegmentTouchObserver()
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.onBegan = { [weak self] in self?.beginInteraction() }
        observer.onEnded = { [weak self] cancelled in self?.finishInteraction(cancelled: cancelled) }
        addGestureRecognizer(observer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func displaySelection(_ index: Int) {
        // Page swipes and restoration may select a segment, but must never move
        // the native thumb underneath an active touch (even on unrelated updates).
        modelSelection = index
        guard !interactionInProgress, selectedSegmentIndex != index else { return }
        selectedSegmentIndex = index
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // iOS 26 chooses the native glass gesture's hit view before UIControl's
        // beginTracking callback. Prime the touched segment BEFORE that hit test,
        // so an unselected segment can drag its glass on the very first touch.
        // Never move the thumb on subsequent hit tests or on touch movement.
        let initialTouch = event?.allTouches?.allSatisfy { $0.phase == .began } ?? true
        if event?.type == .touches, initialTouch, !interactionInProgress,
           isUserInteractionEnabled, !isHidden, alpha > 0.01,
           bounds.contains(point), bounds.width > 0, numberOfSegments > 0 {
            beginInteraction()
            let position = min(numberOfSegments - 1, Int(point.x / (bounds.width / CGFloat(numberOfSegments))))
            let index = effectiveUserInterfaceLayoutDirection == .rightToLeft ? numberOfSegments - 1 - position : position
            if isEnabledForSegment(at: index), selectedSegmentIndex != index {
                selectedSegmentIndex = index
                layoutIfNeeded()
            }
        }
        return super.hitTest(point, with: event)
    }

    private func beginInteraction() {
        guard !interactionInProgress else { return }
        interactionInProgress = true
        touchGeneration += 1
        interactionBegan?()
    }

    private func finishInteraction(cancelled: Bool) {
        let generation = touchGeneration
        // Run after UIKit has processed touch-up and settled the selected index.
        // This also commits a tap whose segment was primed before hit-testing.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.touchGeneration == generation else { return }
            self.interactionInProgress = false
            if cancelled {
                self.displaySelection(self.modelSelection)
                self.interactionCancelled?()
            } else {
                self.selectionCommitted?(self.selectedSegmentIndex)
            }
        }
    }

    @objc private func selectionChanged() {
        // Accessibility and keyboard activation do not have a touch sequence.
        guard !interactionInProgress else { return }
        selectionCommitted?(selectedSegmentIndex)
    }
}

// Observe only the boundaries of a touch. This recognizer never recognizes,
// delays, cancels or prevents UIKit's own lens/drag recognizers. No translation
// or animation is implemented here; all movement belongs to UISegmentedControl.
private final class SegmentTouchObserver: UIGestureRecognizer {
    var onBegan: (() -> Void)?
    var onEnded: ((Bool) -> Void)?
    private weak var trackedTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard trackedTouch == nil else { return }
        trackedTouch = touches.first
        onBegan?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch, touches.contains(trackedTouch) else { return }
        onEnded?(false)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        onEnded?(true)
        state = .failed
    }

    override func reset() { super.reset(); trackedTouch = nil }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

// Keep native controls mounted when unrelated progress values change.
struct StableControl<Key: Equatable, Content: View>: View, Equatable {
    let key: Key
    let content: Content
    init(key: Key, @ViewBuilder content: () -> Content) {
        self.key = key; self.content = content()
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    var body: some View { content }
}

// Only values that change menu actions belong here. Download byte/page counters
// must never invalidate an already presented native context menu.
struct ComicContextMenuState: Equatable {
    let owner: ObjectIdentifier
    let account: String
    let comic: Comic?
    let reference: String
    let flags: [Bool]
}

struct LibraryMenuState: Equatable {
    let pageOwner: ObjectIdentifier
    let page: LibraryTab
    let mode: SelectionMode
    let visibility: FavoriteVisibility
    let showDownloadedRecommendations: Bool
    let hasSelection: Bool
    let deletionAnchor: String?
    let deletionIDs: Set<String>
    let usesThumbnails: Bool
    let downloadCodeEnabled: Bool
    let categorizes: Bool
}

struct PreviewModeMenuButton: View {
    let store: AppStore
    let usesThumbnails: Bool
    var showsIcon = true

    var body: some View {
        Button {
            var preferences = store.preferences
            preferences.thumbnailPreviewEnabled = !(preferences.thumbnailPreviewEnabled == true)
            store.savePreferences(preferences)
        } label: {
            if showsIcon {
                Label(tr("切换预览方式"), systemImage: usesThumbnails ? "list.bullet" : "square.grid.3x3")
            } else {
                Text(tr("切换预览方式"))
            }
        }
        .accessibilityValue(usesThumbnails ? tr("缩略图") : tr("列表"))
        .accessibilityIdentifier("switchPreviewMode")
    }
}

struct FolderMenuState: Equatable {
    let pageOwner: ObjectIdentifier
    let selected: String
    let folders: [String]
}

#if DEBUG
// Baseline for comparing the platform's own pressed/dragged appearance.
struct NativePickerReferenceView: View {
    @State private var selection: LibraryTab = .favorites
    var body: some View {
        NavigationStack {
            VStack {
                Picker(tr("浏览类型"), selection: $selection) {
                    ForEach(LibraryTab.allCases, id: \.self) {
                        Text(tr($0.rawValue)).tag($0)
                    }
                }.pickerStyle(.segmented).labelsHidden()
                    .accessibilityIdentifier("libraryTabs")
                Spacer()
            }.padding(.horizontal, 16)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle(tr("系统控件对照")).navigationBarTitleDisplayMode(.inline)
        }
    }
}
#endif
