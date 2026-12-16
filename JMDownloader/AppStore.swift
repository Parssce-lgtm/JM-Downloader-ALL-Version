import SwiftUI
import Combine

@MainActor
final class AppStore: ObservableObject {
    static let shared: AppStore = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-fixture-v120") { return AppStore(inMemory: true) }
        #endif
        return AppStore()
    }()
    @Published var preferences = Preferences()
    @Published var jobs: [DownloadJob] = []
    @Published var libraries: [String: Library] = [:]
    @Published var account = "" {
        didSet {
            if oldValue != account {
                pendingDislikedComics = []
                continuedJobIDs.formIntersection(jobs.lazy.filter { $0.state == .paused || $0.state == .failed }.map(\.id))
            }
        }
    }
    @Published var accounts: [String] = []
    @Published var recommendations: [Comic] = []
    // Keep feedback in the current feed until the next recommendation refresh.
    @Published var pendingDislikedComics: [Comic] = []
    private var recommendationID = UUID()
    var recommendationSort: RecommendationSort { preferences.recommendationOrder ?? .likes }
    private static func blacklistTokens(_ value: String?) -> [String] {
        (value ?? "").replacingOccurrences(of: "，", with: ",").split { $0 == "," || $0.isNewline }
            .map { RecommendationRanking.normalized(String($0)) }.filter { !$0.isEmpty }
    }
    var tagBlacklist: [String] {
        Self.blacklistTokens(preferences.tagBlacklist)
    }
    var titleBlacklist: [String] { Self.blacklistTokens(preferences.titleBlacklist) }
    func isBlocked(_ comic: Comic) -> Bool {
        RecommendationRanking.blocked(comic, blacklist: tagBlacklist)
            || titleBlacklist.contains { RecommendationRanking.normalized(comic.title).contains($0) }
    }
    var searchResults: [Comic] {
        get { searchState().results }
        set { searches[.general, default: ComicSearchState()].results = newValue }
    }
    @Published var logs: [LogEntry] = []
    @Published var signingIn = false
    @Published var refreshing = false
    @Published var recommending = false
    var searching: Bool {
        get { searchState().searching }
        set { searches[.general, default: ComicSearchState()].searching = newValue }
    }
    @Published var favoriteLoad = LibraryLoadProgress(stage: "准备加载")
    @Published var recommendationLoad = LibraryLoadProgress(stage: "准备加载")
    private(set) var recommendationStartedAt: Date?
    var searchLoad: LibraryLoadProgress {
        get { searchState().load }
        set { searches[.general, default: ComicSearchState()].load = newValue }
    }
    @Published var favoriteFailure: String?
    @Published var recommendationFailure: String?
    var searchFailure: String? {
        get { searchState().failure }
        set { searches[.general, default: ComicSearchState()].failure = newValue }
    }
    @Published var favoriteFailureKind: LibraryFailureKind?
    @Published var recommendationFailureKind: LibraryFailureKind?
    var searchFailureKind: LibraryFailureKind? {
        get { searchState().failureKind }
        set { searches[.general, default: ComicSearchState()].failureKind = newValue }
    }
    @Published var alert: String?
    @Published var clients: [String: any ComicAPI] = [:]
    @Published var checkingSubscriptions = Set<String>()
    var platform: ComicPlatform { preferences.selectedPlatform ?? .jmcomic }
    var displayAccount: String { ComicPlatform.username(account) }
    let engine = DownloadEngine()
    let background = BackgroundWork()
    @Published var downloadedFiles = Set<String>()
    @Published private(set) var downloadUsage: [DownloadUsageItem] = []
    @Published var scanningDownloads = false
    @Published var scanNotice = ""
    @Published var coverCacheRevision = 0
    @Published var coverCacheBytes: Int64 = 0
    private var scanTask: Task<Void, Never>?
    private var scanID = UUID()
    private var renewals: [String: Task<any ComicAPI, Error>] = [:]
    private var generation = UUID()
    private var activeAccounts: [ComicPlatform: String] = [:]
    private var recommendationTask: Task<Void, Never>?
    @Published private var searches: [ComicSearchScope: ComicSearchState] = [:]
    private var searchIDs: [ComicSearchScope: UUID] = [:]
    private var searchTasks: [ComicSearchScope: Task<Void, Never>] = [:]
    private var refreshTask: Task<Void, Never>?
    private var didStart = false
    private var savedAccount = ""
    private var persistenceHealthy = true
    private let persistence: SnapshotPersistence
    private var progressSaveTask: Task<Void, Never>?
    private var progressRevision = UUID()
    private var lastPersistenceError: String?
    private let inMemoryCaching: Bool
    let pdfLibrary: LocalPDFLibraryState
    private var tagCaches: [String: ComicTagCache] = [:]
    private var lastRecommendationProgress = Date.distantPast
    private func tagCache(for owner: String) -> ComicTagCache {
        if let cache = tagCaches[owner] { return cache }
        let cache = inMemoryCaching ? ComicTagCache() : ComicTagCache.persistent(account: owner)
        tagCaches[owner] = cache
        return cache
    }
    var favorites: [Comic] { libraries[account]?.favorites ?? [] }
    var excluded: [Comic] { libraries[account]?.excluded ?? [] }
    var hiddenComics: [Comic] {
        let keys = libraries[account]?.hiddenComicKeys ?? []
        var seen = Set<String>()
        var comics = (favorites + (libraries[account]?.hiddenComics ?? []) + excluded + jobs.filter { $0.owner == account }.map(\.comic))
            .filter { keys.contains(DownloadCatalog.key($0)) && seen.insert(DownloadCatalog.key($0)).inserted }
        // Older snapshots may retain a hidden key after the server removed its favorite.
        for key in keys.sorted() where !seen.contains(key) {
            let parts = key.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let platform = ComicPlatform(rawValue: String(parts[0])) {
                comics.append(Comic(id: String(parts[1]), title: tr("已隐藏的漫画"), platform: platform))
            }
        }
        return comics
    }
    var restrictedComics: [Comic] {
        var seen = Set<String>()
        return (excluded + hiddenComics).filter { seen.insert(DownloadCatalog.key($0)).inserted }
    }
    func isDisliked(_ comic: Comic) -> Bool {
        libraries[account]?.dislikedComicKeys?.contains(DownloadCatalog.key(comic)) == true
    }
    func isPendingDislike(_ comic: Comic) -> Bool {
        pendingDislikedComics.contains { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }
    }
    private func visibleRecommendations(_ comics: [Comic]) -> [Comic] {
        var seen = Set<String>()
        return (comics + pendingDislikedComics).filter {
            !isBlocked($0) && (!isAutomaticExcluded($0) || isPendingDislike($0)) && seen.insert(DownloadCatalog.key($0)).inserted
        }
    }
    func isHiddenFavorite(_ comic: Comic) -> Bool {
        libraries[account]?.hiddenComicKeys?.contains(DownloadCatalog.key(comic)) == true
    }
    func hideFavorites(_ comics: [Comic]) {
        guard !account.isEmpty else { return }
        var keys = libraries[account]?.hiddenComicKeys ?? []
        keys.formUnion(comics.map(DownloadCatalog.key))
        libraries[account, default: Library()].hiddenComicKeys = keys
        var saved = libraries[account]?.hiddenComics ?? []
        for comic in comics { saved.removeAll { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }; saved.append(comic) }
        libraries[account]?.hiddenComics = saved
        persist(); log(tr("已隐藏漫画，可在收藏的更多菜单中查看并恢复"))
    }
    func showFavorite(_ comic: Comic) {
        libraries[account]?.hiddenComicKeys?.remove(DownloadCatalog.key(comic))
        libraries[account]?.hiddenComics?.removeAll { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }
        persist()
    }
    func isAutomaticExcluded(_ comic: Comic, owner: String? = nil) -> Bool {
        let library = libraries[owner ?? account]
        let key = DownloadCatalog.key(comic)
        return library?.excluded.contains { DownloadCatalog.key($0) == key } == true
            || library?.hiddenComicKeys?.contains(key) == true
            || library?.dislikedComicKeys?.contains(key) == true
            || pdfLibrary.exclusions.contains { $0.blacklistKey == key }
    }
    var connected: Bool { clients[account] != nil }
    func accountForComics(on source: ComicPlatform) -> String? {
        if ComicPlatform.ofAccount(account) == source, clients[account] != nil { return account }
        if let owner = activeAccounts[source], clients[owner] != nil { return owner }
        return clients.keys.sorted().first { ComicPlatform.ofAccount($0) == source }
    }
    @Published var pendingAuthorJob: UUID?

    func enqueueAuthorWork(_ comic: Comic, owner: String, confirmed: Bool) {
        let origin = account
        if scanningDownloads, let scanTask {
            Task { [weak self] in
                await scanTask.value
                guard let self, self.account == origin, self.clients[owner] != nil else { return }
                self.enqueueAuthorWork(comic, owner: owner, confirmed: confirmed)
            }
            return
        }
        guard clients[owner] != nil, comic.source == ComicPlatform.ofAccount(owner) else {
            alert = tr("请先登录对应的漫画平台。")
            return
        }
        enqueue([comic], confirmedExcluded: confirmed, forAccount: owner)
        if let job = jobs.first(where: { $0.owner == owner && $0.comic.source == comic.source && $0.comic.id == comic.id && $0.state != .deleted }) {
            if owner != origin {
                change(job.id) { $0.authorQueueAccount = origin }
                persist()
            }
            pendingAuthorJob = job.id
        }
    }

    private var continuedJobIDs = Set<UUID>()

    private func belongsToQueue(_ job: DownloadJob) -> Bool {
        if job.isInActiveBatch || continuedJobIDs.contains(job.id) { return true }
        if job.comic.source == platform && (account.isEmpty || job.owner == account) { return true }
        return job.authorQueueAccount == account && accountForComics(on: job.comic.source) == job.owner
    }

    var visibleJobs: [DownloadJob] {
        jobs.filter { belongsToQueue($0) && (!preferences.hideCompleted || $0.state != .completed)
            && (!preferences.hideDeleted || $0.state != .deleted) }.sorted {
                if $0.state.isRunning && $1.state.isRunning && $0.queueRank != $1.queueRank {
                    return ($0.queueRank ?? .max) < ($1.queueRank ?? .max)
                }
                return $0.state.sortPriority == $1.state.sortPriority ? $0.created > $1.created : $0.state.sortPriority < $1.state.sortPriority
            }
    }
    init(inMemory: Bool = false, snapshotWriter: ((AppSnapshot) throws -> Void)? = nil) {
        inMemoryCaching = inMemory
        var pdfStateURL: URL? = inMemory ? nil : DiskStore.root.appendingPathComponent("pdf-library.json")
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--pdf-menu-fixture") {
            pdfStateURL = DiskStore.root.appendingPathComponent("pdf-menu-fixture.json")
            if ProcessInfo.processInfo.arguments.contains("--reset-pdf-menu-fixture") {
                try? FileManager.default.removeItem(at: pdfStateURL!)
            }
        }
        #endif
        pdfLibrary = LocalPDFLibraryState(persistenceURL: pdfStateURL, legacyDefaults: inMemory ? nil : .standard)
        persistence = SnapshotPersistence(writer: snapshotWriter ?? (inMemory ? { _ in } : DiskStore.save))
        background.store = self
        if inMemory { engine.store = self; return }
        do {
            var data = try DiskStore.load()
            if data.preferences.restoreRootDirectoryDefault() { try DiskStore.save(data) }
            preferences = data.preferences; jobs = data.jobs; libraries = data.libraries; savedAccount = data.lastAccount
            preferences.recommendationOrder = .likes
        } catch { persistenceHealthy = false; alert = tr("本地记录无法读取，原始文件已保留。请先备份再处理。") }
        accounts = SecureStore.accounts()
        if preferences.remember {
            // Show the saved bookshelf immediately. Restore validated session hosts without a login round trip.
            if savedAccount.isEmpty { savedAccount = accounts.first(where: { ComicPlatform.ofAccount($0) == platform }) ?? "" }
            account = savedAccount
            if libraries[account]?.cachedRecommendationOrder == recommendationSort { recommendations = libraries[account]?.cachedRecommendations ?? [] }
            for key in accounts {
                if let saved = SessionVault.load(key), saved.platform == ComicPlatform.ofAccount(key), let api = try? Self.client(preferences, session: saved, tagCache: tagCache(for: key)) {
                    clients[key] = api; activeAccounts[ComicPlatform.ofAccount(key)] = key
                }
            }
        }
    }
    static func client(_ preferences: Preferences, session: ServiceSession, tagCache: ComicTagCache = ComicTagCache()) throws -> any ComicAPI {
        let hosts = try Validation.hosts(session.platform == .jmcomic ? preferences.effectiveJMDomains : preferences.effectivePicaDomain)
        guard hosts.contains(session.host), session.platform == .jmcomic ? !(session.cookies["AVS"] ?? "").isEmpty : !session.token.isEmpty else {
            throw JMError.authenticationExpired
        }
        return try session.platform == .jmcomic ? JMAPI(preferences: preferences, savedSession: session, tagCache: tagCache) : PicaAPI(preferences: preferences, savedSession: session, tagCache: tagCache)
    }
    func start() {
        guard !didStart else { return }; didStart = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-fixture-v120") { loadUIFixture(); return }
        #endif
        scanDownloadDirectory()
        engine.connect(self)
        if connected { resumeLibrary(); return }
        if preferences.remember, !savedAccount.isEmpty, let password = SecureStore.password(for: savedAccount) {
            preferences.selectedPlatform = ComicPlatform.ofAccount(savedAccount)
            let username = ComicPlatform.username(savedAccount)
            Task { await login(username: username, password: password, platform: ComicPlatform.ofAccount(savedAccount), silently: true) }
        }
    }
    func becameActive() {
        if !scanningDownloads { scanDownloadDirectory() }
        engine.resumeAutomatic(); engine.pump()
    }
    func isDownloaded(_ comic: Comic) -> Bool {
        downloadedFiles.contains(DownloadCatalog.key(comic)) || jobs.contains {
            $0.comic.source == comic.source && $0.comic.id == comic.id && ($0.state == .completed || $0.output != nil)
        }
    }
    var downloadedComicKeys: Set<String> {
        downloadedFiles.union(jobs.filter { $0.state == .completed || $0.output != nil }.map { DownloadCatalog.key($0.comic) })
    }
    func scanDownloadDirectory() {
        let stamp = UUID(); scanID = stamp
        scanningDownloads = true
        scanNotice = tr("正在扫描默认目录和所选目录…")
        let bookmark = preferences.directoryBookmark
        scanTask = Task {
            defer {
                if stamp == scanID {
                    scanningDownloads = false
                    if !inMemoryCaching { refreshSubscriptionsIfNeeded() }
                }
            }
            do {
                let found = try await DownloadCatalog.scanAll(bookmark: bookmark)
                guard stamp == scanID else { return }
                downloadedFiles = found.keys
                downloadUsage = found.items
                scanNotice = String(format: tr("已识别 %ld 部已下载漫画"), found.keys.count) + (found.warning.map { tr("；") + $0 } ?? "")
            } catch { if stamp == scanID { scanNotice = tr("下载目录扫描未完成：") + Self.friendly(error); log(scanNotice) } }
        }
    }
    func resumeJob(_ id: UUID, confirmedExcluded: Bool = false) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if isAutomaticExcluded(job.comic, owner: job.owner) {
            guard confirmedExcluded else { return }
            change(id) { $0.exclusionApproved = true }
        }
        engine.resume(id, pumpAfter: false)
        background.beginUserWork(); engine.pump()
    }
    func startAll() {
        for job in jobs where belongsToQueue(job)
            && [.paused, .failed, .queued].contains(job.state)
            && !isAutomaticExcluded(job.comic, owner: job.owner) { engine.resume(job.id, pumpAfter: false) }
        background.beginUserWork(); engine.pump()
    }
    func pauseAll() {
        engine.pauseAll(ids: Set(jobs.filter(\.isInActiveBatch).map(\.id)))
    }
    func updateCacheSize() async { coverCacheBytes = await CoverCache.shared.size() }
    func clearCoverCache() async -> Bool {
        do {
            try await CoverCache.shared.clear()
            coverCacheRevision += 1; coverCacheBytes = 0
            log(tr("封面缓存已清理，下载中的图片及已生成 PDF 保留。"))
            return true
        } catch { report(error); return false }
    }
    private var sessionPasswords: [String: String] = [:]

    func renewSession(_ owner: String) async throws -> any ComicAPI {
        if let renewal = renewals[owner] { return try await renewal.value }
        guard let current = clients[owner],
              let password = sessionPasswords[owner] ?? (preferences.remember ? SecureStore.password(for: owner) : nil) else {
            throw JMError.authenticationExpired
        }
        let preferences = preferences, cache = tagCache(for: owner)
        let renewal = Task<any ComicAPI, Error> {
            let preferredHost = await current.preferredAPIHost()
            let api: any ComicAPI
            if ComicPlatform.ofAccount(owner) == .jmcomic {
                api = try JMAPI(preferences: preferences, tagCache: cache, preferredHost: preferredHost)
            } else {
                api = try PicaAPI(preferences: preferences, tagCache: cache, preferredHost: preferredHost)
            }
            try await api.login(username: ComicPlatform.username(owner), password: password)
            try Task.checkCancellation()
            if preferences.remember, let saved = await api.savedSession() { try SessionVault.save(saved, account: owner) }
            return api
        }
        renewals[owner] = renewal
        defer { renewals[owner] = nil }
        let api = try await renewal.value
        guard clients[owner] != nil else { throw CancellationError() }
        clients[owner] = api
        return api
    }
    nonisolated static func friendly(_ error: Error) -> String {
        if let error = error as? JMTransportError { return error.localizedDescription }
        if let error = error as? LibraryLoadFailure { return error.localizedDescription }
        if let error = error as? RecommendationDetailUnavailable { return error.localizedDescription }
        if let error = error as? JMError { return error.localizedDescription }
        if let error = error as? ImageHTTPError { return error.localizedDescription }
        if let error = error as? URLError { return NetworkFailure.describe(error) }
        let underlying = error as NSError
        if underlying.domain == NSCocoaErrorDomain {
            if underlying.code == CocoaError.fileWriteOutOfSpace.rawValue { return tr("设备剩余空间不足，请释放空间后继续；已下载图片已保留。") }
            if underlying.code == CocoaError.fileWriteNoPermission.rawValue { return tr("无法写入文件，请检查目录授权后重试。") }
        }
        return tr("操作未完成，请检查网络、目录授权和剩余存储空间。")
    }
    @discardableResult func persist() -> Bool {
        progressSaveTask?.cancel(); progressSaveTask = nil; progressRevision = UUID()
        guard persistenceHealthy else { alert = tr("本地记录无法读取，暂未覆盖原始文件，请先备份后处理。"); return false }
        do {
            try persistence.save(AppSnapshot(preferences: preferences, libraries: libraries, jobs: jobs,
                                           lastAccount: preferences.remember ? account : ""))
            lastPersistenceError = nil
            return true
        } catch { alert = tr("无法保存记录，请检查剩余存储空间。"); return false }
    }
    func log(_ text: String) { logs.insert(LogEntry(text: text), at: 0); if logs.count > 150 { logs.removeLast() } }
    func report(_ error: Error) { let text = Self.friendly(error); log(text); alert = text }
    func change(_ id: UUID, _ update: (inout DownloadJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = jobs[index].isInActiveBatch
        update(&jobs[index])
        let job = jobs[index]
        if job.state == .deleted {
            continuedJobIDs.remove(id)
        } else if wasActive && !job.isInActiveBatch && (job.owner != account || job.comic.source != platform) {
            continuedJobIDs.insert(id)
        }
        scheduleProgressSave()
        background.refresh()
    }
    private func scheduleProgressSave() {
        // A fixed window (not a resetting debounce) still checkpoints continuous downloads.
        guard progressSaveTask == nil else { return }
        let revision = UUID(); progressRevision = revision
        progressSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, !Task.isCancelled, self.progressRevision == revision else { return }
            self.progressSaveTask = nil
            _ = await self.saveProgress(revision: revision)
        }
    }
    @discardableResult func flushProgress() async -> Bool {
        progressSaveTask?.cancel(); progressSaveTask = nil
        let revision = UUID(); progressRevision = revision
        return await saveProgress(revision: revision)
    }
    private func saveProgress(revision: UUID) async -> Bool {
        guard persistenceHealthy else { return false }
        let snapshot = AppSnapshot(preferences: preferences, libraries: libraries, jobs: jobs,
                                   lastAccount: preferences.remember ? account : "")
        do {
            try await persistence.saveInBackground(snapshot)
            if progressRevision == revision { lastPersistenceError = nil }
            return true
        } catch {
            guard progressRevision == revision else { return false }
            let message = tr("下载进度暂未保存，请检查剩余存储空间；已下载图片缓存会保留。")
            // Download callbacks must never repeatedly present a blocking modal.
            if lastPersistenceError != message { lastPersistenceError = message; log(message) }
            return false
        }
    }
    func login(username: String, password: String, platform requestedPlatform: ComicPlatform? = nil, silently: Bool = false) async {
        let target = requestedPlatform ?? platform
        guard target == platform else { return }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else { alert = tr("请输入账号和密码。"); return }
        guard !signingIn else { return }; signingIn = true
        defer { signingIn = false }
        do {
            let key = target.accountKey(username)
            let api: any ComicAPI
            if target == .jmcomic { api = try JMAPI(preferences: preferences, tagCache: tagCache(for: key)) }
            else { api = try PicaAPI(preferences: preferences, tagCache: tagCache(for: key)) }
            try await api.login(username: username, password: password)
            generation = UUID()
            refreshTask?.cancel(); recommendationTask?.cancel(); cancelAllSearches()
            refreshing = false; recommending = false; searching = false
            favoriteFailure = nil; recommendationFailure = nil; searchFailure = nil
        favoriteFailureKind = nil; recommendationFailureKind = nil; searchFailureKind = nil
        favoriteLoad = .init(stage: "准备加载"); recommendationLoad = .init(stage: "准备加载"); searchLoad = .init(stage: "准备搜索")
            if let previous = activeAccounts[target], previous != key { sessionPasswords[previous] = nil }
            sessionPasswords[key] = password
            clients[key] = api; activeAccounts[target] = key; account = key
            recommendations = []; searchResults = []
            if libraries[key] == nil { libraries[key] = Library() }
            if preferences.remember {
                try SecureStore.save(username: key, password: password)
                if let saved = await api.savedSession() { try SessionVault.save(saved, account: key) }
                for old in SecureStore.accounts() where old != key && ComicPlatform.ofAccount(old) == target { SecureStore.remove(old) }
            }
            else { SecureStore.remove(key); SessionVault.remove(key) }
            accounts = SecureStore.accounts()
            persist(); log(String(format: tr("已登录 %@：%@"), target.label, username))
            engine.pump()
            if !inMemoryCaching { refreshSubscriptionsIfNeeded() }
            if silently { resumeLibrary() }
            else { refreshFavorites(silently: false); loadRecommendations(silently: true) }
        } catch { if silently { log(Self.friendly(error)) } else { report(error) } }
    }
    func switchPlatform(_ value: ComicPlatform) {
        guard !signingIn, value != platform else { return }
        generation = UUID()
        refreshTask?.cancel(); recommendationTask?.cancel(); cancelAllSearches()
        refreshing = false; recommending = false; searching = false
        favoriteFailure = nil; recommendationFailure = nil; searchFailure = nil
        favoriteFailureKind = nil; recommendationFailureKind = nil; searchFailureKind = nil
        favoriteLoad = .init(stage: "准备加载"); recommendationLoad = .init(stage: "准备加载"); searchLoad = .init(stage: "准备搜索")
        recommendations = []; searchResults = []
        preferences.selectedPlatform = value
        account = activeAccounts[value] ?? ""
        persist()
        if connected { resumeLibrary(); return }
        if preferences.remember, let key = accounts.first(where: { ComicPlatform.ofAccount($0) == value }),
           let password = SecureStore.password(for: key) {
            Task { await login(username: ComicPlatform.username(key), password: password, platform: value) }
        }
    }
    func logout() {
        generation = UUID()
        refreshTask?.cancel(); recommendationTask?.cancel(); cancelAllSearches()
        for job in jobs where job.owner == account && [.queued, .preparing, .downloading, .exporting].contains(job.state) { engine.pause(job.id) }
        renewals[account]?.cancel(); renewals[account] = nil; SessionVault.remove(account)
        sessionPasswords[account] = nil
        clients[account] = nil; activeAccounts[platform] = nil; account = ""; recommendations = []; searchResults = []
        refreshing = false; recommending = false; searching = false
        favoriteFailure = nil; recommendationFailure = nil; searchFailure = nil
        favoriteFailureKind = nil; recommendationFailureKind = nil; searchFailureKind = nil
        favoriteLoad = .init(stage: "准备加载"); recommendationLoad = .init(stage: "准备加载"); searchLoad = .init(stage: "准备搜索")
        persist()
    }
    // Keep a useful snapshot across launches, including a successfully empty library.
    // Pull-to-refresh still always fetches; automatic refresh is limited to once per six hours.
    func resumeLibrary(now: Date = Date()) {
        guard connected else { return }
        var cached = libraries[account] ?? Library()
        if cached.favoritesLoadedAt == nil, !cached.favorites.isEmpty { cached.favoritesLoadedAt = now }
        if cached.recommendationsLoadedAt == nil, cached.cachedRecommendations != nil { cached.recommendationsLoadedAt = now }
        libraries[account] = cached
        persist()
        let freshFavorites = cached.favoritesLoadedAt.map { now.timeIntervalSince($0) < 6 * 3600 } ?? false
        guard freshFavorites else {
            refreshFavorites(silently: true); loadRecommendations(silently: true); return
        }
        favoriteLoad = .init(stage: "收藏加载完成，共 %ld 部", fraction: 1, resultCount: cached.favorites.count)
        let freshRecommendations = cached.recommendationsLoadedAt.map { now.timeIntervalSince($0) < 6 * 3600 } ?? false
        if freshRecommendations, cached.cachedRecommendationOrder == recommendationSort,
           let comics = cached.cachedRecommendations {
            recommendations = visibleRecommendations(comics)
            recommendationLoad = .init(stage: "推荐加载完成，共 %ld 部", fraction: 1, resultCount: recommendations.count)
        } else { loadRecommendations(silently: true) }
    }

    func refreshFavorites(silently: Bool = false) {
        guard !refreshing, let api = clients[account] else { if !connected { alert = tr("请先在账号设置中登录。") }; return }
        // Invalidate a ranking already using old favorites. Its replacement waits
        // for this refresh, and reads the possibly renewed client afterwards.
        recommendationTask?.cancel(); recommendationID = UUID(); recommending = false
        refreshing = true; favoriteFailure = nil; favoriteFailureKind = nil; favoriteLoad = .init(stage: "读取收藏分页")
        let owner = account, stamp = generation
        refreshTask = Task {
            defer { if stamp == generation { refreshing = false } }
            do {
                let comics: [Comic]
                let progress: LibraryProgressHandler = { [weak self] update in
                    await self?.updateFavoriteProgress(update, stamp: stamp)
                }
                do { comics = try await LibraryLoadDeadline.run(seconds: 180) { try await api.favorites(progress: progress) } }
                catch JMError.authenticationExpired {
                    let renewed = try await renewSession(owner)
                    comics = try await LibraryLoadDeadline.run(seconds: 180) { try await renewed.favorites(progress: progress) }
                }
                try Task.checkCancellation()
                guard stamp == generation else { return }
                libraries[owner, default: Library()].favorites = comics
                libraries[owner]?.favoritesLoadedAt = Date()
                favoriteLoad = .init(stage: "收藏加载完成，共 %ld 部", fraction: 1, resultCount: comics.count)
                persist()
                if !recommending { loadRecommendations(silently: true) }
                if preferences.autoDownload {
                    await scanTask?.value
                    guard stamp == generation else { return }
                    enqueue(comics, automatic: true, userInitiated: !silently)
                }
            } catch is CancellationError { } catch { if stamp == generation {
                favoriteFailure = Self.friendly(error)
                favoriteFailureKind = .classify(error)
                if !silently { alert = favoriteFailure }
            } }
        }
    }
    func setRecommendationSort(_ sort: RecommendationSort) {
        guard sort != recommendationSort else { return }
        preferences.recommendationOrder = sort; persist()
        recommendations = []; loadRecommendations()
    }
    func loadRecommendations(silently: Bool = false) {
        guard connected else { recommendationFailure = tr("请先登录。"); recommendationFailureKind = .load; return }
        pendingDislikedComics = []
        recommendations.removeAll { isAutomaticExcluded($0) }
        if !refreshing, favoriteFailure != nil { refreshFavorites(silently: silently); return }
        if recommendations.isEmpty, libraries[account]?.cachedRecommendationOrder == recommendationSort {
            recommendations = libraries[account]?.cachedRecommendations ?? []
        }
        recommendationTask?.cancel()
        let requestID = UUID(); recommendationID = requestID
        let order = recommendationSort
        let preferredTags: [String] = []
        let blacklist = tagBlacklist
        recommendationStartedAt = Date()
        recommending = true; recommendationFailure = nil; recommendationFailureKind = nil
        recommendationLoad = .init(stage: refreshing ? "等待收藏刷新" : "准备推荐")
        lastRecommendationProgress = .distantPast
        let stamp = generation, owner = account
        let pendingRefresh = refreshTask
        recommendationTask = Task {
            defer { if stamp == generation && requestID == recommendationID { recommending = false } }
            do {
                await pendingRefresh?.value
                try Task.checkCancellation()
                guard stamp == generation && requestID == recommendationID else { return }
                if let favoriteFailure { throw LibraryLoadFailure(kind: favoriteFailureKind ?? .load, message: favoriteFailure) }
                guard let api = clients[owner] else { throw JMError.authenticationExpired }
                let seed = favorites.filter { !isAutomaticExcluded($0) }
                let comics: [Comic]
                let progress: LibraryProgressHandler = { [weak self] update in
                    await self?.updateRecommendationProgress(update, stamp: stamp, requestID: requestID)
                }
                let results: LibraryResultsHandler = { [weak self] items in
                    await self?.showRecommendationResults(items, stamp: stamp, requestID: requestID)
                }
                do { comics = try await LibraryLoadDeadline.run(seconds: 180) {
                    try await api.recommendations(from: seed, sort: order, preferredTags: preferredTags, blacklist: blacklist, progress: progress, results: results)
                } }
                catch JMError.authenticationExpired {
                    let renewed = try await renewSession(owner)
                    comics = try await LibraryLoadDeadline.run(seconds: 180) {
                        try await renewed.recommendations(from: seed, sort: order, preferredTags: preferredTags, blacklist: blacklist, progress: progress, results: results)
                    }
                }
                try Task.checkCancellation()
                if comics.isEmpty && !seed.isEmpty { throw LibraryLoadFailure(kind: .load, message: tr("暂未加载出符合收藏标签的推荐漫画。")) }
                if stamp == generation && requestID == recommendationID {
                    let visible = visibleRecommendations(comics)
                    recommendationLoad = .init(stage: "推荐加载完成，共 %ld 部", fraction: 1, resultCount: visible.count)
                    recommendations = visible; libraries[owner]?.cachedRecommendations = comics; libraries[owner]?.cachedRecommendationOrder = order; libraries[owner]?.recommendationsLoadedAt = Date(); persist()
                }
            } catch is CancellationError { } catch { if stamp == generation && requestID == recommendationID {
                recommendationFailure = recommendationLoad.stage + "：" + Self.friendly(error)
                recommendationFailureKind = .classify(error)
            } }
        }
    }
    func searchState(_ scope: ComicSearchScope = .general) -> ComicSearchState { searches[scope] ?? ComicSearchState() }
    func search(_ value: String, page: Int = 1, scope: ComicSearchScope = .general) {
        let query = ComicSearchQuery(value)
        let previous = searchState(scope)
        // A failed page is retried rather than silently skipped; another query cannot append here.
        guard page == 1 || (previous.query == query && page == previous.page + 1) else { return }
        searchTasks[scope]?.cancel()
        let requestID = UUID(); searchIDs[scope] = requestID
        var state = previous.query == query ? previous : ComicSearchState()
        state.query = query; state.searching = true; state.startedAt = Date(); state.failure = nil; state.failureKind = nil
        state.load = .init(stage: "正在搜索")
        searches[scope] = state
        guard let api = clients[account] else {
            searches[scope]?.searching = false; searches[scope]?.failure = tr("请先登录。"); searches[scope]?.failureKind = .load
            return
        }
        let stamp = generation, owner = account
        searchTasks[scope] = Task {
            defer { if stamp == generation && requestID == searchIDs[scope] {
                searches[scope]?.searching = false; searchTasks[scope] = nil
            } }
            do {
                let batch: ComicSearchBatch
                let cacheRevision = await ComicSearchCache.shared.revision
                if scope == .recommendations, page == 1,
                   let cached = await ComicSearchCache.shared.load(owner: owner, query: query) {
                    try Task.checkCancellation()
                    guard stamp == generation && requestID == searchIDs[scope] else { return }
                    var restored = ComicSearchState()
                    restored.query = query; restored.results = cached.comics; restored.page = cached.page
                    restored.hasMore = cached.hasMore; restored.consecutiveEmptyBatches = cached.emptyBatches
                    restored.load = .init(stage: "搜索完成，共 %ld 部", fraction: 1, resultCount: cached.comics.count)
                    searches[scope] = restored
                    return
                }
                do { batch = try await LibraryLoadDeadline.run(seconds: 60) { try await api.searchBatch(query, page: page) } }
                catch JMError.authenticationExpired {
                    let renewed = try await renewSession(owner)
                    batch = try await LibraryLoadDeadline.run(seconds: 60) { try await renewed.searchBatch(query, page: page) }
                }
                try Task.checkCancellation()
                guard stamp == generation && requestID == searchIDs[scope] else { return }
                var current = searchState(scope)
                var seen = Set((page == 1 ? [] : current.results).map(DownloadCatalog.key))
                let unique = batch.comics.filter { seen.insert(DownloadCatalog.key($0)).inserted }
                current.results = page == 1 ? unique : current.results + unique
                current.page = page
                current.hasMore = batch.hasMore
                current.consecutiveEmptyBatches = unique.isEmpty ? (page == 1 ? 1 : current.consecutiveEmptyBatches + 1) : 0
                current.load = .init(stage: "搜索完成，共 %ld 部", fraction: 1, resultCount: current.results.count)
                searches[scope] = current
                if scope == .recommendations {
                    let record = ComicSearchCache.Record(label: value.trimmingCharacters(in: .whitespacesAndNewlines),
                        comics: current.results, page: current.page, hasMore: current.hasMore, emptyBatches: current.consecutiveEmptyBatches)
                    try? await ComicSearchCache.shared.save(owner: owner, query: query, record: record, expectedRevision: cacheRevision)
                }
            } catch is CancellationError { } catch { if stamp == generation && requestID == searchIDs[scope] {
                searches[scope]?.failure = Self.friendly(error); searches[scope]?.failureKind = .classify(error)
            } }
        }
    }
    func cancelSearch(scope: ComicSearchScope = .general) {
        searchIDs[scope] = UUID(); searchTasks[scope]?.cancel(); searchTasks[scope] = nil
        searches[scope] = nil
    }
    private func cancelAllSearches() {
        for task in searchTasks.values { task.cancel() }
        searchTasks = [:]; searchIDs = [:]; searches = [:]
    }
    private func updateFavoriteProgress(_ update: LibraryLoadProgress, stamp: UUID) {
        guard stamp == generation && refreshing else { return }
        favoriteLoad = update
    }
    private func updateRecommendationProgress(_ update: LibraryLoadProgress, stamp: UUID, requestID: UUID) {
        guard stamp == generation && requestID == recommendationID && recommending else { return }
        if update.stage != recommendationLoad.stage || update.completed == update.total || Date().timeIntervalSince(lastRecommendationProgress) >= 0.15 {
            recommendationLoad = update; lastRecommendationProgress = Date()
        }
    }
    private func showRecommendationResults(_ comics: [Comic], stamp: UUID, requestID: UUID) {
        guard stamp == generation && requestID == recommendationID && recommending else { return }
        recommendations = visibleRecommendations(comics)
    }
    func enqueue(_ comics: [Comic], automatic: Bool = false, userInitiated: Bool = true, confirmedExcluded: Bool = false, forAccount owner: String? = nil) {
        let owner = owner ?? account
        guard clients[owner] != nil else { alert = tr("请先登录。"); return }
        guard !scanningDownloads else { if !automatic { log(tr("正在扫描下载目录，请稍后再开始下载。")) }; return }
        var added = 0
        for comic in comics where comic.source == ComicPlatform.ofAccount(owner) {
            if isDownloaded(comic) { continue }
            let excluded = isAutomaticExcluded(comic, owner: owner)
            if excluded && (automatic || !confirmedExcluded) { continue }
            if let existing = jobs.first(where: { $0.owner == owner && $0.comic.id == comic.id }) {
                if !automatic && [.failed, .paused, .deleted].contains(existing.state) {
                    if excluded { change(existing.id) { $0.exclusionApproved = true } }
                    engine.resume(existing.id, pumpAfter: false)
                }
                continue
            }
            jobs.append(DownloadJob(owner: owner, comic: comic, exclusionApproved: excluded ? true : nil)); added += 1
        }
        persist(); if added > 0 { log(String(format: tr("已加入 %ld 个下载任务"), added)) }
        if userInitiated { background.beginUserWork() }
        engine.pump()
    }
    func exclude(_ comics: [Comic], disliked: Bool = false, forAccount owner: String? = nil) {
        let account = owner ?? self.account
        guard !account.isEmpty else { return }
        var list = libraries[account]?.excluded ?? []
        for comic in comics {
            if !list.contains(where: { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }) { list.append(comic) }
        }
        libraries[account, default: Library()].excluded = list
        let keys = Set(comics.map(DownloadCatalog.key))
        if disliked {
            let dislikedKeys = (libraries[account]?.dislikedComicKeys ?? []).union(keys)
            libraries[account]?.dislikedComicKeys = dislikedKeys
            for comic in comics where !isPendingDislike(comic) { pendingDislikedComics.append(comic) }
        }
        for job in jobs where job.owner == account && keys.contains(DownloadCatalog.key(job.comic)) {
            change(job.id) { $0.exclusionApproved = nil }
            if job.state.isRunning { engine.pause(job.id, pumpAfter: false) }
        }
        if !disliked { recommendations.removeAll { keys.contains(DownloadCatalog.key($0)) } }
        persist(); engine.pump(); log(tr("已拉入黑名单"))
    }
    func restoreAutomatic(_ comic: Comic) {
        libraries[account]?.excluded.removeAll { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }
        libraries[account]?.dislikedComicKeys?.remove(DownloadCatalog.key(comic))
        pendingDislikedComics.removeAll { DownloadCatalog.key($0) == DownloadCatalog.key(comic) }
        persist()
    }
    func restoreCachedRecommendationsAfterBlacklistChange() {
        recommendations = visibleRecommendations(libraries[account]?.cachedRecommendations ?? recommendations)
    }
    func removeRestrictions(_ comic: Comic) {
        showFavorite(comic); restoreAutomatic(comic)
    }
    func deleteJobs(comicIDs: Set<String>) {
        deleteTasks(ids: Set(jobs.filter { $0.owner == account && $0.comic.source == platform && comicIDs.contains($0.comic.id) }.map(\.id)))
    }
    func deleteTasks(ids: Set<UUID>) {
        var failures = 0
        for job in jobs where belongsToQueue(job) && ids.contains(job.id) {
            engine.pause(job.id, state: .deleted, pumpAfter: false)
            do {
                let cache = DiskStore.cache(job.id)
                if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
                change(job.id) { $0.pages = []; $0.finished = []; $0.renderedPages = nil; $0.skippedPages = nil; $0.message = "" }
            } catch { failures += 1; report(error) }
        }
        engine.pump()
        log(failures == 0 ? tr("已删除任务及下载缓存，已保存的 PDF 保留") : tr("任务已删除，部分下载缓存清理失败，请重试"))
    }
    @discardableResult func savePreferences(_ candidate: Preferences) -> Bool {
        do {
            var value = candidate
            value.domains = try Validation.hosts(candidate.effectiveJMDomains).joined(separator: ",")
            value.imageDomain = try Validation.hosts(candidate.effectiveImageDomain).joined(separator: ",")
            value.picaDomain = try Validation.hosts(candidate.effectivePicaDomain).joined(separator: ",")
            value.proxyHost = value.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines)
            try NetworkConfiguration.apply(value, to: URLSessionConfiguration.ephemeral)
            let networkChanged = preferences.effectiveJMDomains != value.effectiveJMDomains
                || preferences.effectiveImageDomain != value.effectiveImageDomain || preferences.effectivePicaDomain != value.effectivePicaDomain
                || preferences.proxyHost != value.proxyHost || preferences.proxyPort != value.proxyPort
            guard persistenceHealthy else { throw JMError.message(tr("本地记录无法读取，设置尚未保存。请先备份原始记录。")) }
            // Commit to disk before reporting success or modifying the live settings.
            do {
                progressSaveTask?.cancel(); progressSaveTask = nil; progressRevision = UUID()
                try persistence.save(AppSnapshot(preferences: value, libraries: libraries, jobs: jobs,
                                               lastAccount: value.remember ? account : ""))
            } catch { throw JMError.message(tr("设置未保存：无法写入设备存储，请检查剩余空间后重试。")) }
            let directoryChanged = preferences.directoryBookmark != value.directoryBookmark
            preferences = value
            if directoryChanged { scanDownloadDirectory() }
            if !value.remember {
                renewals.values.forEach { $0.cancel() }; renewals.removeAll()
                for name in SecureStore.accounts() { SecureStore.remove(name); SessionVault.remove(name) }; accounts = []
            }
            alert = nil
            if networkChanged { log(tr("线路设置已保存；请重新登录。后台图片代理将在下次启动时更新。")) }
            return true
        } catch { report(error); return false }
    }
}

