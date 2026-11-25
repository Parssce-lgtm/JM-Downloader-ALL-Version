import BackgroundTasks
import UIKit

@MainActor
final class BackgroundWork {
    weak var store: AppStore?
    private var enabled = false
    @available(iOS 16.2, *) private static let island = DownloadActivityCoordinator()
    private var processing: BGProcessingTask?
    private var handoff: UIBackgroundTaskIdentifier = .invalid

    func enteredBackground() {
        guard let store else { return }
        if handoff == .invalid, store.jobs.contains(where: { $0.state.isRunning }) {
            handoff = UIApplication.shared.beginBackgroundTask(withName: "Submit pending comic downloads") { [weak self] in
                Task { @MainActor in self?.endHandoff() }
            }
        }
        store.engine.pump()
        scheduleRecovery()
    }

    func endHandoff() {
        guard handoff != .invalid else { return }
        UIApplication.shared.endBackgroundTask(handoff)
        handoff = .invalid
    }
    private var processingID: String { (Bundle.main.bundleIdentifier ?? "app.jmdownloader.jmdownloader") + ".processing" }
    var hasExecutionTime: Bool { processing != nil }

    func register() {
        guard !enabled else { return }
        // BGTaskScheduler does not execute these tasks in Simulator.
        #if !targetEnvironment(simulator)
        enabled = BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: .main) { [weak self] task in
            guard let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in
                guard let self, let store = self.store else { task.setTaskCompleted(success: false); return }
                self.processing = task
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.processing === task else { return }
                        self.processing = nil
                        store.engine.suspendLocalWork()
                        task.setTaskCompleted(success: false)
                        self.scheduleRecovery()
                    }
                }
                store.start()
                store.engine.resumeAutomatic()
                store.engine.pump()
            }
        }
        let oldPrefix = (Bundle.main.bundleIdentifier ?? "app.jmdownloader.jmdownloader") + ".continued."
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
            for request in requests where request.identifier.hasPrefix(oldPrefix) {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: request.identifier)
            }
        }
        #endif
    }
    // Silent scheduling only: continued-processing requests create system Live Activities.
    func beginUserWork() { scheduleRecovery() }
    private var finalizingExports = 0
    func beginFinalizingExport() { finalizingExports += 1 }
    func endFinalizingExport() {
        finalizingExports -= 1
        refresh()
    }
    func publishBatchCompletionIfIdle() async {
        guard let store, !store.jobs.contains(where: { $0.state.isRunning || ($0.state == .paused && $0.resumeAutomatically == true) }) else { return }
        if #available(iOS 16.2, *) { await Self.island.flush(store) }
    }
    func refresh() {
        guard let store, store.engine.isReady else { return }
        if #available(iOS 16.2, *) { Self.island.refresh(store) }
        guard finalizingExports == 0 else { return }
        if !store.jobs.contains(where: { $0.state.isRunning }) { endHandoff() }
        if let processing, !store.jobs.contains(where: { $0.state.isRunning || $0.resumeAutomatically == true }) {
            processing.setTaskCompleted(success: true); self.processing = nil
        }
    }
    func scheduleRecovery() {
        guard enabled, let store else { return }
        let jobs = store.jobs.filter { $0.state.isRunning || $0.resumeAutomatically == true }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: processingID)
        guard !jobs.isEmpty else { return }
        let request = BGProcessingTaskRequest(identifier: processingID)
        request.requiresExternalPower = false
        request.requiresNetworkConnectivity = jobs.contains { $0.pages.isEmpty || $0.finished.count < $0.pages.count }
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { store.log("系统未安排额外后台时间；下次返回应用会自动接续系统暂停的任务。") }
    }
}
