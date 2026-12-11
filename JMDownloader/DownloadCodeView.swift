import SwiftUI

struct DownloadCodeShareView: View {
    let share: ComicDownloadCode.Share
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(String(format: tr("%ld 部漫画"), share.count), systemImage: "books.vertical")
                    Text(tr("在另一台设备开启下载码分享，然后前往下载任务 → 更多 → 粘贴下载码即可下载。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(tr("下载码")) {
                    Text(share.code).font(.system(.caption, design: .monospaced))
                        .lineLimit(6).truncationMode(.middle)
                    Button {
                        UIPasteboard.general.string = share.code
                        copied = true
                    } label: { Label(copied ? tr("已复制下载码") : tr("复制下载码"), systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .accessibilityIdentifier("copyDownloadCode")
                    ShareLink(item: share.code) { Label(tr("分享下载码"), systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("sendDownloadCode")
                }
            }
            .navigationTitle(tr("分享下载码")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }.tint(.primary)
    }
}

struct DownloadCodeImportView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failure: String?
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 160)
                        .accessibilityLabel(tr("下载码"))
                        .accessibilityIdentifier("downloadCodeInput")
                    PasteButton(payloadType: String.self) { values in
                        text = values.joined(separator: "\n")
                        failure = nil
                    }.tint(.primary)
                } header: { Text(tr("粘贴完整下载码")) } footer: {
                    Text(tr("导入后自动加入下载队列，已下载和黑名单漫画会跳过。"))
                }
                if let failure { Section { Text(tr(failure)).foregroundStyle(.secondary) } }
                Section {
                    Button(tr("开始下载")) {
                        do { result = try store.importDownloadCode(text); failure = nil }
                        catch { failure = error.localizedDescription }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.scanningDownloads || store.preferences.downloadCodeEnabled != true)
                    .accessibilityIdentifier("downloadFromCode")
                    if store.scanningDownloads { Text(tr("正在读取下载目录，请稍后…")).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(tr("粘贴下载码")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { dismiss() } } }
            .alert(tr("下载码已导入"), isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil; dismiss() } })) {
                Button(tr("好")) { result = nil; dismiss() }
            } message: { Text(tr(result ?? "")) }
        }
        .tint(.primary)
        .preferredColorScheme(store.preferences.colorScheme)
    }
}
