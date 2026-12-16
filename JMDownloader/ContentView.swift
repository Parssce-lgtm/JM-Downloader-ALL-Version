import SwiftUI
import UIKit
import Combine

enum SelectionMode: Equatable { case none, download, hide }
enum LibraryTab: String, CaseIterable { case preview = "PDF 预览", downloads = "下载任务", favorites = "漫画收藏", recommendations = "漫画推荐" }

private extension LibraryTab {
    var sidebarIcon: String {
        switch self {
        case .preview: "books.vertical"
        case .downloads: "arrow.down.circle"
        case .favorites: "star"
        case .recommendations: "sparkles"
        }
    }
}

// The presentation host lives outside the pager. A press should not rebuild
// every tab, and an incoming shortcut must not present a competing sheet.
@MainActor
private final class WorkspacePresentation: ObservableObject {
    enum Route: Identifiable {
        case settings
        case download(ReaderRouter.Request)

        var id: String {
            switch self {
            case .settings: "settings"
            case .download(let request): request.id.uuidString
            }
        }
    }

    @Published var route: Route?
    @Published private(set) var covered = false
    private var pending: Route?

    func show(_ next: Route) {
        guard !covered else {
            if case .download = next {
                pending = next
                route = nil
            }
            return
        }
        covered = true
        route = next
    }

    func didDismiss() {
        if let pending {
            self.pending = nil
            route = pending
        } else { covered = false }
    }
}

private struct WorkspaceSheets: ViewModifier {
    let store: AppStore
    @ObservedObject var navigation: AppNavigationState
    @ObservedObject var presentation: WorkspacePresentation

    func body(content: Content) -> some View {
        content
            .sheet(item: $presentation.route, onDismiss: presentation.didDismiss) { route in
                switch route {
                case .settings: SettingsView(store: store, navigation: navigation)
                case .download(let request): DownloadCodeImportView(store: store, initialCode: request.text)
                }
            }
            .alert(tr("提示"), isPresented: Binding(get: {
                navigation.configuration.alert != nil && !presentation.covered
            }, set: { if !$0 && !presentation.covered { store.alert = nil } })) {
                Button(tr("好")) { store.alert = nil }
            } message: { Text(tr(navigation.configuration.alert ?? "")) }
    }
}

struct ContentView: View {
    let store: AppStore
    @ObservedObject var navigation: AppNavigationState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    private var settingsIconColor: Color { colorScheme == .dark ? .white : .black }
    @ObservedObject private var router = ReaderRouter.shared
    @State private var presentation = WorkspacePresentation()
    @State private var authorPage: ComicAuthorPage?
    @State private var tab: LibraryTab = .favorites
    @State private var bottomInset: CGFloat = 0
    @State private var pageStates = Dictionary(uniqueKeysWithValues: LibraryTab.allCases.map { ($0, LibraryPageState()) })
    var body: some View {
        NavigationStack {
            libraryWorkspace
            .id(locale.identifier)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("JM downloader")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { workspaceTitle }
                settingsToolbarItem
            }
            .task(id: router.pending?.id) {
                guard let request = router.pending else { return }
                router.pending = nil
                authorPage = nil
                switch request.route {
                case .resume:
                    presentation.route = nil
                    tab = .preview
                    store.pdfLibrary.resumeRequested = true
                case .downloads, .code:
                    tab = .downloads
                    if store.preferences.downloadCodeEnabled == true {
                        presentation.show(.download(request))
                    } else if request.route == .code {
                        store.alert = tr("请先在开发者功能中开启下载码分享。")
                    }
                }
            }
            .navigationDestination(isPresented: Binding(get: { authorPage != nil }, set: { if !$0 { authorPage = nil } })) {
                if let authorPage { ComicAuthorView(store: store, comic: authorPage.comic, showsSavedAuthors: authorPage.savedAuthors) }
            }
            .onChangeCompat(of: store.account) { _, _ in resetPages() }
            .onChangeCompat(of: store.platform) { _, _ in resetPages() }
        }
        .modifier(WorkspaceSheets(store: store, navigation: navigation, presentation: presentation))
        .scrollDismissesKeyboard(.interactively)
            .background(WindowBottomInsetReader(inset: $bottomInset))
    }

    private var libraryWorkspace: some View {
        GeometryReader { geometry in
        let split = UIDevice.current.userInterfaceIdiom == .pad && geometry.size.width >= 750
        let layout = AppLayout(width: geometry.size.width - (split ? 222 : 0), height: geometry.size.height)
        HStack(spacing: 0) {
        if split {
            List(LibraryTab.allCases, id: \.self) { section in
                Button {
                    tab = section
                } label: {
                    Label(tr(section.rawValue), systemImage: section.sidebarIcon)
                        .fontWeight(section == tab ? .semibold : .regular)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowBackground(section == tab ? Color.primary.opacity(0.09) : Color.clear)
            }
            .listStyle(.sidebar).frame(width: 220)
            Divider()
        }
        VStack(spacing: 10) {
            if !split {
                LibraryTabControl(selection: $tab)
                    .padding(.horizontal, layout.sideInset)
            }
            TabView(selection: $tab) {
                ForEach(LibraryTab.allCases, id: \.self) { item in
                    Group {
                        if item == .preview {
                            PDFLibraryView(store: store, isActive: tab == .preview,
                                           usesThumbnails: navigation.configuration.preferences.thumbnailPreviewEnabled == true,
                                           bottomInset: bottomInset,
                                           onAuthor: { authorPage = ComicAuthorPage(comic: $0) })
                        } else {
                            LibraryModuleView(store: store, presentation: presentation, pageState: pageStates[item]!, tab: item, isActive: item == tab,
                                              bottomInset: bottomInset, onSettings: { presentation.show(.settings) },
                                              onAuthor: { authorPage = ComicAuthorPage(comic: $0) },
                                              onSavedAuthors: { authorPage = ComicAuthorPage(comic: nil, savedAuthors: true) })
                        }
                    }.tint(store.preferences.accent).environment(\.appLayout, layout)
                        .tag(item).accessibilityHidden(item != tab)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea(.container, edges: .bottom)
                .accessibilityIdentifier("libraryPager")
        }.frame(maxWidth: layout.contentWidth).frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .overlay(alignment: .bottom) {
                FloatingLibraryNotice(store: store, presentation: presentation, favorites: pageStates[.favorites]!, recommendations: pageStates[.recommendations]!, tab: tab)
                    .padding(.horizontal, layout.noticeInset(bottomSafeArea: bottomInset))
                    .frame(maxWidth: layout.contentWidth)
                    .padding(.bottom, layout.noticeInset(bottomSafeArea: bottomInset))
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        }
    }

    private var workspaceTitle: some View {
        Button(action: scrollToTop) {
            Text("JM downloader").font(.headline).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.78)
                .padding(.horizontal, 12).frame(maxWidth: 204, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint(tr("返回当前页顶部"))
            .accessibilityIdentifier("workspaceTitle")
    }

    private func scrollToTop() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if tab == .preview { store.pdfLibrary.topRequest += 1 }
        else { pageStates[tab]?.scrollToTopRequest += 1 }
    }

    @ToolbarContentBuilder private var settingsToolbarItem: some ToolbarContent {
        #if compiler(>=6.2)
        if #available(iOS 27.0, *), !AppAppearance.forceTraditional {
            // Size the glass and its hit area independently of the intrinsic SF Symbol.
            ToolbarItem(placement: .navigationBarTrailing) {
                settingsButton(glassDiameter: 44) { presentation.show(.settings) }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigationBarTrailing) {
                settingsButton { presentation.show(.settings) }
            }
        }
        #else
        ToolbarItem(placement: .navigationBarTrailing) {
            settingsButton { presentation.show(.settings) }
        }
        #endif
    }

    private func settingsButton(glassDiameter: CGFloat? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let icon = Image(systemName: "gearshape")
                .symbolRenderingMode(.monochrome)
                .fontWeight(.semibold)
                .foregroundStyle(settingsIconColor)
            if let glassDiameter {
                icon.frame(width: glassDiameter, height: glassDiameter)
                    .contentShape(Circle())
            } else {
                icon
            }
        }
        .tint(settingsIconColor)
        .accessibilityLabel(tr("设置"))
        .accessibilityIdentifier("settings")
    }
    private func resetPages() {
        pageStates = Dictionary(uniqueKeysWithValues: LibraryTab.allCases.map { ($0, LibraryPageState()) })
    }
}

private struct ComicAuthorPage {
    let comic: Comic?
    var savedAuthors = false
}

// GeometryReader's safe area includes the keyboard. Floating notices need the
// window's home-indicator inset so they stay below the search controls.
private struct WindowBottomInsetReader: UIViewRepresentable {
    @Binding var inset: CGFloat
    final class HostView: UIView {
        var report: ((CGFloat) -> Void)?
        private var lastInset: CGFloat?
        override func didMoveToWindow() { super.didMoveToWindow(); updateInset() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); updateInset() }
        override func layoutSubviews() { super.layoutSubviews(); updateInset() }
        private func updateInset() {
            guard let window else { return }
            let value = window.safeAreaInsets.bottom
            guard lastInset != value else { return }
            lastInset = value
            DispatchQueue.main.async { [weak self] in self?.report?(value) }
        }
    }
    func makeUIView(context: Context) -> HostView {
        let view = HostView(); view.isUserInteractionEnabled = false
        view.report = { inset = $0 }
        return view
    }
    func updateUIView(_ view: HostView, context: Context) { view.report = { inset = $0 } }
}

@MainActor
private final class LibraryPageState: ObservableObject {
    let comicFilter = LibraryComicFilterCache()
    let categories = ComicCategoryCache()
    @Published var expandedCategories = Set<String>()
    @Published var folder: String = "全部收藏夹"
    @Published var query: String = ""
    @Published var submittedQuery: String = ""
    @Published var showSearch: Bool = false
    @Published var globalSearch: Bool = false
    @Published var favoriteVisibility: FavoriteVisibility = .regular
    @Published var showDownloadedRecommendations: Bool = false
    @Published var mode: SelectionMode = .none
    @Published var selected: Set<String> = []
    @Published var deleteAnchor: String? = nil
    @Published var deleteIDs: Set<String> = []
    @Published var scrollToTopRequest = 0
}

// Coalesce page and export progress for the visible page only. The model
// and download engine still receive every event, as do direct user actions.
@MainActor private final class LibraryUpdates: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private var visibility: AnyCancellable?
    private var changes: AnyCancellable?

    func observe(_ store: AppStore, presentation: WorkspacePresentation, active: Bool) {
        visibility = nil
        changes = nil
        guard active else { return }
        visibility = presentation.$covered.removeDuplicates().sink { [weak self] covered in
            guard let self else { return }
            self.changes = nil
            guard !covered else { return }
            self.changes = store.objectWillChange
                .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in self?.objectWillChange.send() }
            self.objectWillChange.send()
        }
    }
}

private struct LibraryModuleView: View {
    let store: AppStore
    let presentation: WorkspacePresentation
    @StateObject private var updates = LibraryUpdates()
    @ObservedObject var pageState: LibraryPageState
    let tab: LibraryTab
    let isActive: Bool
    let bottomInset: CGFloat
    let onSettings: () -> Void
    let onAuthor: (Comic) -> Void
    let onSavedAuthors: () -> Void
    private var folder: String {
        get { pageState.folder }
        nonmutating set { pageState.folder = newValue }
    }
    private var query: String {
        get { pageState.query }
        nonmutating set { pageState.query = newValue }
    }
    private var submittedQuery: String {
        get { pageState.submittedQuery }
        nonmutating set { pageState.submittedQuery = newValue }
    }
    private var showSearch: Bool {
        get { pageState.showSearch }
        nonmutating set { pageState.showSearch = newValue }
    }
    private var globalSearch: Bool {
        get { pageState.globalSearch }
        nonmutating set { pageState.globalSearch = newValue }
    }
    private var showDownloadedFavorites: Bool {
        get { pageState.favoriteVisibility == .downloaded }
        nonmutating set { pageState.favoriteVisibility = newValue ? .downloaded : .regular }
    }
    private var showHiddenFavorites: Bool {
        get { pageState.favoriteVisibility == .hidden }
        nonmutating set { pageState.favoriteVisibility = newValue ? .hidden : .regular }
    }
    private var showDownloadedRecommendations: Bool {
        get { pageState.showDownloadedRecommendations }
        nonmutating set { pageState.showDownloadedRecommendations = newValue }
    }
    private var mode: SelectionMode {
        get { pageState.mode }
        nonmutating set { pageState.mode = newValue }
    }
    private var selected: Set<String> {
        get { pageState.selected }
        nonmutating set { pageState.selected = newValue }
    }
    private var deleteAnchor: String? {
        get { pageState.deleteAnchor }
        nonmutating set { pageState.deleteAnchor = newValue }
    }
    private var deleteIDs: Set<String> {
        get { pageState.deleteIDs }
        nonmutating set { pageState.deleteIDs = newValue }
    }
    @State private var previewComic: Comic?
    @State private var onlineComic: Comic?
    @State private var downloadAnchor: String?
    @State private var pendingDownloads: [Comic] = []
    @State private var pendingResume: UUID?
    @State private var showDownloadCodeImport = false
    @State private var showQueueOrder = false
    @Environment(\.appLayout) private var layout
    @FocusState private var searchFocused: Bool

    private var searchScope: ComicSearchScope { tab == .favorites ? .favorites : .recommendations }
    private var searchState: ComicSearchState { store.searchState(searchScope) }
    private var source: [Comic] { globalSearch ? searchState.results : (tab == .favorites ? store.favorites : store.recommendations) }
    private var categorizes: Bool {
        tab == .favorites ? store.preferences.favoritesCategorized == true : (tab == .recommendations && store.preferences.recommendationsCategorized == true)
    }
    private var usesLibraryThumbnails: Bool { categorizes || store.preferences.thumbnailPreviewEnabled == true }
    private var comics: [Comic] {
        let blocked = store.blacklistedComicKeys
        return pageState.comicFilter.value(for: LibraryComicFilter(
            comics: source, recommendations: tab == .recommendations, isSearch: globalSearch,
            downloaded: store.downloadedComicKeys,
            excluded: blocked,
            pendingDislikes: Set(store.pendingDislikedComics.map(DownloadCatalog.key)),
            hidden: blocked,
            tagBlacklist: store.tagBlacklist, titleBlacklist: store.titleBlacklist,
            visibility: pageState.favoriteVisibility,
            showDownloaded: showDownloadedRecommendations, folder: folder,
            hideDownloadedInThumbnails: usesLibraryThumbnails))
    }
    private var selectionIDs: [String] { tab == .downloads ? tasks.map { $0.id.uuidString } : comics.map(\.id) }
    private var catalog: [Comic] {
        var seen = Set<String>()
        return (source + store.visibleJobs.map(\.comic)).filter { seen.insert($0.id).inserted }
    }
    private var tasks: [DownloadJob] {
        store.visibleJobs.filter { query.isEmpty || globalSearch || $0.comic.title.localizedCaseInsensitiveContains(query) || $0.comic.id.contains(query) }
    }
    private var busy: Bool { store.signingIn || (globalSearch ? searchState.searching : (tab == .favorites ? store.refreshing : (store.recommending || store.refreshing))) }
    private var failed: Bool {
        !store.connected || (globalSearch ? searchState.failure != nil : (tab == .favorites ? store.favoriteFailure != nil : (store.recommendationFailure != nil || store.favoriteFailure != nil)))
    }
    private var failureKind: LibraryFailureKind {
        if !store.connected { return .load }
        return (globalSearch ? searchState.failureKind : (tab == .favorites ? store.favoriteFailureKind : (store.recommendationFailureKind ?? store.favoriteFailureKind))) ?? .load
    }

    var body: some View {
        VStack(spacing: 6) {
            if tab == .downloads { queueControls.tint(.primary).foregroundStyle(.primary).padding(.horizontal, layout.sideInset) }
            else {
                toolsPane.frame(minHeight: comics.isEmpty ? AppLayout.statusHeaderHeight : nil, alignment: .top)
                    .tint(.primary).foregroundStyle(.primary).padding(.horizontal, layout.sideInset)
            }
            if tab == .downloads { queuePane }
            else { libraryPane }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollDismissesKeyboard(.interactively)
            .accessibilityHidden(!isActive)
            .sheet(item: $previewComic) { CoverPreview(comic: $0, preferences: store.preferences) }
            .sheet(item: $onlineComic) { OnlineComicReader(store: store, comic: $0) }
            .sheet(isPresented: $showDownloadCodeImport) { DownloadCodeImportView(store: store) }
            .sheet(isPresented: $showQueueOrder) { QueueOrderView(store: store) }
            .onAppear { updates.observe(store, presentation: presentation, active: isActive) }
            .onDisappear { updates.observe(store, presentation: presentation, active: false) }
            .onChangeCompat(of: isActive) { _, active in
                updates.observe(store, presentation: presentation, active: active)
                if !active { dismissTransientControls() }
            }
            .onChangeCompat(of: store.platform) { _, _ in resetPage() }
            .onChangeCompat(of: store.account) { _, _ in resetPage() }
    }
    private func resetPage() { showDownloadedFavorites = false; showDownloadedRecommendations = false; showHiddenFavorites = false; endSelection(); folder = "全部收藏夹"; exitSearch() }
    private func dismissTransientControls() {
        // A native page transition already animates. Do not start a second spring
        // or publish unchanged selection values every time a page becomes inactive.
        guard showSearch || searchFocused || mode != .none || !selected.isEmpty else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if showSearch { showSearch = false }
            if searchFocused { searchFocused = false }
            if mode != .none { mode = .none }
            if !selected.isEmpty { selected = [] }
        }
    }
    private func refreshCurrentList() {
        if globalSearch { store.search(submittedQuery, scope: searchScope) }
        else if tab == .favorites { store.refreshFavorites() }
        else { store.loadRecommendations() }
    }
    private func exitSearch() {
        if globalSearch { store.cancelSearch(scope: searchScope) }
        globalSearch = false; showSearch = false; searchFocused = false; query = ""; submittedQuery = ""
    }
    private var toolsPane: some View {
        VStack(spacing: 8) {
            controls
            if showSearch {
                LibrarySearchField(prompt: tr("漫画名、#标签或标签A+标签B"), query: $pageState.query,
                                   focused: $searchFocused, fieldID: "comicSearchField",
                                   submitID: "submitComicSearch", submit: submitSearch)
                    .task { searchFocused = true }
            }
            if globalSearch {
                HStack {
                    Text(tr("搜索：") + submittedQuery).lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Button(tab == .recommendations ? tr("返回推荐") : tr("返回收藏")) { exitSearch() }
                        .buttonStyle(.plain).foregroundStyle(.primary)
                        .fixedSize().contentShape(Rectangle())
                        .accessibilityIdentifier("exitComicSearch")
                }.font(.caption)
            }
            if mode != .none { selectionBar }
        }
    }
    private var libraryPane: some View {
        let displayed = comics
        let downloaded = store.downloadedComicKeys
        let accountJobs = Dictionary(store.jobs.lazy.filter { $0.owner == store.account }.map {
            (DownloadCatalog.key($0.comic), $0)
        }, uniquingKeysWith: { $0.state.sortPriority <= $1.state.sortPriority ? $0 : $1 })
        return VStack(spacing: 0) {
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 9) {
                    Color.clear.frame(height: 0).id("libraryTop")
                    if displayed.isEmpty {
                        emptyLibrary
                    }
                    if categorizes {
                        ForEach(pageState.categories.value(for: displayed)) { group in
                            DisclosureGroup(isExpanded: Binding(get: { pageState.expandedCategories.contains(group.id) }, set: { expanded in
                                var transaction = Transaction(animation: nil)
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    if expanded { pageState.expandedCategories.insert(group.id) }
                                    else { pageState.expandedCategories.remove(group.id) }
                                }
                            })) {
                                libraryGrid(group.comics, jobs: accountJobs, downloaded: downloaded).padding(.top, 6)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder").frame(width: 24)
                                    Text(group.id == "other" ? tr(group.title) : group.title).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(group.comics.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                                }.foregroundStyle(.primary)
                            }.disclosureGroupStyle(PDFCategoryDisclosureStyle(identifier: tab.rawValue + ":" + group.id))
                        }
                    } else {
                        libraryGrid(displayed, jobs: accountJobs, downloaded: downloaded)
                    }
                    if globalSearch && searchState.page > 0 && (searchState.hasMore || searchState.failure != nil) {
                        let next = searchState.page + 1
                        if searchState.searching {
                            ProgressView().tint(.primary).padding(.vertical, 8)
                        } else {
                            Button(searchState.failure == nil ? tr("加载更多") : tr("重试加载更多")) {
                                store.search(submittedQuery, page: next, scope: searchScope)
                            }
                            .task(id: next) {
                                guard isActive, !searchState.searching, searchState.failure == nil, searchState.consecutiveEmptyBatches < 3 else { return }
                                store.search(submittedQuery, page: next, scope: searchScope)
                            }
                        }
                    }
                }.padding(.bottom, 100 + bottomInset)
            }
            .accessibilityIdentifier("libraryScroll-" + tab.rawValue)
            .scrollIndicators(.hidden)
            .libraryScrollEdges()
            .onChangeCompat(of: pageState.scrollToTopRequest) { _, _ in
                withAnimation(.appTransition) { reader.scrollTo("libraryTop", anchor: .top) }
            }
            .refreshable {
                refreshCurrentList()
            }
            }
        }.padding(.horizontal, layout.sideInset).padding(.top, 8)
    }
    private func libraryGrid(_ items: [Comic], jobs: [String: DownloadJob], downloaded: Set<String>) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: usesLibraryThumbnails ? 3 : 1), spacing: 9) {
            ForEach(items) { comic in
                let key = DownloadCatalog.key(comic)
                if usesLibraryThumbnails {
                    thumbnailCard(comic, job: jobs[key], isDownloaded: downloaded.contains(key))
                } else {
                    comicRow(comic, isDownloaded: downloaded.contains(key), isRunning: jobs[key]?.state.isRunning == true)
                }
            }
        }
    }
    private var menuState: LibraryMenuState {
        LibraryMenuState(pageOwner: ObjectIdentifier(pageState), page: tab, mode: mode, visibility: pageState.favoriteVisibility,
                         showDownloadedRecommendations: showDownloadedRecommendations,
                         hasSelection: !selected.isEmpty, deletionAnchor: deleteAnchor, deletionIDs: deleteIDs,
                         usesThumbnails: store.preferences.thumbnailPreviewEnabled == true,
                         downloadCodeEnabled: store.preferences.downloadCodeEnabled == true, categorizes: categorizes)
    }
    private var controls: some View {
        HStack(spacing: 18) {
            if tab == .recommendations {
                searchButton
            } else {
                searchButton
                let folders = Array(Set(store.favorites.flatMap(\.folders))).sorted()
                StableControl(key: FolderMenuState(pageOwner: ObjectIdentifier(pageState), selected: folder, folders: folders)) {
                    Menu {
                        Button(tr("全部收藏夹")) { exitSearch(); folder = "全部收藏夹" }
                        ForEach(folders, id: \.self) { item in
                            Button(folderName(item)) { exitSearch(); folder = item }
                        }
                        Divider()
                        AppButton(tr("已收藏的作者"), systemImage: "person.2", action: onSavedAuthors)
                            .accessibilityIdentifier("savedAuthors")
                    } label: { Label(folder == "全部收藏夹" ? tr("收藏夹") : folderName(folder), systemImage: "folder").lineLimit(1) }
                    .menuOrder(.fixed)
                }.equatable()
            }
            Spacer(minLength: 0)
            StableControl(key: menuState) {
                Menu {
                    AppButton(tr("选择漫画"), systemImage: "checkmark.circle") { beginSelection(.download) }
                    if tab == .favorites {
                        AppButton(mode == .hide ? tr("取消选择") : tr("选择拉入黑名单"), systemImage: mode == .hide ? "xmark.circle" : "nosign") {
                            if mode == .hide { endSelection() } else { beginSelection(.hide) }
                        }
                        Divider()
                        AppButton(tr("刷新当前列表"), systemImage: "arrow.clockwise") { refreshCurrentList() }
                        AppButton(showDownloadedFavorites ? tr("隐藏已下载") : tr("查看已下载"), systemImage: "checkmark.circle") {
                            showDownloadedFavorites.toggle(); endSelection()
                        }

                    } else {
                        AppButton(tr("刷新列表"), systemImage: "arrow.clockwise") { refreshCurrentList() }
                        Divider()
                        if store.preferences.thumbnailPreviewEnabled != true {
                            AppButton(showDownloadedRecommendations ? tr("隐藏已下载") : tr("查看已下载"), systemImage: "checkmark.circle") {
                                showDownloadedRecommendations.toggle(); endSelection()
                            }
                        }
                    }
                    Divider()
                    AppButton(tr("分类"), systemImage: categorizes ? "checkmark" : "circle") {
                        var preferences = store.preferences
                        if tab == .favorites { preferences.favoritesCategorized = !categorizes }
                        else { preferences.recommendationsCategorized = !categorizes }
                        store.savePreferences(preferences)
                    }.accessibilityValue(categorizes ? tr("已开启") : tr("已关闭"))
                    PreviewModeMenuButton(store: store, usesThumbnails: usesLibraryThumbnails)
                        .disabled(categorizes)
                } label: { Label(tr("更多"), systemImage: "ellipsis.circle") }
                    .menuOrder(.fixed)
                    .accessibilityIdentifier("libraryMore-" + tab.rawValue)
            }.equatable()

        }.libraryControlRow()
    }
    private var selectionBar: some View {
        HStack {
            Button(selected.count == selectionIDs.count && !selectionIDs.isEmpty ? tr("取消全选") : tr("全选")) {
                if selected == Set(selectionIDs) { selected = [] } else { selected = Set(selectionIDs) }
            }
            Text(String(format: tr("已选 %ld"), selected.count)).foregroundStyle(.secondary)
            Spacer()
            Button(mode == .hide ? tr("拉入黑名单") : tr("下载")) {
                if tab == .downloads {
                    for job in tasks where selected.contains(job.id.uuidString) && [.paused, .deleted, .failed].contains(job.state) {
                        store.resumeJob(job.id)
                    }
                    endSelection()
                    return
                }
                let items = catalog.filter { selected.contains($0.id) }
                if mode == .hide { store.addToBlacklist(items); endSelection() }
                else { requestDownload(items, anchor: "selection"); if downloadAnchor == nil { endSelection() } }
            }.disabled(selected.isEmpty)
            Button(tr("取消")) { endSelection() }
        }.font(.caption.weight(.medium))
            .popover(isPresented: downloadBinding("selection"), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private var emptyLibrary: some View {
        let state: LibraryStatusIcon.Status
        let title: String
        let identifier: String
        if busy {
            let loadingFavorites = tab == .favorites && !globalSearch
            state = loadingFavorites ? .loading : .searching
            title = loadingFavorites ? tr("正在加载") : tr("正在搜索…")
            identifier = "librarySearching"
        } else if failed {
            let disconnected = failureKind == .network
            state = disconnected ? .disconnected : .failed
            title = disconnected ? tr("网络已断开") : tr("加载失败")
            identifier = disconnected ? "libraryDisconnected" : "libraryFailed"
        } else {
            state = .empty
            title = tr("这里还没有漫画")
            identifier = "libraryEmpty"
        }
        return LibraryStatusMessage(state: state, title: title, identifier: identifier) {
            if !busy && failed && !store.connected {
                Button(tr("前往账号设置")) { onSettings() }.buttonStyle(.bordered)
            } else if !busy && !failed {
                Text(globalSearch ? tr("试试其他漫画名、编号或标签") : (tab == .recommendations && store.favorites.isEmpty ? tr("收藏漫画后，会根据收藏标签推荐") : tr("已下载漫画默认收起，可在更多中查看")))
            }
        }
    }
    private func thumbnailCard(_ comic: Comic, job: DownloadJob?, isDownloaded: Bool) -> some View {
        let anchor = "library:" + DownloadCatalog.key(comic)
        let canDownload = !isDownloaded && job?.state.isRunning != true
        return ZStack(alignment: .topTrailing) {
            Button { if mode != .none { toggle(comic.id) } else { previewComic = comic } } label: {
                ComicThumbnailFace(cardWidth: layout.thumbnailCardWidth) {
                    CoverView(comic: comic, preferences: store.preferences)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(comic.title)
            .contextMenu {
                StableControl(key: ComicContextMenuState(owner: ObjectIdentifier(store), account: store.account, comic: comic, reference: tab.rawValue + anchor, flags: [mode == .none, canDownload, store.scanningDownloads, store.preferences.onlinePreviewEnabled == true, store.isComicBlacklisted(comic)])) {
                    if mode == .none && canDownload {
                        AppButton(tr("下载漫画"), systemImage: "arrow.down") {
                            requestDownload([comic], anchor: anchor)
                        }.disabled(store.scanningDownloads)
                    }
                    comicMenu(comic, anchor: anchor)
                }.equatable()
            }

            // The menu lifts the face for its preview. Keep live job controls
            // outside that view so updates remain visible as the menu closes.
            if mode != .none {
                checkmark(comic.id).padding(12).allowsHitTesting(false)
            } else if let job, !isDownloaded, job.state.isRunning || job.state == .paused || job.state == .failed {
                ThumbnailProgressButton(job: job) {
                    if job.state.isRunning { store.engine.pause(job.id) }
                    else { requestDownload([comic], anchor: anchor, resume: job.id) }
                }.padding(3)
            }
        }
            .opacity(tab == .recommendations && store.isPendingDislike(comic) ? 0.45 : 1)
            .accessibilityElement(children: .contain).accessibilityIdentifier("comicCard-" + comic.id)
            .popover(isPresented: downloadBinding(anchor), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private func comicRow(_ comic: Comic, isDownloaded: Bool, isRunning: Bool) -> some View {
        HStack(spacing: 10) {
            if mode != .none { checkmark(comic.id) }
            Button { if mode != .none { toggle(comic.id) } else { previewComic = comic } } label: {
                CoverView(comic: comic, preferences: store.preferences).frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).accessibilityLabel(tr("预览封面 ") + comic.title)
                .accessibilityIdentifier("cover-" + comic.id)
            VStack(alignment: .leading, spacing: 5) {
                Text(comic.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(comic.reason.isEmpty ? comic.reference : AppLanguage.current.recommendationReason(comic.reason)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if mode == .none {
                if isDownloaded {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.primary)
                        .accessibilityLabel(String(format: tr("已下载 %@"), comic.title)).accessibilityIdentifier("downloaded-" + comic.id)
                } else if isRunning {
                    ProgressView().tint(.primary).controlSize(.regular).frame(width: 28, height: 28)
                        .accessibilityLabel(tr("正在下载 ") + comic.title).accessibilityIdentifier("downloading-" + comic.id)
                } else {
                    Button { requestDownload([comic], anchor: "library:" + DownloadCatalog.key(comic)) } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }
                        .accessibilityLabel(String(format: tr("下载 %@"), comic.title)).disabled(store.scanningDownloads)
                }
            }
        }.padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
            .opacity(tab == .recommendations && store.isPendingDislike(comic) ? 0.45 : 1)
            .accessibilityElement(children: .contain).accessibilityIdentifier("comicCard-" + comic.id)
            .accessibilityValue(tab == .recommendations && store.isPendingDislike(comic) ? tr("已标记不喜欢，刷新后隐藏") : "")
            .contentShape(Rectangle()).appTapAtLocation { location in
                if mode != .none { toggle(comic.id) }
                else if location.x <= layout.cardWidth * 0.8 { previewComic = comic }
            }
            .contextMenu {
                StableControl(key: ComicContextMenuState(owner: ObjectIdentifier(store), account: store.account, comic: comic, reference: tab.rawValue + "row", flags: [mode == .none, store.scanningDownloads, store.preferences.onlinePreviewEnabled == true, store.isComicBlacklisted(comic)])) {
     comicMenu(comic, anchor: "library:" + DownloadCatalog.key(comic))
                }.equatable()
            }
            .popover(isPresented: downloadBinding("library:" + DownloadCatalog.key(comic)), attachmentAnchor: .rect(.bounds), arrowEdge: nil) { cardActionContent }
    }
    private var queueControls: some View {
        VStack(spacing: 6) {
            HStack {
                AppButton(tr("全部开始"), systemImage: "play.fill") { store.startAll() }.accessibilityIdentifier("startAll")
                Spacer()
                AppButton(tr("全部暂停"), systemImage: "pause.fill") { store.pauseAll() }.accessibilityIdentifier("pauseAll")
                StableControl(key: menuState) {
                    Menu {
                        AppButton(tr("调整下载顺序"), systemImage: "arrow.up.arrow.down") { showQueueOrder = true }
                        Button(tr("选择任务")) { beginSelection(.download) }
                        Button(tr("删除任务及下载缓存"), role: .destructive) {
                            if mode == .none { beginSelection(.download) }
                            else if !selected.isEmpty { deleteIDs = selected; deleteAnchor = "queue" }
                        }.disabled(mode != .none && selected.isEmpty)
                        Divider()
                        PreviewModeMenuButton(store: store, usesThumbnails: store.preferences.thumbnailPreviewEnabled == true)
                        if store.preferences.downloadCodeEnabled == true {
                            AppButton(tr("粘贴下载码"), systemImage: "doc.on.clipboard") { showDownloadCodeImport = true }
                                .accessibilityIdentifier("importDownloadCode")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuOrder(.fixed)
                    .accessibilityLabel(tr("任务操作"))
                }.equatable()
                    .popover(isPresented: deletionBinding("queue"), attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
                        deletionContent
                    }
            }.libraryControlRow()
            HStack {
                Label(tr("漫画下载状态"), systemImage: "arrow.down.to.line.compact").font(.headline)
                Spacer()
                Text(String(format: tr("%ld 个任务"), tasks.count)).font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: AppLayout.libraryControlRowHeight)
            if mode != .none { selectionBar }
        }
    }
    private var queuePane: some View {
        let displayed = tasks
        return VStack(spacing: 0) {
            ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 9) {
                    Color.clear.frame(height: 0).id("queueTop")
                    if displayed.isEmpty {
                        LibraryStatusMessage(state: .queue, title: tr("下载队列空空的"), identifier: "queueEmpty") {
                            Text(tr("选一本漫画开始，进度会显示在这里"))
                        }
                    }
                    ForEach(displayed) { job in jobRow(job).id(job.id) }
                }.padding(.top, 8).padding(.horizontal, layout.sideInset).padding(.bottom, 24 + bottomInset)
            }.scrollIndicators(.hidden).libraryScrollEdges()
                .task(id: isActive ? store.pendingAuthorJob : nil) {
                    guard isActive, let id = store.pendingAuthorJob, displayed.contains(where: { $0.id == id }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled, store.pendingAuthorJob == id else { return }
                    reader.scrollTo(id, anchor: .center)
                    store.pendingAuthorJob = nil
                }
                .onChangeCompat(of: pageState.scrollToTopRequest) { _, _ in
                    withAnimation(.appTransition) { reader.scrollTo("queueTop", anchor: .top) }
                }
            }
        }
    }
    private func jobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: 10) {
            if mode != .none { checkmark(job.id.uuidString) }
            Button { if mode != .none { toggle(job.id.uuidString) } else { previewComic = job.comic } } label: {
                CoverView(comic: job.comic, preferences: store.preferences).frame(width: 48, height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain).accessibilityLabel(tr("预览封面 ") + job.comic.title)
                .accessibilityIdentifier("cover-" + job.comic.id)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text(job.comic.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                    if mode == .none { taskButton(job) }
                }
                if job.owner != store.account || job.comic.source != store.platform {
                    Text(job.comic.source.label + " · " + ComicPlatform.username(job.owner))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                JobProgressBar(value: job.displayProgress, reversed: job.state == .exporting)
                    .accessibilityIdentifier("jobProgress-" + job.comic.id)
                HStack {
                    Text(tr(job.state.label)).foregroundStyle(job.state == .failed ? .red : .secondary).accessibilityIdentifier("jobState-" + job.comic.id)
                    Spacer()
                    Text(tr(job.progressLabel)).accessibilityIdentifier("jobProgressLabel-" + job.comic.id)
                }.font(.caption2).monospacedDigit()
                if let estimate = store.engine.transferEstimate(job) {
                    Text(estimate).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                if !job.message.isEmpty { Text(AppLanguage.current.savedMessage(job.message)).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
            }
        }.padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
            .accessibilityElement(children: .contain).accessibilityIdentifier("jobCard-" + job.comic.id)
            .contentShape(Rectangle()).appTapAtLocation { location in
                if mode != .none { toggle(job.id.uuidString) }
                else if location.x <= layout.cardWidth * 0.8 { previewComic = job.comic }
            }
            .contextMenu {
                StableControl(key: ComicContextMenuState(owner: ObjectIdentifier(store), account: store.account, comic: job.comic, reference: job.id.uuidString + (job.output?.absoluteString ?? ""), flags: [job.state.isRunning, store.preferences.onlinePreviewEnabled == true, store.isComicBlacklisted(job.comic)])) {
                    if job.state.isRunning {
                        if job.state != .exporting {
                            AppButton(tr("优先下载"), systemImage: "arrow.up.to.line") { store.prioritize(job.id) }
                        }
                        AppButton(tr("暂停下载"), systemImage: "pause") { store.engine.pause(job.id) }
                    } else if job.skippedPages?.isEmpty == false || job.state == .failed {
                        AppButton(tr("检查并补页"), systemImage: "doc.badge.arrow.up") { store.repairPages(job.id) }
                    }
                    comicMenu(job.comic, anchor: "job:" + job.id.uuidString, task: job)
                    if let output = job.output { ShareLink(item: output) { Label(tr("分享 PDF"), systemImage: "square.and.arrow.up") } }
                }.equatable()
            }
            .popover(isPresented: jobConfirmationBinding("job:" + job.id.uuidString), attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
                if deleteAnchor != nil { deletionContent }
                else { cardActionContent }
            }
    }
    @ViewBuilder private func taskButton(_ job: DownloadJob) -> some View {
        if job.state == .completed {
            if let output = job.output { ShareLink(item: output) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel(tr("分享 PDF")) }
        } else if [.paused, .failed, .deleted].contains(job.state) {
            Button { requestDownload([job.comic], anchor: "job:" + job.id.uuidString, resume: job.id) } label: { Image(systemName: "play.circle.fill").font(.title3) }.accessibilityLabel(tr("继续下载")).accessibilityIdentifier("resume-" + job.comic.id)
        } else {
            Button { store.engine.pause(job.id) } label: { Image(systemName: "pause.circle").font(.title3) }.accessibilityLabel(tr("暂停下载"))
        }
    }
    @ViewBuilder private func comicMenu(_ comic: Comic, anchor: String, task: DownloadJob? = nil) -> some View {
        if tab == .downloads { AppButton(tr("详细信息"), systemImage: "info.circle") { previewComic = comic } }
        AppButton(tr("查看作者信息"), systemImage: "person.crop.circle") { onAuthor(comic) }
        if store.preferences.onlinePreviewEnabled == true && (tab == .favorites || tab == .recommendations) {
            AppButton(tr("在线预览"), systemImage: "book") { onlineComic = comic }
        }
        AppButton(tr("拉入黑名单"), systemImage: "nosign") { store.addToBlacklist([comic], forAccount: task?.owner) }
            .disabled(store.isAutomaticExcluded(comic, owner: task?.owner))
        if let task {
            AppButton(tr("删除任务及下载缓存"), systemImage: "trash", role: .destructive) {
                deleteIDs = [task.id.uuidString]; deleteAnchor = anchor
            }
        }
    }
    private func deletionBinding(_ anchor: String) -> Binding<Bool> {
        Binding(get: { deleteAnchor == anchor }, set: {
            if !$0 && deleteAnchor == anchor { deleteAnchor = nil; deleteIDs = [] }
        })
    }
    private func jobConfirmationBinding(_ anchor: String) -> Binding<Bool> {
        let deletion = deletionBinding(anchor)
        let download = downloadBinding(anchor)
        return Binding(get: { deletion.wrappedValue || download.wrappedValue }, set: {
            if !$0 {
                deletion.wrappedValue = false
                download.wrappedValue = false
            }
        })
    }
    private func downloadBinding(_ anchor: String) -> Binding<Bool> {
        Binding(get: { downloadAnchor == anchor }, set: {
            if !$0 {
                if downloadAnchor == anchor { downloadAnchor = nil; pendingDownloads = []; pendingResume = nil }
            }
        })
    }
    private func requestDownload(_ comics: [Comic], anchor: String, resume: UUID? = nil) {
        let owner = resume.flatMap { id in store.jobs.first(where: { $0.id == id })?.owner }
        if comics.contains(where: { store.isAutomaticExcluded($0, owner: owner) }) {
            pendingDownloads = comics; pendingResume = resume; downloadAnchor = anchor
        } else if let resume { store.resumeJob(resume) }
        else { store.enqueue(comics) }
    }
    @ViewBuilder private var cardActionContent: some View {
        if downloadAnchor != nil {
            ComicConfirmationPopover(
                title: pendingDownloads.count == 1 ? tr("该漫画在黑名单中，是否下载？") : tr("包含黑名单漫画，是否下载？"),
                message: "", tint: store.preferences.accent,
                identifier: "confirmExcludedDownload", singleLine: true) {
                    if let id = pendingResume { store.resumeJob(id, confirmedExcluded: true) }
                    else { store.enqueue(pendingDownloads, confirmedExcluded: true) }
                    downloadAnchor = nil; pendingDownloads = []; pendingResume = nil; endSelection()
            }
        }
    }
    private var deletionContent: some View {
        ComicConfirmationPopover(
            title: tr("删除任务及缓存？"),
            message: "", tint: .red, identifier: "confirmDelete",
            destructive: true, singleLine: true) {
                let ids = deleteIDs
                deleteAnchor = nil; deleteIDs = []
                store.deleteTasks(ids: Set(ids.compactMap(UUID.init(uuidString:)))); endSelection()
        }
    }
    private func checkmark(_ id: String) -> some View {
        Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
            .font(.title2).foregroundStyle(selected.contains(id) ? store.preferences.accent : Color.secondary)
            .frame(width: 28).transition(.move(edge: .leading).combined(with: .opacity))
            .accessibilityLabel(selected.contains(id) ? tr("已选择") : tr("未选择"))
    }
    private func toggle(_ id: String) { if !selected.insert(id).inserted { selected.remove(id) } }
    private var searchButton: some View {
        AppButton(tr("搜索"), systemImage: "magnifyingglass") {
            showSearch = true; searchFocused = true; endSelection()
        }.accessibilityIdentifier("openComicSearch")
    }
    private func submitSearch() {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        query = value; submittedQuery = value; globalSearch = true; searchFocused = false; showSearch = false
        store.search(value, scope: searchScope)
    }
    private func beginSelection(_ value: SelectionMode) { withAnimation(.appTransition) { mode = value; selected = [] } }
    private func endSelection() {
        guard mode != .none || !selected.isEmpty else { return }
        withAnimation(.appTransition) {
            if mode != .none { mode = .none }
            if !selected.isEmpty { selected = [] }
        }
    }
}

struct ComicConfirmationPopover: View {
    let title: String
    let message: String
    let tint: Color
    let identifier: String
    var destructive = false
    var singleLine = false
    var confirmationLabel = tr("确认")
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: destructive ? 12 : 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .lineLimit(singleLine ? 1 : nil)
                    .minimumScaleFactor(singleLine ? 0.75 : 1)
                if !message.isEmpty { Text(message) }
            }.font(.body).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(role: destructive ? .destructive : nil, action: action) {
                Text(confirmationLabel).font(.body.weight(.medium)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, minHeight: destructive ? 44 : 50)
                    .background(Color.primary.opacity(0.10), in: Capsule())
                    .contentShape(Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier(identifier)
        }
        .padding(destructive ? 14 : 20)
        .frame(idealWidth: destructive ? (singleLine ? 184 : 264) : nil,
               maxWidth: destructive ? (singleLine ? 184 : 264) : nil)
        .frame(width: destructive ? nil : (singleLine ? 300 : 260))
        .fixedSize(horizontal: false, vertical: true)
        .appCompactConfirmation()
    }
}

struct LibraryStatusMessage<Detail: View>: View {
    let state: LibraryStatusIcon.Status
    let title: String
    let identifier: String
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(spacing: 8) {
            LibraryStatusIcon(state: state)
            Text(title).font(.headline).accessibilityIdentifier(identifier)
            detail().font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .foregroundStyle(.primary)
        .tint(.primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

struct LibraryStatusIcon: View {
    enum Status { case queue, loading, searching, disconnected, failed, empty }
    let state: Status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            switch state {
            case .queue:
                Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .medium))
            case .loading:
                Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .medium))
                    .appPulse(active: !reduceMotion)
            case .searching:
                SearchActivityArtwork()
            case .disconnected:
                Image(systemName: "wifi.slash").font(.system(size: 27, weight: .medium)).offset(y: -5)
                Capsule().fill(Color.primary.opacity(0.3)).frame(width: 24, height: 3).offset(y: 20)
            case .empty:
                RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.3), lineWidth: 1.5)
                    .frame(width: 23, height: 29).rotationEffect(.degrees(-14)).offset(x: -9, y: -1)
                Image(systemName: "book.closed").font(.system(size: 28, weight: .medium)).offset(x: 5, y: 2)
            case .failed:
                Image(systemName: "doc.text").font(.system(size: 27, weight: .medium)).offset(x: -4, y: -3)
                Image(systemName: "xmark.circle.fill").font(.system(size: 17, weight: .semibold)).offset(x: 12, y: 13)
            }
        }.symbolRenderingMode(.monochrome).foregroundStyle(.primary).frame(width: state == .searching ? 100 : 62, height: 68).accessibilityHidden(true)

    }
}

struct JobProgressBar: View {
    let value: Double
    let reversed: Bool
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: reversed ? .trailing : .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(Color.primary).frame(width: geometry.size.width * min(1, max(0, value)))
            }
        }.frame(height: 4).animation(.linear(duration: 0.2), value: value)
            .accessibilityLabel(reversed ? tr("PDF 合成进度，从右向左") : tr("图片下载进度"))
            .accessibilityValue("\(Int(value * 100))%")
    }
}

struct ComicCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06), lineWidth: 0.7)
                .allowsHitTesting(false) }
    }
}

// Keep notice-only state out of ContentView so remembering the previous page
// does not invalidate the native pager a second time during its transition.
@MainActor private struct FloatingLibraryNotice: View {
    let store: AppStore
    let presentation: WorkspacePresentation
    let favorites: LibraryPageState
    let recommendations: LibraryPageState
    let tab: LibraryTab
    private var showsNotice: Bool { tab == .favorites || tab == .recommendations }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if showsNotice {
                SharedLibraryNotice(store: store, presentation: presentation, favorites: favorites, recommendations: recommendations,
                                    tab: tab, isVisible: true)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showsNotice)
    }
}

// A single SwiftUI capsule stays outside the paged TabView.
@MainActor private struct SharedLibraryNotice: View {
    let store: AppStore
    let presentation: WorkspacePresentation
    @StateObject private var updates = LibraryUpdates()
    @ObservedObject var favorites: LibraryPageState
    @ObservedObject var recommendations: LibraryPageState
    @AppStorage(AppLanguage.key) private var language = AppLanguage.simplified.rawValue
    let tab: LibraryTab
    let isVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            noticeText(tab).id(language)
        }.foregroundStyle(.primary).frame(maxWidth: .infinity).frame(height: 66)
            .contentShape(Capsule())
            .modifier(NoticeCapsuleStyle(transparent: true))
            .accessibilityElement(children: .combine)
            .accessibilityHidden(!isVisible)
            .accessibilityIdentifier("sharedNoticeCapsule")
            .onAppear { updates.observe(store, presentation: presentation, active: true) }
            .onDisappear { updates.observe(store, presentation: presentation, active: false) }
            .allowsHitTesting(false)
    }
    private func noticeText(_ page: LibraryTab) -> some View {
        let search = store.searchState(.recommendations)
        let startedAt = recommendations.globalSearch ? search.startedAt : store.recommendationStartedAt
        let busy = recommendations.globalSearch ? search.searching : store.recommending
        let failure = recommendations.globalSearch ? search.failure : (store.recommendationFailure ?? store.favoriteFailure)
        return Group {
            if page == .recommendations, tab == page, isVisible,
               busy, failure == nil, let start = startedAt {
                SimulatedSearchProgressText(startedAt: start)
            } else { Text(message(for: page)) }
        }
            .accessibilityHidden(tab != page)
            .padding(.horizontal, 52)
            .frame(maxWidth: .infinity)
            .font(.caption)
            .monospacedDigit()
            .multilineTextAlignment(.center).lineLimit(2)
            .transaction { $0.animation = nil }
    }
    private func message(for page: LibraryTab) -> String {
        let state = page == .favorites ? favorites : recommendations
        let search = store.searchState(page == .favorites ? .favorites : .recommendations)
        let progress = state.globalSearch ? search.load : (page == .favorites ? store.favoriteLoad : store.recommendationLoad)
        let failure = state.globalSearch ? search.failure : (page == .favorites ? store.favoriteFailure : (store.recommendationFailure ?? store.favoriteFailure))
        let kind = !store.connected ? LibraryFailureKind.load : (state.globalSearch ? search.failureKind : (page == .favorites ? store.favoriteFailureKind : (store.recommendationFailureKind ?? store.favoriteFailureKind))) ?? .load
        let busy = store.signingIn || (state.globalSearch ? search.searching : (page == .favorites ? store.refreshing : (store.recommending || store.refreshing)))
        return failure.map { (kind == .network ? tr("网络已断开 · ") : tr("加载失败 · ")) + AppLanguage.current.savedMessage($0) }
            ?? (busy ? progress.text : (progress.fraction == 1 ? progress.stage : tr("准备就绪")))
    }
}

private struct NoticeCapsuleStyle: ViewModifier {
    var interactive = false
    var transparent = false
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !AppAppearance.forceTraditional {
            if transparent {
                content.background {
                    Color.clear
                        .glassEffect(.regular, in: Capsule())
                        .allowsHitTesting(false)
                }
                .contentShape(.accessibility, Rectangle())
            } else {
            content.glassEffect(.regular.interactive(interactive), in: Capsule())
                .contentShape(.accessibility, Rectangle())
            }
        } else {
            traditional(content)
        }
        #else
        traditional(content)
        #endif
    }
    private func traditional(_ content: Content) -> some View {
        content.background(Color(uiColor: .secondarySystemGroupedBackground).opacity(transparent ? 0.85 : 1), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1).allowsHitTesting(false) }
    }
}

struct CoverPreview: View {
    let comic: Comic
    let preferences: Preferences
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GeometryReader { bounds in
                        if let image {
                            let scale = min(bounds.size.width / image.size.width, bounds.size.height / image.size.height)
                            Image(uiImage: image).resizable()
                                .frame(width: image.size.width * scale, height: image.size.height * scale)
                                .comicImageBrightness()
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                                .accessibilityIdentifier("detailCoverImage")
                                .accessibilityLabel(tr("漫画封面"))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ProgressView().tint(.primary).controlSize(.large)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }.frame(maxWidth: .infinity).frame(height: AppLayout(width: geometry.size.width, height: geometry.size.height).previewHeight)
                    Text(comic.title).font(.title2.bold())
                    Text(comic.reference).font(.subheadline).foregroundStyle(.secondary)
                    if !comic.tags.isEmpty { Text(comic.tags.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary) }
                    HStack { Label(comic.folders.map(folderName).joined(separator: tr("、")), systemImage: "folder"); Spacer(); Text(AppLanguage.current.recommendationReason(comic.reason)).foregroundStyle(.secondary) }.font(.footnote)
                }.padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
            }
            }.navigationTitle(tr("封面详情")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { Text(tr("完成")).foregroundStyle(.primary) }.tint(.primary) } }
        }.task {
            do { image = UIImage(data: try await CoverCache.shared.load(comic: comic, preferences: preferences)) } catch { }
        }.tint(preferences.accent).preferredColorScheme(preferences.colorScheme)
    }
}

struct CoverView: View {
    let comic: Comic
    let preferences: Preferences
    @State private var image: UIImage?
    var body: some View {
        Color.clear
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill().comicImageBrightness() }
                else { Image(systemName: "book.closed").foregroundStyle(.secondary) }
            }
            .clipped().accessibilityHidden(true)
            .task(id: DownloadCatalog.key(comic)) {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ui-fixture-v120") {
                    let varied = ProcessInfo.processInfo.arguments.contains("--thumbnail-layout-fixture")
                    let size = !varied ? CGSize(width: 90, height: 120) : (comic.id == "10002" ? CGSize(width: 360, height: 90) : CGSize(width: 90, height: 300))
                    image = UIGraphicsImageRenderer(size: size).image { context in
                        let color: UIColor = comic.id == "10001" ? .systemBlue : (comic.id == "10002" ? .systemOrange : .systemGreen)
                        color.setFill(); context.fill(CGRect(origin: .zero, size: size))
                    }
                    return
                }
                #endif
                do {
                    let thumbnail = try await CoverCache.shared.thumbnail(comic: comic, preferences: preferences)
                    try Task.checkCancellation()
                    image = thumbnail
                } catch { /* Cover failure does not block the queue. */ }
            }
    }
}
