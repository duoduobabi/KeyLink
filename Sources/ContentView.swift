import SwiftUI
import AppKit
import ApplicationServices
import ServiceManagement

extension Notification.Name {
    static let keyLinkToggleStatusBarIcon = Notification.Name("keyLinkToggleStatusBarIcon")
}

/// 检查更新的结果，用于弹窗展示
enum UpdateResult {
    case newVersion(ReleaseInfo)
    case upToDate
    case failed
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showingPermissionAlert = false
    @State private var showingPermissionOK = false
    @State private var showingUpdateAlert = false
    @State private var updateResult: UpdateResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusBanner

            Text(model.l("快捷键规则"))
                .font(.headline)

            // 自绘规则列表：避免 SwiftUI List 的分隔线，并让高度随内容自适应
            VStack(alignment: .leading, spacing: 0) {
                ForEach($model.config.rules) { $rule in
                    HStack(spacing: 8) {
                        Text(rule.name)
                            .fontWeight(.medium)
                        Text(shortDetail(model.l(rule.detail)))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Toggle("", isOn: $rule.enabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                    .help(model.l(rule.detail))
                }
            }

            Text(model.l("鼠标滚动"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(model.l("反转滚动方向"), isOn: Binding(
                    get: { model.config.reverseVerticalScroll },
                    set: { model.config.reverseVerticalScroll = $0 }
                ))
                .help(model.l("仅作用于鼠标滚轮，触控板保持原生设置。按住 Command 滚动时禁用平滑。"))
                Toggle(model.l("平滑滚动"), isOn: Binding(
                    get: { model.config.smoothScroll },
                    set: { model.config.smoothScroll = $0 }
                ))
                .help(model.l("仅作用于鼠标滚轮，触控板保持原生设置。按住 Command 滚动时禁用平滑。"))
            }

            Text(model.l("其他"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(model.l("切换应用时自动恢复最小化的窗口"), isOn: Binding(
                    get: { model.config.autoRestoreMinimized },
                    set: { newValue in
                        model.config.autoRestoreMinimized = newValue
                    }
                ))
                .help(model.l("开启后，Alt+Tab 或 Cmd+Tab 切到窗口已最小化的应用时会自动显示窗口，无需再按 Option。"))

                Toggle(model.l("关闭最后一个窗口后切换应用"), isOn: Binding(
                    get: { model.config.switchAfterCloseAllWindows },
                    set: { newValue in
                        model.config.switchAfterCloseAllWindows = newValue
                    }
                ))
                .help(model.l("开启后，Cmd+W 关掉应用最后一个窗口时会自动切到上一个应用。"))

                Toggle(model.l("合盖不休眠"), isOn: Binding(
                    get: { model.config.clamshellNoSleep },
                    set: { newValue in
                        model.config.clamshellNoSleep = newValue
                    }
                ))
                .help(model.l("合上盖子后保持系统运行，适合接电外接显示器使用；用电池时建议关闭，避免发热耗电。"))

                Toggle(model.l("开机自动启动"), isOn: Binding(
                    get: { model.config.launchAtLogin },
                    set: { newValue in
                        model.setLaunchAtLogin(newValue)
                    }
                ))

                HStack(spacing: 12) {
                    Button(model.l("隐藏图标")) { model.setStatusBarIconHidden(true) }
                        .help(model.l("隐藏后再次双击 KeyLink.app 即可恢复图标并打开面板"))
                    Button(model.l("检查权限")) {
                        if model.refreshPermission() {
                            showingPermissionOK = true
                        } else {
                            showingPermissionAlert = true
                        }
                    }
                    Button {
                        model.checkForUpdates { result in
                            updateResult = result
                            showingUpdateAlert = true
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(model.l("检查更新"))
                            // 自动检测到新版本时显示小圆点提示，不自动弹窗打扰
                            if model.cachedUpdate != nil {
                                Circle().fill(Color.orange).frame(width: 6, height: 6)
                            }
                        }
                    }
                    Button(model.l("退出")) { model.quitApp() }
                }
            }

            Button {
                model.openModifierKeysSettings()
            } label: {
                (
                    Text(model.l("使用前请在 系统设置 → 键盘 → 键盘快捷键 → 修饰键 中，先在「选择键盘」里选中外置 Windows 键盘，再把 Control 改为 Command、Command 改为 Control。"))
                        .foregroundColor(.secondary)
                    + Text(model.l("（点此打开设置）"))
                        .foregroundColor(.blue)
                )
                .font(.caption2)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)

            // 版本号 + 语言选择：同一行，切换语言立即重绘整个面板
            HStack {
                Text("KeyLink \(version)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                // 选项名用各自语言的原生写法，固定不查表——切换界面语言后仍显示中文/English 本名
                Picker("语言", selection: Binding(
                    get: { model.config.language },
                    set: { model.setLanguage($0) }
                )) {
                    Text("跟随系统").tag(AppLanguage.system)
                    Text("中文简体").tag(AppLanguage.simplifiedChinese)
                    Text("中文繁体").tag(AppLanguage.traditionalChinese)
                    Text("English").tag(AppLanguage.english)
                }
                .pickerStyle(.menu)
                .controlSize(.mini)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.top, -6)
            .padding(.bottom, -8)
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            model.startEngineIfPossible()
            model.autoCheckForUpdatesIfNeeded()
        }
        .alert(Text(model.l("需要辅助功能权限")), isPresented: $showingPermissionAlert) {
            Button(model.l("打开系统设置")) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            Button(model.l("稍后"), role: .cancel) {}
        } message: {
            Text(model.l("KeyLink 需要辅助功能权限才能监听并改写按键。请在系统设置中勾选 KeyLink，然后回来点“检查权限”。"))
        }
        .alert(Text(model.l("权限已授予")), isPresented: $showingPermissionOK) {
            Button(model.l("好"), role: .cancel) {}
        } message: {
            Text(model.l("辅助功能权限正常，按键映射正在运行。"))
        }
        .alert(Text(model.l("检查更新")), isPresented: $showingUpdateAlert, presenting: updateResult) { result in
            switch result {
            case .newVersion(let info):
                Button(model.l("前往下载")) {
                    NSWorkspace.shared.open(info.htmlURL)
                }
                Button(model.l("稍后"), role: .cancel) {}
            case .upToDate:
                Button(model.l("好"), role: .cancel) {}
            case .failed:
                Button(model.l("好"), role: .cancel) {}
            }
        } message: { result in
            switch result {
            case .newVersion(let info):
                Text(updateMessage(for: info))
            case .upToDate:
                Text(model.l("当前已是最新版本。"))
            case .failed:
                Text(model.l("检查更新失败，请稍后重试。"))
            }
        }
    }

    /// 从 Info.plist 的 CFBundleShortVersionString 读取版本号，不硬编码。
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// 规则行的简洁描述：去掉括号（中文全角/英文半角）及其内容，
    /// 完整文案（含括号说明）仍通过 .help() 在悬停时显示。
    private func shortDetail(_ detail: String) -> String {
        var result = detail
        // 全角括号 （…）
        while let open = result.range(of: "（"),
              let close = result.range(of: "）", range: open.upperBound..<result.endIndex) {
            result.removeSubrange(open.lowerBound..<close.upperBound)
        }
        // 半角括号 (…)
        while let open = result.range(of: "("),
              let close = result.range(of: ")", range: open.upperBound..<result.endIndex) {
            result.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// 有新版本时的弹窗文案：版本号 + 发行说明（若有）
    private func updateMessage(for info: ReleaseInfo) -> String {
        let base = String(format: model.l("发现新版本 %@，是否前往下载页面？"), info.version)
        let notes = info.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? base : base + "\n\n" + notes
    }

    private var statusBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.permissionGranted ? Color.green : Color.orange)
                .frame(width: 9, height: 9)
            Text(model.l(model.permissionGranted ? "辅助功能权限已授予" : "尚未获得辅助功能权限"))
            Spacer()
            if model.permissionGranted {
                Text(model.l(model.engineRunning ? "映射运行中" : "映射已停止"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig {
        didSet {
            store.update(config)
            engine.updateConfig(config)
            scrollEngine.updateConfig(config)
            clamshell.apply(config.clamshellNoSleep)
        }
    }
    @Published private(set) var permissionGranted = false
    @Published private(set) var engineRunning = false
    @Published private(set) var scrollRunning = false
    /// 菜单栏图标是否隐藏（仅本次运行有效，重启 App 即恢复显示）
    @Published var isStatusBarIconHidden = false
    /// 自动检查缓存到的新版本信息（非 nil 时在按钮上显示圆点提示）
    @Published private(set) var cachedUpdate: ReleaseInfo?

    let engine: EventEngine
    let scrollEngine: ScrollEngine
    let clamshell = ClamshellManager()
    private let store: ConfigStore
    private let updateChecker = UpdateChecker()

    /// 上次自动检查日期在 UserDefaults 中的 key
    private let lastUpdateCheckKey = "KeyLink.lastUpdateCheckDate"

    /// 从 Info.plist 读取的当前版本
    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    init() {
        let store = ConfigStore()
        let initialConfig = store.config
        self.store = store
        self.engine = EventEngine(config: initialConfig)
        self.scrollEngine = ScrollEngine(config: initialConfig)
        self.config = initialConfig
        // 内核调用失败时把开关回滚，避免 UI 显示开、实际内核位没置上。
        self.clamshell.onFailure = { [weak self] in
            self?.config.clamshellNoSleep = false
        }
        // didSet 在 init 期间不会触发，这里显式对齐内核位：
        // 配置关闭时无条件发 0，清掉上次崩溃/强杀可能留下的残留。
        self.clamshell.repair(enabled: initialConfig.clamshellNoSleep)
        self.permissionGranted = EventEngine.isTrusted()
        if self.permissionGranted {
            self.engineRunning = self.engine.start()
            self.scrollRunning = self.scrollEngine.start()
        }
        self.writeStatus()
    }

    /// 运行时本地化：不依赖系统的 preferredLocalizations，
    /// 而是从用户选择的 .lproj 里查表，切换后 @Published config 变化会让整个面板重绘。
    func l(_ key: String) -> String {
        let lang: String
        switch config.language {
        case .simplifiedChinese: lang = "zh-Hans"
        case .traditionalChinese: lang = "zh-Hant"
        case .english: lang = "en"
        case .system:
            // 中文系统按简繁细分，其它语言一律英文
            let preferred = Locale.preferredLanguages.first ?? ""
            if preferred.hasPrefix("zh") {
                lang = preferred.contains("Hant") || preferred.contains("TW") || preferred.contains("HK")
                    ? "zh-Hant" : "zh-Hans"
            } else {
                lang = "en"
            }
        }
        guard let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return NSLocalizedString(key, bundle: bundle, comment: "")
    }

    func setLanguage(_ language: AppLanguage) {
        config.language = language
    }

    func startEngineIfPossible() {
        permissionGranted = EventEngine.isTrusted()
        guard permissionGranted else { writeStatus(); return }
        engineRunning = engine.start()
        scrollRunning = scrollEngine.start()
        writeStatus()
    }

    /// 返回检查后是否已获得权限，供界面给出对应提示
    @discardableResult
    func refreshPermission() -> Bool {
        // prompt: true 会让系统弹出授权请求（或跳转到系统设置）
        permissionGranted = EventEngine.isTrusted(prompt: true)
        if permissionGranted { startEngineIfPossible() }
        writeStatus()
        return permissionGranted
    }

    /// 打开系统设置的键盘页面（用户在其中点「键盘快捷键」→「修饰键」）
    func openModifierKeysSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.keyboard"
        ]
        for s in urls {
            if let url = URL(string: s), NSWorkspace.shared.open(url) { return }
        }
    }

    /// 把运行状态写到文件，便于诊断（也可做自动化验证）
    func writeStatus() {
        let text = """
        permission=\(permissionGranted)
        engine=\(engineRunning)
        scroll=\(scrollRunning)
        rules=\(config.rules.filter { $0.enabled }.count)/\(config.rules.count)
        pid=\(ProcessInfo.processInfo.processIdentifier)
        updated=\(ISO8601DateFormatter().string(from: Date()))
        """
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KeyLink/status.txt")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 隐藏/显示菜单栏图标。图标由 AppDelegate 管理，发通知让它执行。
    func setStatusBarIconHidden(_ hidden: Bool) {
        isStatusBarIconHidden = hidden
        NotificationCenter.default.post(name: .keyLinkToggleStatusBarIcon, object: nil)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("[KeyLink] 开机自启设置失败: \(error)")
        }
    }

    // MARK: - 更新检查

    /// 手动点击「检查更新」：总是请求网络，结果回调给界面弹窗展示。
    func checkForUpdates(completion: @escaping (UpdateResult) -> Void) {
        updateChecker.checkLatest { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                switch result {
                case .success(let info):
                    let newer = UpdateChecker.isNewer(info.version, than: self.currentVersion)
                    if newer {
                        self.cachedUpdate = info
                    } else {
                        self.cachedUpdate = nil
                        UserDefaults.standard.set(Date(), forKey: self.lastUpdateCheckKey)
                    }
                    completion(newer ? .newVersion(info) : .upToDate)
                case .failure:
                    // 手动检查失败时给一次轻量提示；自动检查失败则静默
                    completion(.failed)
                }
            }
        }
    }

    /// 每天自动检查一次（仅在面板出现时触发）：静默请求，有新版本只标记圆点，不弹窗。
    func autoCheckForUpdatesIfNeeded() {
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: lastUpdateCheckKey) as? Date,
           Calendar.current.isDateInToday(last) {
            return
        }
        // 先记下今天，避免检查失败时反复请求
        defaults.set(Date(), forKey: lastUpdateCheckKey)
        updateChecker.checkLatest { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                if case .success(let info) = result {
                    // 已是最新则清除上次的圆点标记（跨天场景）
                    self.cachedUpdate = UpdateChecker.isNewer(info.version, than: self.currentVersion) ? info : nil
                }
                // 失败保持原状，下次再试
            }
        }
    }

    func quitApp() {
        NSApp.terminate(nil)
    }
}
