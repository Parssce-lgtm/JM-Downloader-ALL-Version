import SwiftUI

struct TransferMeter {
    private var samples: [(time: TimeInterval, bytes: Int)] = []
    mutating func receive(_ bytes: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard bytes > 0 else { return }
        samples.append((now, bytes))
        samples = Array(samples.suffix(12))
    }
    func label(remaining: Int) -> String? {
        guard samples.count >= 2, let start = samples.first, let end = samples.last,
              end.time - start.time >= 0.1, remaining > 0 else { return nil }
        let seconds = end.time - start.time
        let rate = samples.dropFirst().reduce(0.0) { $0 + Double($1.bytes) } / seconds
        let eta = Int(ceil(seconds * Double(remaining) / Double(samples.count - 1)))
        let speed = ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file)
        return speed + "/s · ≈ " + String(format: "%ld:%02ld", eta / 60, eta % 60)
    }
}

extension AppStore {
    var schedulable: [DownloadJob] { jobs.filter { $0.state.isRunning && $0.state != .exporting } }

    func applyQueueOrder(_ order: [UUID]) {
        let requested = Set(order)
        let editable = schedulable.filter { requested.contains($0.id) }
        var byID = Dictionary(uniqueKeysWithValues: editable.map { ($0.id, $0) })
        let sorted = order.compactMap { byID.removeValue(forKey: $0) }
        guard sorted.count == editable.count, !sorted.isEmpty else { return }
        let old = jobs
        var iterator = sorted.makeIterator()
        var rank = 0
        jobs = jobs.map { job in
            guard requested.contains(job.id), job.state.isRunning, job.state != .exporting,
                  var replacement = iterator.next() else { return job }
            replacement.queueRank = rank
            rank += 1
            return replacement
        }
        if !persist() { jobs = old; return }
        engine.pump()
    }

    func prioritize(_ id: UUID) {
        let ids = schedulable.map(\.id)
        guard ids.contains(id) else { return }
        applyQueueOrder([id] + ids.filter { $0 != id })
    }

    func repairPages(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }), !job.state.isRunning,
              clients[job.owner] != nil, !job.pages.isEmpty else { alert = tr("请登录原账号并重试。"); return }
        guard !isAutomaticExcluded(job.comic, owner: job.owner) else { alert = tr("该漫画在黑名单中"); return }
        Task {
            let missing = await ImagePipeline.shared.missingPages(in: job)
            guard let current = jobs.first(where: { $0.id == id }), current.state == job.state,
                  current.finished == job.finished, clients[job.owner] != nil else { return }
            if missing.count == job.pages.count && job.output != nil {
                alert = tr("缺少可复用的缓存，请重新下载。")
                return
            }
            do {
                for i in missing {
                    let raw = DiskStore.raw(id, i)
                    if FileManager.default.fileExists(atPath: raw.path) { try FileManager.default.removeItem(at: raw) }
                }
                change(id) {
                    $0.finished = Set(job.pages.indices).subtracting(missing)
                    $0.repairing = true
                    $0.skippedPages = missing
                }
                resumeJob(id)
            } catch { report(error) }
        }
    }
}

extension ImagePipeline {
    func missingPages(in job: DownloadJob) -> Set<Int> {
        Set(job.pages.indices.filter { index in
            autoreleasepool {
                guard let data = try? Data(contentsOf: DiskStore.raw(job.id, index)) else { return true }
                return (try? Self.decoded(data, page: job.pages[index])) == nil
            }
        })
    }
}

struct QueueOrderView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            let jobs = store.schedulable
            List {
                Section {
                    ForEach(jobs) { job in
                        VStack(alignment: .leading) {
                            Text(job.comic.title).lineLimit(2)
                            Text(job.state.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }.onMove { offsets, destination in
                        var ids = jobs.map(\.id)
                        ids.move(fromOffsets: offsets, toOffset: destination)
                        store.applyQueueOrder(ids)
                    }
                } footer: { Text(tr("拖动调整后续下载顺序，已开始传输的页面不会中断。")) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(tr("调整下载顺序")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
        }.tint(.primary)
    }
}
