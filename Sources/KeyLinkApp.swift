import SwiftUI
import AppKit

@main
struct KeyLinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // 缩短系统 tooltip 的弹出延迟：默认 1000ms 太慢，改为 250ms。
        // 只写本 App 的 domain，不影响其他程序；外观仍是系统原生 tooltip。
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 250])
    }

    var body: some Scene {
        // 菜单栏图标由 AppDelegate 用 NSStatusItem 创建。
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 诊断参数：--check-permission 只输出权限状态后退出
        if CommandLine.arguments.contains("--check-permission") {
            let trusted = EventEngine.isTrusted()
            print("AXIsProcessTrusted=\(trusted)")
            exit(trusted ? 0 : 1)
        }

        // 菜单栏 App 不显示为 Dock 图标
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()

        // 若尚未授权，主动弹出系统授权请求
        if !EventEngine.isTrusted() {
            _ = EventEngine.isTrusted(prompt: true)
        }

        // 监听面板里的「隐藏菜单栏图标」开关
        NotificationCenter.default.addObserver(
            self, selector: #selector(toggleStatusBarIcon),
            name: .keyLinkToggleStatusBarIcon, object: nil
        )

        // 每次启动自动弹出主面板：延后一点等菜单栏图标完成布局，
        // 否则 show(relativeTo:) 可能拿不到有效位置。
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            self?.showPopover()
        }
    }

    /// 退出时复位内核的合盖睡眠位（该位不会随进程退出自动清除）。
    /// 崩溃/强杀时靠下次启动的对齐逻辑兜底。
    func applicationWillTerminate(_ notification: Notification) {
        model.clamshell.shutdown()
    }

    /// 再次双击 .app 时系统会回调这里（App 已在运行）：恢复图标并弹出面板。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model.isStatusBarIconHidden {
            model.setStatusBarIconHidden(false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            self?.showPopover()
        }
        return true
    }

    /// 根据开关隐藏/显示菜单栏图标
    @objc private func toggleStatusBarIcon() {
        if model.isStatusBarIconHidden {
            // 先关面板（它锚定在图标按钮上），再移除图标
            popover?.performClose(nil)
            popover = nil
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        } else {
            if statusItem == nil { setupStatusItem() }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                self?.showPopover()
            }
        }
    }

    // MARK: - 菜单栏图标

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "KeyLink")
            button.target = self
            button.action = #selector(handleStatusClick)
            // 左右键都打开主界面（AppKit 默认只响应左键）
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        showPopover()
    }

    /// 打开主面板（已打开则不重复创建）
    private func showPopover() {
        if let popover, popover.isShown { return }
        guard let button = statusItem?.button else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        let hosting = NSHostingController(rootView: ContentView(model: model))
        // 规则列表已改为自绘 VStack，sizeThatFits 能返回真实内容高度，弹窗不再留大片空白
        let fitted = hosting.sizeThatFits(in: NSSize(width: 460, height: 1000))
        pop.contentSize = NSSize(width: 460, height: fitted.height)
        pop.contentViewController = hosting
        // 锚点略微上移，让弹窗箭头更贴近菜单栏图标（默认会在图标下方留出一段空白）
        var anchor = button.bounds
        anchor.origin.y += 6
        anchor.size.height -= 6
        pop.show(relativeTo: anchor, of: button, preferredEdge: .minY)
        // 菜单栏 App 弹出面板后默认不是 key window，控件会显示为未激活的灰色。
        // 主动将面板设为 key window，开关一弹出就是可交互的蓝色状态。
        pop.contentViewController?.view.window?.makeKey()
        self.popover = pop
    }

    /// 左右键都直接开/关主界面，不再有右键菜单
    @objc private func handleStatusClick() {
        togglePopover()
    }
}
