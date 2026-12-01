import Foundation

enum Presets {
    /// 内置 Windows 常用规则。
    /// 注意：所有 keyCode/modifiers 都是「系统修饰键交换后」CGEventTap 看到的逻辑值。
    /// 例如物理 Win 键交换后是 Control，物理 Ctrl 键交换后是 Command。
    static let rules: [KeyRule] = [
        // Alt+Tab → Cmd+Tab（按住可循环）
        KeyRule(
            id: "alt-tab",
            name: "Alt + Tab",
            detail: "切换应用（按住可循环）",
            keyCode: KeyCode.tab,
            requiredModifiers: .option,
            excludedModifiers: [.command, .control, .shift],
            action: .heldKeyCombo(keyCode: KeyCode.tab, modifiers: .command),
            enabled: true
        ),
        // Alt+` → Cmd+`（macOS 原生：循环切换当前应用的窗口）
        // 必须用 heldKeyCombo：Cmd+` 与 Cmd+Tab 同属 WindowServer 全局快捷键，
        // 它依据 Cmd 修饰键的真实按下状态触发，仅在事件里带 maskCommand 不生效。
        KeyRule(
            id: "alt-grave",
            name: "Alt + `",
            detail: "切换当前应用的窗口（按住可循环）",
            // 触发与合成都用实测键码 50：这台键盘的反引号报告为 50（ISO Section 键位），
            // Cmd+50 才是本机系统识别的「Cmd+` 循环窗口」。
            keyCode: KeyCode.graveAlt,
            requiredModifiers: .option,
            excludedModifiers: [.command, .control, .shift],
            action: .heldKeyCombo(keyCode: KeyCode.graveAlt, modifiers: .command),
            enabled: true
        ),
        // Cmd+Tab → Ctrl+Tab（仅外接键盘）
        // Windows 习惯：Ctrl+Tab 在浏览器/IDE 里切换标签页。但本机系统已把
        // Ctrl/Command 交换，物理 Ctrl+Tab 到 App 里变成 Cmd+Tab（系统应用切换器）。
        // 这里把外接键盘的 Cmd+Tab 改回 Ctrl+Tab，恢复切标签页行为。
        // keyboardType=40 限定只在外接 USB 键盘生效，内置键盘(58)保持原生 Cmd+Tab 切应用。
        KeyRule(
            id: "cmd-tab-to-ctrl-tab",
            name: "Cmd + Tab",
            detail: "外接键盘切换标签页（内置键盘不受影响）",
            keyCode: KeyCode.tab,
            requiredModifiers: .command,
            excludedModifiers: [.control, .option, .shift],
            action: .keyCombo(keyCode: KeyCode.tab, modifiers: .control),
            enabled: true,
            keyboardType: 40
        ),
        // Cmd+Shift+Tab → Ctrl+Shift+Tab（仅外接键盘）
        // Windows 习惯：Ctrl+Shift+Tab 反向切换标签页。系统交换修饰键后，
        // 物理 Ctrl+Shift+Tab 变成 Cmd+Shift+Tab（反向切应用），这里改回 Ctrl+Shift+Tab。
        KeyRule(
            id: "cmd-shift-tab-to-ctrl-shift-tab",
            name: "Cmd + Shift + Tab",
            detail: "外接键盘反向切换标签页（内置键盘不受影响）",
            keyCode: KeyCode.tab,
            requiredModifiers: [.command, .shift],
            excludedModifiers: [.control, .option],
            action: .keyCombo(keyCode: KeyCode.tab, modifiers: [.control, .shift]),
            enabled: true,
            keyboardType: 40
        ),
        // Cmd+Option+Tab → Ctrl+Shift+Tab（仅外接键盘）
        KeyRule(
            id: "cmd-option-tab-to-ctrl-shift-tab",
            name: "Cmd + Option + Tab",
            detail: "外接键盘反向切换标签页（内置键盘不受影响）",
            keyCode: KeyCode.tab,
            requiredModifiers: [.command, .option],
            excludedModifiers: [.control, .shift],
            action: .keyCombo(keyCode: KeyCode.tab, modifiers: [.control, .shift]),
            enabled: true,
            keyboardType: 40
        ),
        // PrintScreen → Cmd+Shift+3 截图
        KeyRule(
            id: "printscreen",
            name: "PrintScreen",
            detail: "全屏截图保存到桌面",
            keyCode: KeyCode.f13,
            requiredModifiers: [],
            excludedModifiers: [.command, .control, .option, .shift],
            action: .keyCombo(keyCode: 20, modifiers: [.command, .shift]), // keyCode 20 = 3
            enabled: true
        ),
        // 物理 Win+E → 逻辑 Ctrl+E → 启动 Finder
        KeyRule(
            id: "win-e",
            name: "Win + E",
            detail: "打开 Finder（物理 Win 键交换后是 Ctrl）",
            keyCode: KeyCode.e,
            requiredModifiers: .control,
            excludedModifiers: [.command, .option, .shift],
            action: .launchApp(bundleID: "com.apple.finder"),
            enabled: true
        ),
        // 物理 Win+D → 逻辑 Ctrl+D → 显示桌面
        // 显示桌面是 Dock 级动作，不是键盘事件：真机诊断证明 7 种 F11/Fn 合成方式全部无效。
        // 唯一可靠方式是直接调 Dock 私有函数 CoreDockSendNotification("com.apple.showdesktop.awake")，
        // 与真实 F11 让 Dock 执行的请求完全相同（Desktop Please / openlogi-inject 同款做法）。
        KeyRule(
            id: "win-d",
            name: "Win + D",
            detail: "显示桌面（再按一次恢复）",
            keyCode: KeyCode.d,
            requiredModifiers: .control,
            excludedModifiers: [.command, .option, .shift],
            action: .showDesktop,
            enabled: true
        ),
        // 物理 Ctrl+Shift+Esc → 逻辑 Cmd+Shift+Esc → 活动监视器
        KeyRule(
            id: "ctrl-shift-esc",
            name: "Ctrl + Shift + Esc",
            detail: "打开活动监视器（任务管理器）",
            keyCode: KeyCode.esc,
            requiredModifiers: [.command, .shift],
            excludedModifiers: [.control, .option],
            action: .launchApp(bundleID: "com.apple.ActivityMonitor"),
            enabled: true
        ),
    ]
}

enum KeyName {
    private static let map: [UInt16: String] = [
        0: "A", 2: "D", 8: "C", 10: "`", 13: "W", 14: "E", 15: "R", 50: "`#50",
        20: "3", 48: "Tab", 53: "Esc", 55: "Cmd", 56: "Shift", 58: "Opt", 59: "Ctrl",
        67: "F11", 96: "F5", 105: "F13/PrtSc", 115: "Home", 118: "F4", 119: "End",
        116: "PgUp", 121: "PgDn", 123: "←", 124: "→"
    ]
    static func name(of keyCode: UInt16) -> String {
        map[keyCode] ?? "#\(keyCode)"
    }
}
