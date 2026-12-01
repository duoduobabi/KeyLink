import Foundation
import CoreGraphics

// MARK: - 修饰键位掩码（规则内部用，避免依赖 CGEventFlags 的 Codable）

struct ModifierMask: OptionSet, Codable, Hashable {
    let rawValue: UInt

    static let command = ModifierMask(rawValue: 1 << 0)
    static let control = ModifierMask(rawValue: 1 << 1)
    static let option  = ModifierMask(rawValue: 1 << 2)
    static let shift   = ModifierMask(rawValue: 1 << 3)
    static let fn      = ModifierMask(rawValue: 1 << 4)

    var cgFlags: CGEventFlags {
        var f = CGEventFlags()
        if contains(.command) { f.insert(.maskCommand) }
        if contains(.control) { f.insert(.maskControl) }
        if contains(.option)  { f.insert(.maskAlternate) }
        if contains(.shift)   { f.insert(.maskShift) }
        if contains(.fn)      { f.insert(.maskSecondaryFn) }
        return f
    }

    static func from(_ flags: CGEventFlags) -> ModifierMask {
        var m = ModifierMask()
        if flags.contains(.maskCommand)    { m.insert(.command) }
        if flags.contains(.maskControl)    { m.insert(.control) }
        if flags.contains(.maskAlternate)  { m.insert(.option) }
        if flags.contains(.maskShift)      { m.insert(.shift) }
        if flags.contains(.maskSecondaryFn){ m.insert(.fn) }
        return m
    }

    var display: String {
        var parts: [String] = []
        if contains(.control) { parts.append("⌃") }
        if contains(.option)  { parts.append("⌥") }
        if contains(.shift)   { parts.append("⇧") }
        if contains(.command) { parts.append("⌘") }
        if contains(.fn)      { parts.append("fn") }
        return parts.joined()
    }
}

// MARK: - 动作

enum RuleAction: Codable, Hashable {
    /// 合成另一个组合键（按下+抬起成对）
    case keyCombo(keyCode: UInt16, modifiers: ModifierMask)
    /// 按住类组合键，例如 Alt+Tab 需要持续按住 Cmd 循环切换
    case heldKeyCombo(keyCode: UInt16, modifiers: ModifierMask)
    /// 直接启动 App，比合成按键稳定
    case launchApp(bundleID: String)
    /// 延后合成一组按键（用于让 App 有激活时间）
    case delayedKeyCombo(keyCode: UInt16, modifiers: ModifierMask, delayMs: Int)
    /// 直接请求 Dock 显示桌面（合成 F11 无法触发 Dock 级快捷键）
    case showDesktop
}

// MARK: - 规则

struct KeyRule: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    /// 触发键的虚拟键码
    let keyCode: UInt16
    /// 触发时必须按住的修饰键（精确匹配）
    let requiredModifiers: ModifierMask
    /// 触发时必须没有的修饰键（防止 Cmd+Opt+Tab 之类误触发）
    let excludedModifiers: ModifierMask
    let action: RuleAction
    var enabled: Bool
    /// 限定触发键盘的 keyboardType（CGEvent 的 keyboardEventKeyboardType）。
    /// nil 表示不限键盘；40 = 外接 USB 键盘（实测本机外接键盘为 40，内置为 58）。
    /// 用于「Cmd+Tab 仅在外部键盘生效」这类需求，避免影响内置键盘的原生行为。
    var keyboardType: Int64?

    enum CodingKeys: String, CodingKey {
        case id, name, detail, keyCode, requiredModifiers, excludedModifiers, action, enabled
        case keyboardType
    }

    init(id: String, name: String, detail: String, keyCode: UInt16,
         requiredModifiers: ModifierMask, excludedModifiers: ModifierMask,
         action: RuleAction, enabled: Bool, keyboardType: Int64? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
        self.keyCode = keyCode
        self.requiredModifiers = requiredModifiers
        self.excludedModifiers = excludedModifiers
        self.action = action
        self.enabled = enabled
        self.keyboardType = keyboardType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        detail = try c.decode(String.self, forKey: .detail)
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        requiredModifiers = try c.decode(ModifierMask.self, forKey: .requiredModifiers)
        excludedModifiers = try c.decode(ModifierMask.self, forKey: .excludedModifiers)
        action = try c.decode(RuleAction.self, forKey: .action)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        keyboardType = try c.decodeIfPresent(Int64.self, forKey: .keyboardType)
    }

    func matches(key: UInt16, modifiers: ModifierMask, keyboardType: Int64? = nil) -> Bool {
        guard key == keyCode else { return false }
        guard requiredModifiers.isSubset(of: modifiers) else { return false }
        guard excludedModifiers.intersection(modifiers).isEmpty else { return false }
        if let required = self.keyboardType, required != keyboardType { return false }
        return true
    }
}

// MARK: - 语言

/// 界面语言：system = 中文系统显示简体中文，其它系统一律英文。
enum AppLanguage: String, Codable {
    case system
    case simplifiedChinese
    case traditionalChinese
    case english
}

// MARK: - 配置

struct AppConfig: Codable {
    var rules: [KeyRule]
    var language: AppLanguage = .system
    var launchAtLogin: Bool = false
    var showModifierGuideDone: Bool = false
    /// Alt+Tab 切到「窗口被最小化」的应用时，自动恢复其窗口。
    /// 等价于 macOS 原生「按住 Option 再松开 Cmd」的技巧。
    var autoRestoreMinimized: Bool = true
    /// Cmd+W 关掉应用最后一个窗口后，自动切到上一个应用。
    var switchAfterCloseAllWindows: Bool = true
    /// 合盖不休眠：禁用内核的合盖睡眠路径，建议接电源时使用。
    var clamshellNoSleep: Bool = false

    // MARK: 鼠标滚轮
    /// 垂直滚动方向反转（仅鼠标滚轮，触控板不受影响）
    var reverseVerticalScroll: Bool = true
    /// 平滑滚动：把滚轮事件插值成一连串小增量，接近触控板手感
    var smoothScroll: Bool = true

    enum CodingKeys: String, CodingKey {
        case rules, language, launchAtLogin, showModifierGuideDone, autoRestoreMinimized
        case switchAfterCloseAllWindows, clamshellNoSleep
        case reverseVerticalScroll, smoothScroll
    }

    init(rules: [KeyRule], language: AppLanguage = .system, launchAtLogin: Bool = false,
         showModifierGuideDone: Bool = false, autoRestoreMinimized: Bool = true,
         switchAfterCloseAllWindows: Bool = true, clamshellNoSleep: Bool = false,
         reverseVerticalScroll: Bool = true, smoothScroll: Bool = true) {
        self.rules = rules
        self.language = language
        self.launchAtLogin = launchAtLogin
        self.showModifierGuideDone = showModifierGuideDone
        self.autoRestoreMinimized = autoRestoreMinimized
        self.switchAfterCloseAllWindows = switchAfterCloseAllWindows
        self.clamshellNoSleep = clamshellNoSleep
        self.reverseVerticalScroll = reverseVerticalScroll
        self.smoothScroll = smoothScroll
    }

    /// 自定义解码：老配置文件缺少新字段时用默认值，避免解析失败导致用户设置丢失。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = try c.decode([KeyRule].self, forKey: .rules)
        // 兼容老配置：原先只有 chinese / english / system，chinese 一律视为简体中文
        if let raw = try c.decodeIfPresent(String.self, forKey: .language) {
            language = raw == "chinese" ? .simplifiedChinese
                       : (AppLanguage(rawValue: raw) ?? .system)
        } else {
            language = .system
        }
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        showModifierGuideDone = try c.decodeIfPresent(Bool.self, forKey: .showModifierGuideDone) ?? false
        autoRestoreMinimized = try c.decodeIfPresent(Bool.self, forKey: .autoRestoreMinimized) ?? true
        switchAfterCloseAllWindows = try c.decodeIfPresent(Bool.self, forKey: .switchAfterCloseAllWindows) ?? true
        clamshellNoSleep = try c.decodeIfPresent(Bool.self, forKey: .clamshellNoSleep) ?? false
        reverseVerticalScroll = try c.decodeIfPresent(Bool.self, forKey: .reverseVerticalScroll) ?? true
        smoothScroll = try c.decodeIfPresent(Bool.self, forKey: .smoothScroll) ?? true
    }
}

// MARK: - 虚拟键码常量

enum KeyCode {
    static let a: UInt16 = 0
    static let grave: UInt16 = 10          // ` / ~ 键（kVK_ANSI_Grave，美式键盘）
    static let graveAlt: UInt16 = 50       // 部分键盘（如雷柏）反引号键实际发出的 keyCode，实测确认
    static let d: UInt16 = 2
    static let c: UInt16 = 8
    static let e: UInt16 = 14
    static let r: UInt16 = 15
    static let w: UInt16 = 13
    static let tab: UInt16 = 48
    static let esc: UInt16 = 53
    static let command: UInt16 = 55
    static let shift: UInt16 = 56
    static let option: UInt16 = 58
    static let control: UInt16 = 59
    static let f4: UInt16 = 118
    static let f5: UInt16 = 96
    static let f11: UInt16 = 67
    static let f13: UInt16 = 105          // Windows 键盘 PrintScreen 常映射为此键
    static let home: UInt16 = 115
    static let end: UInt16 = 119
    static let pageUp: UInt16 = 116
    static let pageDown: UInt16 = 121
    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
}
