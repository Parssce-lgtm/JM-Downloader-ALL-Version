import SwiftUI

struct ComicAuthorView: View {
    let store: AppStore
    let comic: Comic?
    @Environment(\.dismiss) private var dismiss
    @State private var authors: [String] = []
    @State private var selectedAuthor = ""
    @State private var works: [Comic] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var loading = false
    @State private var failure: String?
    @State private var attempt = 0
    @State private var loadedAuthor = ""
    @State private var workDetails: Comic?
    @State private var workAuthor: Comic?

    private struct Request: Equatable {
        let author: String
        let attempt: Int
    }

    var body: some View {
        NavigationStack {
            List {
                if authors.count > 1 {
                    Picker("作者", selection: $selectedAuthor) {
                        ForEach(authors, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !selectedAuthor.isEmpty {
                    Section("漫画作品") {
                        ForEach(works) { work in
                            Button { workDetails = work } label: {
                                HStack(spacing: 12) {
                                    CoverView(comic: work, preferences: store.preferences)
                                        .frame(width: 40, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(work.title).lineLimit(2)
                                        Text(work.reference).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .contextMenu {
                                AppButton("详细信息", systemImage: "info.circle") { workDetails = work }
                                AppButton("查看作者信息", systemImage: "person.crop.circle") { workAuthor = work }
                            }
                        }
                        if !loading && failure == nil && works.isEmpty && !hasMore {
                            Text("暂无漫画作品").foregroundStyle(.secondary)
                        }
                    }
                }
                if loading {
                    ProgressView("正在加载…")
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    if comic != nil { Button("重试") { attempt += 1 } }
                } else if hasMore {
                    Button("加载更多") { attempt += 1 }
                } else if authors.isEmpty {
                    Text("平台未提供作者信息").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(selectedAuthor.isEmpty ? "作者信息" : selectedAuthor)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task(id: Request(author: selectedAuthor, attempt: attempt)) { await load() }
            .sheet(item: $workDetails) { CoverPreview(comic: $0, preferences: store.preferences) }
            .sheet(item: $workAuthor) { ComicAuthorView(store: store, comic: $0) }
        }
        .tint(.primary)
        .preferredColorScheme(store.preferences.colorScheme)
    }

    @MainActor private func load() async {
        let author = selectedAuthor
        if loadedAuthor != author {
            loadedAuthor = author
            works = []
            page = 0
            hasMore = false
        }
        loading = true
        failure = nil
        defer { if !Task.isCancelled { loading = false } }
        guard let comic else {
            failure = "这个 PDF 没有关联的平台漫画。"
            return
        }
        let owner = ComicPlatform.ofAccount(store.account) == comic.source && store.clients[store.account] != nil
            ? store.account
            : store.clients.keys.sorted().first { ComicPlatform.ofAccount($0) == comic.source }
        guard let owner, let api = store.clients[owner] else {
            failure = "请先登录 \(comic.source.label)。"
            return
        }
        do {
            if author.isEmpty {
                let names = try await withSession(api, owner: owner) { try await $0.authors(for: comic) }
                try Task.checkCancellation()
                var seen = Set<String>()
                authors = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && seen.insert($0).inserted }
                selectedAuthor = authors.first ?? ""
            } else {
                let next = page + 1
                let result = try await withSession(api, owner: owner) { try await $0.works(by: author, page: next) }
                try Task.checkCancellation()
                guard selectedAuthor == author else { return }
                var seen = Set(works.map(\.id))
                let added = result.comics.filter { seen.insert($0.id).inserted }
                works += added
                page = next
                hasMore = result.hasMore
            }
        } catch {
            if !Task.isCancelled && selectedAuthor == author { failure = AppStore.friendly(error) }
        }
    }

    @MainActor private func withSession<Value: Sendable>(
        _ api: any ComicAPI, owner: String, operation: (any ComicAPI) async throws -> Value
    ) async throws -> Value {
        do { return try await operation(api) }
        catch JMError.authenticationExpired {
            try Task.checkCancellation()
            let renewed = try await store.renewSession(owner)
            return try await operation(renewed)
        }
    }
}
