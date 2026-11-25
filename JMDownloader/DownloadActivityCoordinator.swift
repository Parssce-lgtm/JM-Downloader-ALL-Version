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

    func refresh(_ store: AppStore) {
        dirty = true
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while dirty {
                dirty = false
                await synchronize(store.jobs)
                if dirty || activity != nil { try? await Task.sleep(for: .milliseconds(500)) }
            }
        }
    }

    private func synchronize(_ jobs: [DownloadJob]) async {
        let running = jobs.filter { $0.state.isRunning || $0.resumeAutomatically == true }
        let combined = members.union(running.map(\.id))
        if combined != members {
            members = combined
            UserDefaults.standard.set(members.map(\.uuidString), forKey: batchKey)
        }
        let batch = jobs.filter { members.contains($0.id) }
        guard !running.isEmpty else {
            let finished = !members.isEmpty && batch.count == members.count && batch.allSatisfy { $0.state == .completed }
            if let activity {
                if finished {
                    let final = ActivityContent(state: DownloadActivityAttributes.ContentState(percent: 100, total: batch.count, finished: true), staleDate: nil)
                    await activity.update(final)
                    try? await Task.sleep(for: .seconds(1))
                    await activity.end(final, dismissalPolicy: .immediate)
                } else { await activity.end(nil, dismissalPolicy: .immediate) }
            }
            activity = nil
            if !members.isEmpty { members.removeAll(); UserDefaults.standard.removeObject(forKey: batchKey) }
            return
        }
        let percent = min(99, Int(batch.reduce(Int64(0)) { $0 + $1.workUnits } / Int64(max(1, batch.count) * 10)))
        let state = DownloadActivityAttributes.ContentState(percent: percent, total: batch.count, finished: false)
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            if activity.content.state != state { await activity.update(content) }
        } else if UIApplication.shared.applicationState == .active && ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: DownloadActivityAttributes(), content: content, pushType: nil)
        }
    }
}
