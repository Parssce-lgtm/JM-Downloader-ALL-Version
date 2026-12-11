import SwiftUI

struct BlacklistComicsSection: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var library: LocalPDFLibraryState
    @State private var expanded = false
    @State private var failure: String?
    init(store: AppStore) { self.store = store; library = store.pdfLibrary }

    var body: some View {
        let entries = store.blacklistEntries
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                LazyVStack(spacing: 10) {
                    if entries.isEmpty {
                        Text(tr("暂无漫画")).font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            cover(entry).frame(width: 48, height: 68)
                                .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(entry.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(entry.reference).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Button(tr("移出黑名单")) {
                                do { try store.removeFromBlacklist(entry) } catch { failure = error.localizedDescription }
                            }.font(.caption).buttonStyle(.borderless).fixedSize(horizontal: true, vertical: false)
                                .accessibilityIdentifier("removeBlacklist-" + entry.id)
                        }.padding(12).frame(minHeight: 92).modifier(ComicCardStyle())
                            .accessibilityElement(children: .contain).accessibilityIdentifier("blacklistCard-" + entry.id)
                    }
                }
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "nosign").symbolRenderingMode(.monochrome).frame(width: 24)
                    Text(tr("漫画黑名单"))
                    Spacer()
                    Text("\(entries.count)").foregroundStyle(.secondary).monospacedDigit()
                }.accessibilityIdentifier("blacklistToggle")
            }
            .disclosureGroupStyle(CenteredBlacklistDisclosureStyle())
            .transaction { $0.animation = nil }
            .listRowInsets(EdgeInsets())
            .accessibilityIdentifier("blacklistDisclosure")
        } footer: { Text(tr("名单包含原来的排除、隐藏和不喜欢记录。移出后解除漫画限制，已删除的 PDF 不会恢复。")) }
        .alert(tr("操作未完成"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(tr("好"), role: .cancel) { failure = nil }
        } message: { Text(tr(failure ?? "")) }
    }

    @ViewBuilder private func cover(_ entry: ComicBlacklistEntry) -> some View {
        if let data = entry.cover, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit() }
        else if let comic = entry.comic { CoverView(comic: comic, preferences: store.preferences) }
        else { Image(systemName: "book.closed").foregroundStyle(.secondary) }
    }
}

// A single Form row avoids the system outline indentation and hanging Label icon.
// Header, separator and cards share the same symmetric inset.
private struct CenteredBlacklistDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 12) {
                    configuration.label
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .default, value: configuration.isExpanded)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(minHeight: 48).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? tr("已展开") : tr("已收起"))
            if configuration.isExpanded {
                Divider().padding(.horizontal, 24)
                configuration.content
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24).padding(.vertical, 16)

            }
        }
    }
}
