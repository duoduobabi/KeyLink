import Foundation
import CoreGraphics
import CoreFoundation
import ApplicationServices
import AppKit
import Darwin

/// Dock 私有函数：直接请求显示桌面。
/// 合成 F11 按键无法触发 Dock 级「显示桌面」（真机诊断 7 种方式全部无效），
/// 这个函数正是真实 F11 让 Dock 执行的同一个动作（Desktop Please 等开源项目同款做法）。
private let coreDockSendNotification: (@convention(c) (CFString, UnsafeMutableRawPointer?) -> Void)? = {
    guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
          let symbol = dlsym(handle, "CoreDockSendNotification") else { return nil }
    return unsafeBitCast(symbol, to: (@convention(c) (CFString, UnsafeMutableRawPointer?) -> Void).self)
}()

private func showDesktop() {
    coreDockSendNotification?("com.apple.showdesktop.awake" as CFString, nil)
}

/// 事件引擎：安装 CGEventTap，按规则拦截按键并合成目标事件。
/// 回调运行在主线程 run loop，只做纯匹配与事件转发，不做 IO/UI。
final class EventEngine {

    // 自己注入的事件带这个标记，避免被自己的 tap 再次处理
    private let syntheticMagic: Int64 = 0x4B45494C // "KEL"

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var config: AppConfig

    /// heldKeyCombo 的状态：当前哪一个规则正在"按住"
    private var heldRuleID: String?

    /// 调试日志开关
    var verboseLogging = false

    init(config: AppConfig) {
        self.config = config
    }

    func updateConfig(_ newConfig: AppConfig) {
        config = newConfig
    }

    // MARK: - 权限

    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    // MARK: - 生命周期

    func start() -> Bool {
        guard Self.isTrusted() else { return false }
        if let tap {
            // 兜底：tap 已创建但可能被系统禁用（睡眠唤醒/锁屏偶发），这里重新启用。
            // 面板每次弹出都会调 start()，因此即使回调通知丢失也能在下次打开时恢复。
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return true
        }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
                              | (1 << CGEventType.keyUp.rawValue)
                              | (1 << CGEventType.flagsChanged.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let newTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<EventEngine>.fromOpaque(refcon).takeUnretainedValue()
                return engine.handle(type: type, event: event)
            },
            userInfo: selfPtr
        ) else { return false }

        tap = newTap
        let source = CFMachPortCreateRunLoopSource(nil, newTap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        heldRuleID = nil
    }

    // MARK: - 事件处理

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // 系统在极端情况下会禁用 tap（回调堆积超时、睡眠唤醒等），并发来这两种事件。
        // 若不重新启用，所有按键监听会静默停止，而面板仍显示"映射运行中"。
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return nil
        }

        // 自己注入的事件直接放行
        if event.getIntegerValueField(.eventSourceUserData) == syntheticMagic {
            return Unmanaged.passUnretained(event)
        }

        let key = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let modifiers = ModifierMask.from(flags)

        if verboseLogging {
            let t = type == .keyDown ? "down" : type == .keyUp ? "up  " : type == .flagsChanged ? "flag" : "othr"
            NSLog("[KeyLink] \(t) \(KeyName.name(of: key))(\(key)) mods=\(modifiers.rawValue) repeat=\(isRepeat)")
        }

        switch type {
        case .keyDown:
            return handleKeyDown(key: key, modifiers: modifiers, isRepeat: isRepeat, event: event)
        case .keyUp:
            return handleKeyUp(key: key, event: event)
        case .flagsChanged:
            return handleFlagsChanged(key: key, modifiers: modifiers, event: event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// 把修饰键的 keyCode 映射到对应的 ModifierMask
    private func modifier(forKeyCode key: UInt16) -> ModifierMask? {
        switch key {
        case 54, 55: return .command   // 左右 Cmd
        case 59, 62: return .control   // 左右 Ctrl
        case 58, 61: return .option    // 左右 Option
        case 56, 60: return .shift     // 左右 Shift
        default: return nil
        }
    }

    /// 修饰键松开时，若正好有 held 规则在激活，立即收尾。
    /// 真实按键顺序常见为「先松 Option，再松 Tab」，若等 Tab 的 keyUp 才释放 Cmd，
    /// 切换器会在 Option 松开那一刻判定组合结束，表现为「闪一下就消失」。
    private func handleFlagsChanged(key: UInt16, modifiers: ModifierMask,
                                    event: CGEvent) -> Unmanaged<CGEvent>? {
        if let heldID = heldRuleID,
           let rule = config.rules.first(where: { $0.id == heldID && $0.enabled }),
           case .heldKeyCombo(let k, let mods) = rule.action,
           let changedMod = modifier(forKeyCode: key),
           rule.requiredModifiers.contains(changedMod),
           !modifiers.contains(changedMod) {
            // 触发修饰键已松开 → 释放目标组合并结束 held 状态
            let shouldRestore = config.autoRestoreMinimized && heldID == "alt-tab"
            postKey(k, down: false, flags: mods.cgFlags)
            postKey(KeyCode.command, down: false, flags: [])
            heldRuleID = nil

            // 合成 Option 时序在真机无效（用户实测），改用辅助功能 API 直接恢复窗口：
            // Cmd 松开后切换才生效，等一小会儿让前台应用切换完成，再恢复它的最小化窗口。
            if shouldRestore {
                scheduleRestoreMinimizedWindows()
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleKeyDown(key: UInt16, modifiers: ModifierMask, isRepeat: Bool,
                               event: CGEvent) -> Unmanaged<CGEvent>? {
        // 若当前有 held 规则激活，同一 key 的再次按下（无论是自动重复还是用户连点）
        // 都只推进循环切换，不重复按下 Cmd
        if let heldID = heldRuleID,
           let rule = config.rules.first(where: { $0.id == heldID && $0.enabled }),
           key == rule.keyCode {
            if case .heldKeyCombo(let k, let mods) = rule.action {
                postKey(k, down: true, flags: mods.cgFlags)
            }
            return nil
        }

        guard let rule = config.rules.first(where: { $0.enabled && $0.matches(key: key, modifiers: modifiers) }) else {
            return Unmanaged.passUnretained(event)
        }

        switch rule.action {
        case .keyCombo(let k, let mods):
            postKey(k, down: true, flags: mods.cgFlags)
            return nil

        case .heldKeyCombo(let k, let mods):
            heldRuleID = rule.id
            postKey(KeyCode.command, down: true, flags: .maskCommand)
            postKey(k, down: true, flags: mods.cgFlags)
            return nil

        case .launchApp(let bundleID):
            launchApp(bundleID: bundleID)
            return nil

        case .delayedKeyCombo(let k, let mods, let delayMs):
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                self?.postKey(k, down: true, flags: mods.cgFlags)
                self?.postKey(k, down: false, flags: mods.cgFlags)
            }
            return nil

        case .showDesktop:
            // Dock 级动作：直接通知 Dock，不合成任何按键。
            showDesktop()
            return nil
        }
    }

    private func handleKeyUp(key: UInt16, event: CGEvent) -> Unmanaged<CGEvent>? {
        if let heldID = heldRuleID,
           let rule = config.rules.first(where: { $0.id == heldID && $0.enabled }),
           key == rule.keyCode {
            if case .heldKeyCombo(let k, let mods) = rule.action {
                // 只抬起 Tab，Cmd 继续按住，切换器保持显示；
                // Cmd 的释放交给 Option 松开的 flagsChanged 处理
                postKey(k, down: false, flags: mods.cgFlags)
            }
            return nil
        }

        // 普通组合键：需要补一个抬起事件，否则目标应用会认为键一直按着
        let modifiers = ModifierMask.from(event.flags)
        if let rule = config.rules.first(where: { $0.enabled && $0.matches(key: key, modifiers: modifiers) }) {
            switch rule.action {
            case .keyCombo(let k, let mods):
                postKey(k, down: false, flags: mods.cgFlags)
                return nil
            case .launchApp, .showDesktop:
                return nil
            default:
                break
            }
        }

        return Unmanaged.passUnretained(event)
    }

    // MARK: - 注入

    private func postKey(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: syntheticMagic)
        e.post(tap: .cghidEventTap)
    }

    /// Alt+Tab 切换完成后，处理「切过去没窗口」的应用，复现原生 Option 技巧的效果。
    /// 参考 Command Reopen 开源项目的成熟做法：
    ///   1. 用 CGWindowList 判断目标应用有没有「可见窗口」（最小化/关闭都不算）。
    ///   2. 有最小化的窗口 → 用辅助功能 API 直接 unminimize（真机已验证有效）。
    ///   3. 完全没有窗口（Cmd+W 关光）→ 发 reopen 请求（NSWorkspace.openApplication，
    ///      等价于点击 Dock 图标，应用自己决定恢复或新建默认窗口），不是 Cmd+N。
    private func scheduleRestoreMinimizedWindows() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.config.autoRestoreMinimized else { return }
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            let pid = pid_t(app.processIdentifier)

            // 已有可见窗口 → 什么都不做
            if Self.hasVisibleWindow(ownerPID: pid) { return }

            // 先看有没有最小化的窗口可以恢复
            let axApp = AXUIElementCreateApplication(pid)
            var windowsRef: CFTypeRef?
            let readOK = AXUIElementCopyAttributeValue(
                axApp, kAXWindowsAttribute as CFString, &windowsRef
            ) == .success
            let windows = readOK ? (windowsRef as? [AXUIElement] ?? []) : []

            var restored = 0
            for window in windows {
                var minimizedRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(
                    window, kAXMinimizedAttribute as CFString, &minimizedRef
                ) == .success, let minimized = minimizedRef as? Bool, minimized else { continue }
                if AXUIElementSetAttributeValue(
                    window, kAXMinimizedAttribute as CFString, kCFBooleanFalse
                ) == .success { restored += 1 }
            }
            if restored > 0 { return }

            // 一个窗口都没有（Cmd+W 关光）→ 发 reopen 请求
            guard let appURL = app.bundleURL else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in }
        }
    }

    /// 目标应用是否有「可见窗口」：屏幕上、alpha>0、layer==0、尺寸≥32。
    /// 最小化的窗口虽然存在于 AX 里，但不在屏幕上，因此算作无可见窗口。
    private static func hasVisibleWindow(ownerPID: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }

        for info in list {
            guard let pidNumber = info[kCGWindowOwnerPID as String] as? NSNumber,
                  pid_t(pidNumber.int32Value) == ownerPID else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard alpha > 0 else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else { continue }
            var bounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds),
                  bounds.width >= 32, bounds.height >= 32 else { continue }
            return true
        }
        return false
    }

    private func launchApp(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSLog("[KeyLink] 找不到应用: \(bundleID)")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { NSLog("[KeyLink] 启动失败 \(bundleID): \(error)") }
        }
    }
}
