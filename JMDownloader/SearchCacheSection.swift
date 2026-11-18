import SwiftUI

struct SearchCacheSection: View {
    @State private var entries: [ComicSearchCache.Entry] = []
    @State private var selected: ComicSearchCache.Entry?
    @State private var deleting = false
    @State private var failure: String?

    var body: some View {
        Section("漫画搜索缓存") {
            if entries.isEmpty { Text("暂无缓存").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                Button { selected = entry } label: {
                    HStack {
                        Text(entry.label).lineLimit(2).foregroundStyle(.primary)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }.disabled(deleting)
                    .accessibilityLabel(entry.label)
                    .accessibilityValue(ByteCountFormatter.string(fromByteCount: entry.bytes, countStyle: .file))
            }
        }
        .task { entries = await ComicSearchCache.shared.entries() }
        .confirmationDialog("删除此缓存？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible) {
            if let selected {
                Button("删除", role: .destructive) {
                    deleting = true
                    Task {
                        do { try await ComicSearchCache.shared.remove(selected.id) }
                        catch { failure = error.localizedDescription }
                        entries = await ComicSearchCache.shared.entries()
                        deleting = false
                    }
                }
            }
            Button("取消", role: .cancel) { selected = nil }
        }
        .alert("清理失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
    }
}
