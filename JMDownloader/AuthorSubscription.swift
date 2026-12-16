import SwiftUI
import UserNotifications

struct AuthorSubscription: Codable, Equatable, Sendable {
    var autoDownload = false
    var seen: Set<String> = []
    var unread: Set<String> = []
    var checked: Date?

    mutating func ingest(_ works: [Comic], now: Date = .now) -> [Comic] {
        defer { checked = now }
        var added = [Comic]()
        for work in works where seen.insert(work.id).inserted {
            if checked != nil {
                added.append(work)
                unread.insert(work.id)
            }
        }
        return added
    }
}

extension AppStore {
    func setSubscription(_ rule: AuthorSubscription?, owner: String, author: String) {
        let old = libraries[owner]?.subscriptions
        var rules = old ?? [:]
        rules[author] = rule
        libraries[owner, default: Library()].subscriptions = rules
        if !persist() { libraries[owner]?.subscriptions = old }
    }

    func refreshSubscriptionsIfNeeded() {
        guard !scanningDownloads else { return }
        for owner in clients.keys where libraries[owner]?.subscriptions?.isEmpty == false {
            Task { await checkSubscriptions(owner: owner) }
        }
    }

    func checkSubscriptions(owner: String, only author: String? = nil) async {
        guard let api = clients[owner], !scanningDownloads, checkingSubscriptions.insert(owner).inserted else { return }
        defer { checkingSubscriptions.remove(owner) }
        for name in libraries[owner]?.savedAuthors ?? [] {
            guard !Task.isCancelled, clients[owner] != nil else { return }
            guard let original = libraries[owner]?.subscriptions?[name] else { continue }
            if let author { guard author == name else { continue } }
            else if let last = original.checked, Date().timeIntervalSince(last) < 3600 { continue }
            do {
                var works = [Comic]()
                for page in 1...5 {
                    let batch = try await api.works(by: name, page: page)
                    try Task.checkCancellation()
                    works += batch.comics.map { value in
                        var work = value
                        work.platform = ComicPlatform.ofAccount(owner)
                        return work
                    }
                    if original.checked == nil || !batch.hasMore || batch.comics.isEmpty ||
                        batch.comics.contains(where: { original.seen.contains($0.id) }) { break }
                }
                guard clients[owner] != nil, !scanningDownloads,
                      libraries[owner]?.subscriptions?[name] == original else { continue }
                var rule = original
                let visible = works.filter { !isBlocked($0) && !isAutomaticExcluded($0, owner: owner) }
                let added = rule.ingest(visible)
                // Previously filtered releases should not become “new” when a block is removed.
                rule.seen.formUnion(works.map(\.id))
                setSubscription(rule, owner: owner, author: name)
                guard !added.isEmpty else { continue }
                if rule.autoDownload {
                    let busy = Set(jobs.filter(\.isInActiveBatch).map { DownloadCatalog.key($0.comic) })
                    let fresh = added.filter { !isDownloaded($0) && !busy.contains(DownloadCatalog.key($0)) }
                    if !fresh.isEmpty { enqueue(fresh, automatic: true, userInitiated: false, forAccount: owner) }
                }
                let summary = String(format: tr("%@ 有 %ld 部新作品"), name, added.count)
                log(summary)
                let content = UNMutableNotificationContent()
                content.title = tr("作者更新")
                content.body = summary
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(
                    identifier: UUID().uuidString, content: content, trigger: nil))
            } catch {
                if author != nil { report(error) }
                else { log(Self.friendly(error)) }
            }
        }
    }
}

struct SubscriptionControls: View {
    @ObservedObject var store: AppStore
    let author: String
    let owner: String
    let refresh: () -> Void

    var body: some View {
        let current = store.libraries[owner]?.subscriptions?[author]
        let busy = store.checkingSubscriptions.contains(owner)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(author).font(.headline).lineLimit(1)
                Spacer()
                if busy { ProgressView().tint(.primary) }
                Menu {
                    Button {
                        store.setSubscription(current == nil ? AuthorSubscription() : nil, owner: owner, author: author)
                        if current == nil {
                            Task {
                                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                                await store.checkSubscriptions(owner: owner, only: author)
                            }
                        }
                    } label: {
                        Label(current == nil ? tr("订阅更新") : tr("取消订阅"), systemImage: current == nil ? "bell" : "bell.slash")
                    }
                    if let current {
                        Button {
                            var changed = current
                            changed.autoDownload.toggle()
                            store.setSubscription(changed, owner: owner, author: author)
                        } label: {
                            Label(tr("自动下载新作品"), systemImage: current.autoDownload ? "checkmark" : "circle")
                        }
                        Button(tr("检查更新")) {
                            Task {
                                await store.checkSubscriptions(owner: owner, only: author)
                                refresh()
                            }
                        }.disabled(busy || store.scanningDownloads)
                        if !current.unread.isEmpty {
                            Button(tr("标为已读")) {
                                var changed = current
                                changed.unread = []
                                store.setSubscription(changed, owner: owner, author: author)
                            }
                        }
                    }
                } label: {
                    Label(current == nil ? tr("订阅") : tr("已订阅"), systemImage: current == nil ? "bell" : "bell.fill")
                        .font(.subheadline)
                }.menuOrder(.fixed)
            }
            if let current {
                HStack {
                    if let date = current.checked { Text(date, style: .relative) }
                    if current.autoDownload { Text(tr("自动下载新作品")) }
                    if !current.unread.isEmpty { Text(String(format: tr("%ld 部新作品"), current.unread.count)) }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6)
    }
}
