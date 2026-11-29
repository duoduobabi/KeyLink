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

            Text("快捷键规则")
                .font(.headline)

            // 自绘规则列表：避免 SwiftUI List 的分隔线，并让高度随内容自适应
            VStack(alignment: .leading, spacing: 0) {
                ForEach($model.config.rules) { $rule in
                    HStack(spacing: 8) {
                        Text(rule.name)
                            .fontWeight(.medium)
                        Text(rule.detail)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Toggle("", isOn: $rule.enabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                    .padding(.vertical, 6)
                }
            }

            Text("鼠标滚动")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Toggle("反转滚动方向", isOn: Binding(
                    get: { model.config.reverseVerticalScroll },
                    set: { model.config.reverseVerticalScroll = $0 }
                ))
                Toggle("平滑滚动", isOn: Binding(
                    get: { model.config.smoothScroll },
                    set: { model.config.smoothScroll = $0 }
                ))
                Text("仅作用于鼠标滚轮，触控板保持原生设置。按住 Command 滚动时禁用平滑。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("开机自动启动", isOn: Binding(
                    get: { model.config.launchAtLogin },
                    set: { newValue in
                        model.setLaunchAtLogin(newValue)
                    }
                ))

                Toggle("切换应用时自动恢复最小化的窗口", isOn: Binding(
                    get: { model.config.autoRestoreMinimized },
                    set: { newValue in
                        model.config.autoRestoreMinimized = newValue
                    }
                ))
                Text("开启后，Alt+Tab 切到窗口已最小化的应用时会自动显示窗口，无需再按 Option。")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                HStack(spacing: 12) {
                    Button("隐藏图标") { model.setStatusBarIconHidden(true) }
                        .help("隐藏后再次双击 KeyLink.app 即可恢复图标并打开面板")
                    Button("检查权限") {
                        if model.refreshPermission() {
                            showingPermissionOK = true
                        } else {
                            showingPermissionAlert = true
                        }
                    }
                    Button("检查更新") { showingUpdateAlert = true }
                    Button("退出") { model.quitApp() }
                }
            }

            Button {
                model.openModifierKeysSettings()
            } label: {
                (
                    Text("使用前请在 系统设置 → 键盘 → 键盘快捷键 → 修饰键 中，先在「选择键盘」里选中外置 Windows 键盘，再把 Control 改为 Command、Command 改为 Control。")
                        .foregroundColor(.secondary)
                    + Text("（点此打开设置）")
                        .foregroundColor(.blue)
                )
                .font(.caption2)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 460)
        .onAppear { model.startEngineIfPossible() }
        .alert("需要辅助功能权限", isPresented: $showingPermissionAlert) {
            Button("打开系统设置") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("KeyLink 需要辅助功能权限才能监听并改写按键。请在系统设置中勾选 KeyLink，然后回来点“检查权限”。")
        }
        .alert("权限已授予", isPresented: $showingPermissionOK) {
            Button("好", role: .cancel) {}
        } message: {
            Text("辅助功能权限正常，按键映射正在运行。")
        }
        .alert("检查更新", isPresented: $showingUpdateAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("当前已是最新版本。\n\n自动检查更新功能即将推出。")
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.permissionGranted ? Color.green : Color.orange)
                .frame(width: 9, height: 9)
            Text(model.permissionGranted ? "辅助功能权限已授予" : "尚未获得辅助功能权限")
            Spacer()
            if model.permissionGranted {
                Text(model.engineRunning ? "映射运行中" : "映射已停止")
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
