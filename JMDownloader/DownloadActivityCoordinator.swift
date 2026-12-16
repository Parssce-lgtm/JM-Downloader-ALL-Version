import ActivityKit
import UIKit

@available(iOS 16.2, *)
@MainActor
final class DownloadActivityCoordinator {
    private let batchKey = "downloadActivityJobIDs"
    private var members = Set((UserDefaults.standard.stringArray(forKey: "downloadActivityJobIDs") ?? []).compactMap(UUID.init(uuidString:)))
    private var activity = Activity<DownloadActivityAttributes>.activities.first
    private var worker: Task<Void, Never>?
    private var dirty = false

    private var focusID: UUID?
    private var cover: Data?
    private var coverTask: Task<Void, Never>?

    func flush(_ store: AppStore) async {
        refresh(store)
        await worker?.value
    }

    private func updateCover(_ job: DownloadJob?, store: AppStore) {
        guard focusID != job?.id else { return }
        focusID = job?.id
        coverTask?.cancel()
        cover = nil
        guard let job else { return }
        let preferences = store.preferences
        coverTask = Task {
            let data = try? await CoverCache.shared.islandCover(comic: job.comic, preferences: preferences)
            guard !Task.isCancelled, self.focusID == job.id else { return }
            self.cover = data
            self.refresh(store)
        }
    }

    func refresh(_ store: AppStore) {
        dirty = true
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while dirty {
                dirty = false
                await synchronize(store)
                if dirty || activity != nil { try? await Task.sleep(for: .milliseconds(500)) }
            }
        }
    }

    private func synchronize(_ store: AppStore) async {
        let jobs = store.jobs
        let running = jobs.filter(\.isInActiveBatch)
        let combined = members.union(running.map(\.id))
        if combined != members {
            members = combined
            UserDefaults.standard.set(members.map(\.uuidString), forKey: batchKey)
        }
        let batch = jobs.filter { members.contains($0.id) }
        guard !running.isEmpty else {
            let finished = !members.isEmpty && batch.count == members.count && batch.allSatisfy { $0.state == .completed }
            updateCover(nil, store: store)
            if let activity {
                if finished {
                    let done = DownloadActivityAttributes.ContentState(percent: 100, total: batch.count, finished: true, language: AppLanguage.current.rawValue)
                    let final = ActivityContent(state: done, staleDate: nil)
                    await activity.update(final, alertConfiguration: AlertConfiguration(title: "\(done.localized("下载完成"))", body: "\(done.localized("本批漫画已全部保存为 PDF"))", sound: .default))
                    try? await Task.sleep(for: .seconds(1))
                    await activity.end(final, dismissalPolicy: .immediate)
                } else { await activity.end(nil, dismissalPolicy: .immediate) }
            }
            activity = nil
            if !members.isEmpty { members.removeAll(); UserDefaults.standard.removeObject(forKey: batchKey) }
            return
        }
        let percent = min(99, Int(batch.reduce(Int64(0)) { $0 + $1.workUnits } / Int64(max(1, batch.count) * 10)))
        let working = running.filter { [.preparing, .downloading, .exporting].contains($0.state) }
        let focus = (working.isEmpty ? running : working).min {
            ($0.downloadStartedAt ?? $0.created) < ($1.downloadStartedAt ?? $1.created)
        }
        let hidden = UserDefaults.standard.bool(forKey: "privateIsland")
            || focus.map { store.pdfLibrary.arrangement.privateKeys?.contains(DownloadCatalog.key($0.comic)) == true } == true
        updateCover(hidden ? nil : focus, store: store)
        var state = DownloadActivityAttributes.ContentState(percent: percent, total: batch.count, finished: false, language: AppLanguage.current.rawValue)
        if let focus, !hidden {
            state.title = String(decoding: focus.comic.title.utf8.prefix(320), as: UTF8.self)
            state.stage = .init(rawValue: focus.state.rawValue)
            state.cover = cover
            if ((try? JSONEncoder().encode(state).count) ?? Int.max) > 3800 { state.cover = nil }
        }
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            if activity.content.state != state { await activity.update(content) }
        } else if UIApplication.shared.applicationState == .active && ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: DownloadActivityAttributes(), content: content, pushType: nil)
        }
    }
}
