import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    let store: AppStore
    @ObservedObject var navigation: AppNavigationState
    private enum Destination: Hashable {
        case account, blacklist, theme, cache, privacy, transfer, developer, licenses
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    var body: some View {
        let _ = locale
        let config = navigation.configuration
        NavigationStack {
            List {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(config.connected ? String(format: tr("当前为%@登录"), store.platform.label) : tr("当前未登录")).font(.headline)
                            Text(config.connected ? "\(store.platform.label) · \(store.displayAccount)" : tr("尚未登录")).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.primary) }
                        .padding(.vertical, 8)
                }
                Section {
                    NavigationLink(value: Destination.account) { SettingsLinkLabel(title: tr("账号设置"), symbol: "person.crop.circle") }
                        .accessibilityIdentifier("accountSettings")
                    NavigationLink(value: Destination.blacklist) { SettingsLinkLabel(title: tr("黑名单"), symbol: "nosign") }.accessibilityIdentifier("tagBlacklist")
                }
                Section {
                    NavigationLink(value: Destination.theme) { SettingsLinkLabel(title: tr("个性化"), symbol: "paintpalette") }.accessibilityIdentifier("themeSettings")
                    NavigationLink(value: Destination.cache) { SettingsLinkLabel(title: tr("缓存与下载目录"), symbol: "internaldrive") }.accessibilityIdentifier("cacheSettings")
                    NavigationLink(value: Destination.privacy) { SettingsLinkLabel(title: tr("隐私保护"), symbol: "lock") }
                    NavigationLink(value: Destination.transfer) { SettingsLinkLabel(title: tr("数据管理"), symbol: "externaldrive") }
                }
                Section {
                    NavigationLink(value: Destination.developer) { SettingsLinkLabel(title: tr("开发者功能"), symbol: "hammer") }
                        .accessibilityIdentifier("developerSettings")
                }
                Section(tr("关于")) {
                    LabeledContent(tr("版本"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0")
                    LabeledContent(tr("系统"), value: AppAppearance.systemDescription)
                    NavigationLink(tr("第三方许可"), value: Destination.licenses)
                    Text(tr("下载期间，灵动岛显示整批任务的总进度。图片通过系统后台传输，PDF 转换会在系统允许的后台时间内继续。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .account: AccountSettingsView(store: store, onSaved: { dismiss() })
                case .blacklist: TagBlacklistView(store: store)
                case .theme: ThemeSettingsView(store: store)
                case .cache: CacheSettingsView(store: store)
                case .privacy: PrivacyCenter(store: store)
                case .transfer: LibraryTransferView(store: store)
                case .developer: DeveloperSettingsView(store: store)
                case .licenses: LicenseTextView()
                }
            }
            .navigationTitle(tr("设置"))
            .toolbarColorScheme(config.preferences.colorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("完成")) { dismiss() }.accessibilityIdentifier("closeSettings")
                }
            }
        }.tint(.primary).preferredColorScheme(config.preferences.colorScheme)
            .alert(tr("提示"), isPresented: Binding(get: { config.alert != nil }, set: { if !$0 { store.alert = nil } })) {
                Button(tr("好")) { store.alert = nil }
            } message: { Text(tr(config.alert ?? "")) }
            .scrollDismissesKeyboard(.interactively)
    }
}

private struct LicenseTextView: View {
    @State private var notices = ""
    var body: some View {
        ScrollView {
            Text(notices).font(.footnote).textSelection(.enabled).padding()
        }
        .navigationTitle(tr("第三方许可"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            notices = await Task.detached(priority: .utility) {
                Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
                    .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                    ?? "jmcomic 2.7.7 · MIT License · Copyright (c) 2023 hect0x7"
            }.value
        }
    }
}

private struct SettingsLinkLabel: View {
    let title: String
    let symbol: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
        }
    }
}

struct CacheSettingsView: View {
    @ObservedObject var store: AppStore
    @State private var clearing = false
    @State private var notice = ""
    @State private var clearingOnline = false
    @State private var onlineNotice = ""
    var body: some View {
        Form {
            Section(tr("封面缓存")) {
                LabeledContent(tr("占用空间"), value: store.coverCacheBytes.formatted(.byteCount(style: .file).locale(Locale(identifier: AppLanguage.current.rawValue))))
                Button(clearing ? tr("正在清理…") : tr("清理封面缓存")) {
                    clearing = true
                    Task {
                        let success = await store.clearCoverCache()
                        await store.updateCacheSize()
                        notice = success ? tr("已完成清理！") : tr("未能清理封面缓存")
                        clearing = false
                    }
                }.disabled(clearing).accessibilityIdentifier("clearCoverCache")
                if !notice.isEmpty { Text(notice).font(.caption).accessibilityIdentifier("cacheNotice") }
                Button(clearingOnline ? tr("正在清理…") : tr("清理在线预览漫画缓存")) {
                    clearingOnline = true
                    Task {
                        do {
                            try await OnlinePageLoader.shared.clearCache()
                            onlineNotice = tr("已完成清理！")
                        } catch {
                            onlineNotice = tr("未能清理在线预览缓存")
                        }
                        clearingOnline = false
                    }
                }.disabled(clearingOnline).accessibilityIdentifier("clearOnlinePreviewCache")
                if !onlineNotice.isEmpty { Text(onlineNotice).font(.caption) }
                Text(tr("封面缓存用于书架。在线预览会缓存已读页面，重新打开时可直接读取。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section(tr("下载目录扫描")) {
                Text(store.preferences.directoryBookmark == nil ? tr(store.preferences.directoryName) : store.preferences.directoryName)
                if !store.scanNotice.isEmpty { Text(tr(store.scanNotice)).font(.caption).accessibilityIdentifier("scanNotice") }
                Button(store.scanningDownloads ? tr("正在扫描…") : tr("重新扫描已有 PDF")) { store.scanDownloadDirectory() }
                    .disabled(store.scanningDownloads)
                Text(tr("返回应用时自动扫描默认目录及所选目录（含子文件夹）。识别本应用漫画编号及文件 App 的重名副本。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            DownloadUsageSection(store: store)
        }.navigationTitle(tr("缓存与下载目录")).navigationBarTitleDisplayMode(.inline).task { await store.updateCacheSize() }
            .onAppear { notice = ""; onlineNotice = "" }
    }
}

struct AccountSettingsView: View {
    @ObservedObject var store: AppStore
    var onSaved: () -> Void
    @State private var username = ""
    @State private var password = ""
    @State private var draft = Preferences()
    @State private var initialized = false
    @State private var successFeedback = 0
    @State private var errorFeedback = 0
    @State private var lineNotice: String?
    @State private var checkingConnection = false
    @State private var connectionTask: Task<Void, Never>?
    @discardableResult private func saveDraft() -> Bool {
        draft.selectedPlatform = store.platform
        draft.appearance = store.preferences.appearance; draft.themeColor = store.preferences.themeColor
        draft.comicBrightness = store.preferences.comicBrightness
        guard store.savePreferences(draft) else { errorFeedback += 1; return false }
        draft = store.preferences
        successFeedback += 1
        return true
    }
    var body: some View {
        Form {
            Section(tr("切换平台")) {
                Picker(tr("漫画平台"), selection: Binding(get: { store.platform }, set: { value in
                    password = ""; username = ""; store.switchPlatform(value)
                })) {
                    ForEach(ComicPlatform.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).disabled(store.signingIn).accessibilityIdentifier("platformPicker")
                Text(tr("分别登录 JMComic 和 PicACG，切换平台即可切换收藏与账号。已开始的下载继续在后台进行。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(String(format: tr("%@ 账号"), store.platform.label)) {
                if store.connected { Label(String(format: tr("当前账号：%@"), store.displayAccount), systemImage: "checkmark.seal.fill").foregroundStyle(.primary) }
                TextField(tr("账号"), text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(tr("密码"), text: $password).textContentType(.password)
                Toggle(tr("记住账号"), isOn: $draft.remember).settingsSwitchTint()
                Button {
                    guard saveDraft() else { return }
                    let target = store.platform, name = username, secret = password
                    Task { await store.login(username: name, password: secret, platform: target); password = "" }
                } label: { HStack { Text(store.signingIn ? tr("正在登录…") : String(format: tr("登录 %@"), store.platform.label)); Spacer(); if store.signingIn { ProgressView().tint(.primary) } } }
                    .disabled(store.signingIn || username.isEmpty || password.isEmpty)
                if store.connected {
                    Button(role: .destructive) { store.logout() } label: {
                        Text(tr("退出当前账号")).foregroundStyle(.primary)
                    }.disabled(store.signingIn)
                }
            }
            Section {
                if store.platform == .jmcomic {
                TextField(tr("JM API（留空使用默认线路）"), text: $draft.domains, axis: .vertical).lineLimit(2...4)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField(tr("图片域名（多个用逗号分隔）"), text: $draft.imageDomain, axis: .vertical).lineLimit(2...4).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                } else {
                    TextField(tr("PicACG API（留空使用默认线路）"), text: Binding(get: { draft.picaDomain ?? Preferences.defaultPicaDomain }, set: { draft.picaDomain = $0 }), axis: .vertical).lineLimit(2...4)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                }
                TextField(tr("HTTP 代理主机（留空使用系统网络）"), text: $draft.proxyHost).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                HStack { Text(tr("代理端口")); Spacer(); TextField(tr("端口"), value: $draft.proxyPort, format: .number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                Button(tr("保存线路设置")) {
                    guard saveDraft() else { return }
                    lineNotice = "线路设置已保存"
                    store.log("线路设置已保存 · " + (draft.proxyHost.isEmpty ? "使用系统网络" : "使用自定义代理"))
                }.accessibilityIdentifier("saveNetwork")
                if let lineNotice { Label(tr(lineNotice), systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.primary).accessibilityIdentifier("networkNotice") }
                Button(tr("恢复默认线路")) {
                    if store.platform == .jmcomic { draft.domains = Preferences.defaultJMDomains; draft.imageDomain = Preferences.defaultImageDomain }
                    else { draft.picaDomain = Preferences.defaultPicaDomain }
                    draft.proxyHost = ""; draft.proxyPort = 7890
                    guard saveDraft() else { return }
                    lineNotice = "已恢复默认 API，代理使用系统网络"
                }.accessibilityIdentifier("restoreNetwork")
                Button {
                    guard saveDraft() else { return }
                    checkingConnection = true
                    let settings = store.preferences, platform = store.platform
                    connectionTask = Task {
                        defer { checkingConnection = false }
                        do {
                            let message = try await NetworkDiagnostics.check(settings, platform: platform)
                            try Task.checkCancellation()
                            store.log(message); lineNotice = message; successFeedback += 1
                        } catch is CancellationError { } catch { errorFeedback += 1; store.report(error) }
                    }
                } label: {
                    HStack { Text(checkingConnection ? tr("正在检测…") : tr("检测 API 连接")); Spacer(); if checkingConnection { ProgressView().tint(.primary) } }
                }.disabled(checkingConnection).accessibilityIdentifier("checkNetwork")
                Text(tr("当前 API：") + (store.platform == .jmcomic ? draft.effectiveJMDomains : draft.effectivePicaDomain))
                    .font(.caption).foregroundStyle(Color.secondary).textSelection(.enabled)
            } header: { Text(tr("API 与代理")) } footer: {
                Text(tr("API 留空自动使用内置默认地址。代理可选，留空使用系统网络／VPN。支持无需认证的 HTTP CONNECT；修改线路后重新登录，后台代理下次启动生效。"))
            }
            Section(tr("下载与收藏")) {
                Stepper(String(format: tr("图片并发：%ld"), draft.concurrency), value: $draft.concurrency, in: 1...12)
                Button { store.refreshFavorites() } label: {
                    HStack { Label(tr("刷新收藏"), systemImage: "arrow.clockwise"); Spacer(); if store.refreshing { ProgressView().tint(.primary) } }
                }.disabled(store.refreshing || !store.connected)
                Toggle(tr("刷新收藏后自动下载"), isOn: $draft.autoDownload).settingsSwitchTint()
                NavigationLink {
                    DownloadDirectoryControls(bookmark: $draft.directoryBookmark, name: $draft.directoryName)
                } label: { LabeledContent(tr("下载目录"), value: draft.directoryBookmark == nil ? tr(draft.directoryName) : draft.directoryName) }
                    .accessibilityIdentifier("downloadDirectorySettings")
                Toggle(tr("隐藏已完成任务"), isOn: $draft.hideCompleted).settingsSwitchTint()
                Toggle(tr("隐藏已删除任务"), isOn: $draft.hideDeleted).settingsSwitchTint()
            }
            Section {
                Text(tr("密码仅存于此设备的系统钥匙串。关闭“记住账号”会移除此应用保存的所有账号密码。删除下载任务会保留已导出的 PDF。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle(tr("账号设置")).navigationBarTitleDisplayMode(.inline)
            .onAppear { if !initialized { draft = store.preferences; username = store.displayAccount; initialized = true } }
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button(tr("保存")) { if saveDraft() { store.log("账号设置已保存"); onSaved() } }
                    .disabled(store.signingIn).accessibilityIdentifier("saveAccount")
            } }
            .tint(.primary)
            .appFeedback(.success, trigger: successFeedback)
            .appFeedback(.error, trigger: errorFeedback)
            .onDisappear { connectionTask?.cancel() }
            .onChangeCompat(of: store.platform) { _, _ in connectionTask?.cancel(); checkingConnection = false; lineNotice = nil; draft = store.preferences; username = store.displayAccount; password = "" }
            .onChangeCompat(of: store.account) { _, _ in username = store.displayAccount }
            .scrollDismissesKeyboard(.interactively)
            .onChangeCompat(of: draft) { old, value in
                guard initialized else { return }
                // Persist toggles immediately; text fields are validated only when Save is tapped.
                if old.concurrency != value.concurrency || old.remember != value.remember
                    || old.autoDownload != value.autoDownload || old.hideCompleted != value.hideCompleted
                    || old.hideDeleted != value.hideDeleted || old.directoryBookmark != value.directoryBookmark {
                    var updated = store.preferences
                    updated.concurrency = value.concurrency; updated.remember = value.remember
                    updated.autoDownload = value.autoDownload; updated.hideCompleted = value.hideCompleted
                    updated.hideDeleted = value.hideDeleted; updated.directoryBookmark = value.directoryBookmark
                    updated.directoryName = value.directoryName
                    store.savePreferences(updated)
                }
            }

    }
}

struct TagBlacklistView: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var titleDraft = ""
    var body: some View {
        Form {
            Section(tr("标签黑名单")) {
                TextField(tr("例如：AI绘图, 血腥"), text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                Text(tr("多个标签用逗号分隔，支持模糊匹配；推荐及搜索结果中包含这些标签的作品都会隐藏。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section(tr("漫画名黑名单")) {
                TextField(tr("例如：侦探"), text: $titleDraft, axis: .vertical).lineLimit(2...5).accessibilityIdentifier("titleBlacklistField")
                Text(tr("多个关键词用逗号或换行分隔，支持模糊匹配。例如填写“侦探”，即可在推荐及搜索结果中隐藏标题含“名侦探”的作品。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            BlacklistComicsSection(store: store)
        }.navigationTitle(tr("黑名单")).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("保存")) {
            var value = store.preferences; value.tagBlacklist = draft; value.titleBlacklist = titleDraft
            if store.savePreferences(value) { dismiss() }
        } } }.onAppear { draft = store.preferences.tagBlacklist ?? ""; titleDraft = store.preferences.titleBlacklist ?? "" }.tint(.primary)
    }
}
