import SwiftUI

struct ComicAuthorView: View {
    let store: AppStore
    let comic: Comic?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var authors: [String] = []
    @State private var selectedAuthor = ""
    @State private var works: [Comic] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @State private var onlineComic: Comic?
    @State private var excludedDownload: Comic?
    @State private var requestID = UUID()

    var body: some View {
        GeometryReader { geometry in
            let layout = AppLayout(width: geometry.size.width, height: geometry.size.height)
            let thumbnails = store.preferences.thumbnailPreviewEnabled == true
            ScrollView {
                LazyVStack(spacing: 9) {
                    if authors.count > 1 {
                        Picker("作者", selection: $selectedAuthor) {
                            ForEach(authors, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if works.isEmpty { status }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: thumbnails ? 3 : 1), spacing: 9) {
                        ForEach(works) { work in
                            authorCard(work, thumbnails: thumbnails, width: layout.thumbnailCardWidth)
                        }
                    }
                    if !works.isEmpty && hasMore && failure == nil {
                        Color.clear.frame(height: 1)
                            .accessibilityHidden(true)
                            .task(id: page) {
                                await loadWorks(by: selectedAuthor, replacing: false)
                            }
                    }
                }
                .padding(.horizontal, layout.sideInset)
                .padding(.vertical, 8)
                .frame(maxWidth: layout.contentWidth)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .refreshable {
                guard !loading else { return }
                if selectedAuthor.isEmpty { await loadAuthors() }
                else { await loadWorks(by: selectedAuthor, replacing: failure == nil) }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard layoutDirection == .leftToRight,
                              value.startLocation.x >= geometry.size.width - 32,
                              value.translation.width < -75,
                              abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                        dismiss()
                    }
            )
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(selectedAuthor.isEmpty ? "作者信息" : selectedAuthor)
        .navigationBarTitleDisplayMode(.inline)
        .tint(.primary)
        .task(id: retry) {
            if selectedAuthor.isEmpty { await loadAuthors() }
            else { await loadWorks(by: selectedAuthor, replacing: false) }
        }
        .task(id: selectedAuthor) {
            guard !selectedAuthor.isEmpty else { return }
            await loadWorks(by: selectedAuthor, replacing: true)
        }
        .sheet(item: $onlineComic) { OnlineComicReader(store: store, comic: $0) }
        .alert("是否下载该漫画？", isPresented: Binding(
            get: { excludedDownload != nil }, set: { if !$0 { excludedDownload = nil } }
        ), presenting: excludedDownload) { work in
            Button("确认") { download(work, confirmed: true) }
        } message: { _ in
            Text("该漫画已被排除")
        }
    }

    private var status: some View {
        LibraryStatusMessage(
            state: loading ? .loading : (failure == nil ? .empty : .failed),
            title: loading ? "正在加载" : (failure == nil ? "暂无漫画作品" : "加载失败"),
            identifier: "authorLibraryStatus"
        ) {
            if !loading, let failure {
                Text(failure)
                if comic != nil { Button("重试") { retry += 1 } }
            } else if !loading && authors.isEmpty {
                Text("平台未提供作者信息")
            }
        }
    }

    private func authorCard(_ work: Comic, thumbnails: Bool, width: CGFloat) -> some View {
        Group {
            if thumbnails {
                ComicThumbnailFace(cardWidth: width) {
                    CoverView(comic: work, preferences: store.preferences)
                }
            } else {
                HStack(spacing: 10) {
                    CoverView(comic: work, preferences: store.preferences)
                        .frame(width: 48, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(work.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(work.reference).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(minHeight: 92)
                .modifier(ComicCardStyle())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(work.title)
        .contentShape(Rectangle())
        .contextMenu {
            AppButton("下载", systemImage: "arrow.down") { download(work) }
                .disabled(store.isDownloaded(work) || store.scanningDownloads)
            AppButton("在线预览", systemImage: "book") { onlineComic = work }
        }
    }

    private func download(_ work: Comic, confirmed: Bool = false) {
        guard let owner = store.accountForComics(on: work.source) else {
            store.alert = "请先登录 \(work.source.label)。"
            return
        }
        if !confirmed && store.isAutomaticExcluded(work, owner: owner) {
            excludedDownload = work
        } else {
            store.enqueue([work], confirmedExcluded: confirmed, forAccount: owner)
        }
    }

    @MainActor private func loadAuthors() async {
        loading = true
        failure = nil
        defer { if !Task.isCancelled && selectedAuthor.isEmpty { loading = false } }
        guard let comic else {
            failure = "这个 PDF 没有关联的平台漫画。"
            return
        }
        do {
            let names = try await withSession { try await $0.authors(for: comic) }
            try Task.checkCancellation()
            var seen = Set<String>()
            authors = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            selectedAuthor = authors.first ?? ""
        } catch {
            if !Task.isCancelled { failure = AppStore.friendly(error) }
        }
    }

    @MainActor private func loadWorks(by author: String, replacing: Bool) async {
        guard !author.isEmpty, selectedAuthor == author, replacing || !loading else { return }
        let request = UUID()
        requestID = request
        if replacing {
            works = []
            page = 0
            hasMore = false
        }
        loading = true
        failure = nil
        defer { if request == requestID { loading = false } }
        do {
            var next = page + 1
            var seen = Set(works.map(\.id))
            while true {
                try Task.checkCancellation()
                let result = try await withSession { try await $0.works(by: author, page: next) }
                try Task.checkCancellation()
                guard request == requestID, selectedAuthor == author else { return }
                let added = result.comics.filter { seen.insert($0.id).inserted }
                works += added
                page = next
                hasMore = result.hasMore
                if !added.isEmpty || !hasMore { break }
                next += 1
            }
        } catch {
            if !Task.isCancelled && request == requestID && selectedAuthor == author {
                failure = AppStore.friendly(error)
            }
        }
    }

    @MainActor private func withSession<Value: Sendable>(
        _ operation: (any ComicAPI) async throws -> Value
    ) async throws -> Value {
        guard let source = comic?.source, let owner = store.accountForComics(on: source),
              let api = store.clients[owner] else {
            throw JMError.message("请先登录 \(comic?.source.label ?? "漫画平台")。")
        }
        do { return try await operation(api) }
        catch JMError.authenticationExpired {
            try Task.checkCancellation()
            let renewed = try await store.renewSession(owner)
            return try await operation(renewed)
        }
    }
}
