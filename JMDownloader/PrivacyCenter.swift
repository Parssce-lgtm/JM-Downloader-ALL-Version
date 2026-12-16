import SwiftUI
import LocalAuthentication

@MainActor
enum DeviceAuthentication {
    static func verify(_ reason: String) async throws {
        let context = LAContext()
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
            throw JMError.message(tr("无法验证身份"))
        }
    }
}

// A separate window covers sheets and full-screen readers as well as the root.
@MainActor
final class PrivacyShield {
    static let shared = PrivacyShield()
    private var cover: UIWindow?
    private var timerStart: Date?
    private var locked = false
    private var verifying = false
    private var initialized = false
    private let defaults = UserDefaults.standard

    func update(_ phase: ScenePhase) {
        let enabled = defaults.bool(forKey: "appLock")
        if !initialized { initialized = true; locked = enabled }
        if !enabled { locked = false }
        if phase != .active {
            if phase == .background {
                timerStart = timerStart ?? .now
                if enabled && defaults.integer(forKey: "lockDelay") == 0 { locked = true }
            }
            if enabled || defaults.bool(forKey: "blurOnLeave") { present(screenLocked: locked) }
            return
        }
        if let start = timerStart, enabled,
           Date().timeIntervalSince(start) >= Double(defaults.integer(forKey: "lockDelay")) { locked = true }
        timerStart = nil
        if locked {
            present(screenLocked: true)
            if !verifying { unlock() }
        } else { hide() }
    }

    private func present(screenLocked: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState != .unattached }) else { return }
        let window = cover ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.isUserInteractionEnabled = true
        window.backgroundColor = .clear
        let controller = UIHostingController(rootView: PrivacyCover(locked: screenLocked, unlock: unlock))
        controller.view.backgroundColor = .clear
        window.rootViewController = controller
        window.isHidden = false
        cover = window
    }
    private func hide() { cover?.isHidden = true; cover = nil }

    private func unlock() {
        guard !verifying else { return }
        verifying = true
        Task {
            do {
                try await DeviceAuthentication.verify(tr("解锁 JM downloader"))
                if UIApplication.shared.applicationState != .background {
                    locked = false
                    hide()
                }
            } catch { present(screenLocked: true) }
            if locked { try? await Task.sleep(nanoseconds: 600_000_000) }
            verifying = false
        }
    }
}

private struct PrivacyCover: View {
    let locked: Bool
    let unlock: () -> Void
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            if locked {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Button(action: unlock) {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.fill").font(.largeTitle)
                        Text(tr("解锁 JM downloader")).font(.headline)
                    }
                }.tint(.primary)
            }
        }
        .accessibilityAddTraits(.isModal)
    }
}

struct PrivacyCenter: View {
    let store: AppStore
    @AppStorage("appLock") private var appLock = false
    @AppStorage("lockDelay") private var delay = 0
    @AppStorage("blurOnLeave") private var blur = false
    @AppStorage("privateReading") private var privateReading = false
    @AppStorage("privateIsland") private var privateIsland = false
    @State private var busy = false
    @State private var failure: String?
    var body: some View {
        Form {
            Section {
                Toggle(tr("应用锁"), isOn: Binding(get: { appLock }, set: { target in
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await DeviceAuthentication.verify(tr("更改应用锁设置"))
                            appLock = target
                            failure = nil
                        } catch { failure = error.localizedDescription }
                    }
                })).disabled(busy)
                if appLock {
                    Picker(tr("自动锁定"), selection: $delay) {
                        Text(tr("立即")).tag(0)
                        ForEach([1, 5, 15, 30], id: \.self) { minutes in
                            Text(String(format: tr("%ld 分钟"), minutes)).tag(minutes * 60)
                        }
                    }
                }
                Toggle(tr("模糊后台预览"), isOn: $blur).disabled(appLock)
                if let failure { Text(failure).foregroundStyle(.secondary) }
            } footer: {
                Text(tr("使用面容 ID、触控 ID 或设备密码验证。启用应用锁后自动遮挡后台预览。"))
            }
            Section {
                Toggle(tr("隐私阅读"), isOn: $privateReading)
                Toggle(tr("灵动岛仅显示进度"), isOn: $privateIsland)
                    .onChangeCompat(of: privateIsland) { _, _ in store.background.refresh() }
            } footer: {
                Text(tr("隐私阅读不会保存新的阅读记录和统计。手动添加的书签仍会保留。"))
            }
        }
        .settingsSwitchTint().navigationTitle(tr("隐私保护")).navigationBarTitleDisplayMode(.inline)
    }
}

struct PrivateShelfView: View {
    @ObservedObject var library: LocalPDFLibraryState
    let files: [LocalPDF]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var errorMessage: String?
    @State private var opening: LocalPDF?
    @State private var authenticating = false

    var body: some View {
        NavigationStack {
            Group {
                if unlocked {
                    List {
                        Section {
                            ForEach(files.filter { library.arrangement.isPrivate($0) }) { file in
                                Button { opening = file } label: {
                                    HStack {
                                        PDFPageImage(url: file.url, index: 0, width: 160)
                                            .frame(width: 46, height: 64).clipped()
                                        Text(file.title).lineLimit(2)
                                    }
                                }
                                .swipeActions {
                                    Button(tr("移出私密合集")) { change(file, locked: false) }
                                }
                            }
                        } footer: { Text(tr("仅在应用内隐藏，文件 App 中的源文件不加密。")) }
                        Section(tr("添加至私密合集")) {
                            ForEach(files.filter { !library.arrangement.isPrivate($0) }) { file in
                                Button { change(file, locked: true) } label: { Label(file.title, systemImage: "plus") }
                            }
                        }
                    }
                } else {
                    Button(tr("验证身份")) { authenticate() }.disabled(authenticating)
                }
            }
            .navigationTitle(tr("私密合集")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("完成")) { dismiss() } } }
            .onAppear { if !unlocked { authenticate() } }
            .onChangeCompat(of: phase) { _, phase in
                if phase == .background { unlocked = false; opening = nil }
            }
            .sheet(item: $opening) { file in
                NavigationStack {
                    ContinuousPDFReader(file: file, reading: library.reading, startPage: nil,
                                        onSaveFailure: { errorMessage = $0 }, privateDocument: true)
                }
            }
            .alert(tr("操作未完成"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(tr("好")) { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func authenticate() {
        guard !authenticating else { return }
        authenticating = true
        Task {
            defer { authenticating = false }
            do { try await DeviceAuthentication.verify(tr("私密合集")); unlocked = true }
            catch { errorMessage = error.localizedDescription }
        }
    }
    private func change(_ file: LocalPDF, locked: Bool) {
        do {
            try library.updateArrangement {
                var ids = $0.privateKeys ?? []
                if locked { ids.insert(file.comicKey) } else { ids.remove(file.comicKey) }
                $0.privateKeys = ids
            }
        } catch { errorMessage = error.localizedDescription }
    }
}
