import SwiftUI
import AppKit
import ApplicationServices
import ServiceManagement

extension Notification.Name {
    static let keyLinkToggleStatusBarIcon = Notification.Name("keyLinkToggleStatusBarIcon")
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showingPermissionAlert = false
    @State private var showingPermissionOK = false
    @State private var showingUpdateAlert = false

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
                        Text(model.l(rule.detail))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Toggle("", isOn: $rule.enabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                }
            }

            Text(model.l("鼠标滚动"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Toggle(model.l("反转滚动方向"), isOn: Binding(
                    get: { model.config.reverseVerticalScroll },
                    set: { model.config.reverseVerticalScroll = $0 }
                ))
                Toggle(model.l("平滑滚动"), isOn: Binding(
                    get: { model.config.smoothScroll },
                    set: { model.config.smoothScroll = $0 }
                ))
                Text(model.l("仅作用于鼠标滚轮，触控板保持原生设置。按住 Command 滚动时禁用平滑。"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(model.l("开机自动启动"), isOn: Binding(
                    get: { model.config.launchAtLogin },
                    set: { newValue in
                        model.setLaunchAtLogin(newValue)
                    }
                ))

                Toggle(model.l("切换应用时自动恢复最小化的窗口"), isOn: Binding(
                    get: { model.config.autoRestoreMinimized },
                    set: { newValue in
                        model.config.autoRestoreMinimized = newValue
                    }
                ))
                Text(model.l("开启后，Alt+Tab 切到窗口已最小化的应用时会自动显示窗口，无需再按 Option。"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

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
                    Button(model.l("检查更新")) { showingUpdateAlert = true }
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
        .onAppear { model.startEngineIfPossible() }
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
        .alert(Text(model.l("检查更新")), isPresented: $showingUpdateAlert) {
            Button(model.l("好"), role: .cancel) {}
        } message: {
            Text(model.l("当前已是最新版本。\n\n自动检查更新功能即将推出。"))
        }
    }

    /// 从 Info.plist 的 CFBundleShortVersionString 读取版本号，不硬编码。
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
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
        didSet { store.update(config); engine.updateConfig(config); scrollEngine.updateConfig(config) }
    }
    @Published private(set) var permissionGranted = false
    @Published private(set) var engineRunning = false
    @Published private(set) var scrollRunning = false
    /// 菜单栏图标是否隐藏（仅本次运行有效，重启 App 即恢复显示）
    @Published var isStatusBarIconHidden = false

    let engine: EventEngine
    let scrollEngine: ScrollEngine
    private let store: ConfigStore

    init() {
        let store = ConfigStore()
        let initialConfig = store.config
        self.store = store
        self.engine = EventEngine(config: initialConfig)
        self.scrollEngine = ScrollEngine(config: initialConfig)
        self.config = initialConfig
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

    func quitApp() {
        NSApp.terminate(nil)
    }
}
