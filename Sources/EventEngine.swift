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

    /// 普通规则在 keyDown 时按原始 keyCode 记下实际命中的动作，keyUp 时按同一 keyCode 配对收尾。
    /// 不能用 keyUp 的 event.flags 重新匹配规则：用户常先松修饰键再松主键（如先松 Shift 再松 Tab），
    /// 那时 flags 已不含组合修饰键，会匹配到别的规则或匹配不到，导致合成键只按下不抬起。
    private enum PressedAction {
        case combo(key: CGKeyCode, mods: ModifierMask)  // keyUp 时需补发抬起事件
        case consumed                                    // 无合成键，但 keyDown/keyUp 都要拦截
    }
    private var pressedKeys: [UInt16: PressedAction] = [:]

    /// 原生 Cmd+Tab 观察状态：内置键盘按系统切换器时，Tab 按下置位，Cmd 松开时触发恢复。
    /// 自己合成的事件在 handle() 开头已放行，不会污染这里。
    private var nativeCmdTabObserved = false

    /// 原生 Cmd+W 观察状态：最后一个窗口关闭后，若应用无可见窗口则切到上一个应用。
    private var nativeCmdWObserved = false

    /// 切走轮询的代际标记：每次启动新轮询链递增，旧链发现代际不符立即放弃。
    /// 防止快速连按 Cmd+W 时多条链同时存活、重复切走应用（跳过目标应用）。
    private var switchGeneration: UInt64 = 0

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
        pressedKeys.removeAll()
        nativeCmdTabObserved = false
        nativeCmdWObserved = false
        switchGeneration += 1  // 作废仍在等待的切走轮询链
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
        let kbType = event.getIntegerValueField(.keyboardEventKeyboardType)

        if verboseLogging {
            let t = type == .keyDown ? "down" : type == .keyUp ? "up  " : type == .flagsChanged ? "flag" : "othr"
            NSLog("[KeyLink] \(t) \(KeyName.name(of: key))(\(key)) mods=\(modifiers.rawValue) repeat=\(isRepeat)")
        }

        switch type {
        case .keyDown:
            return handleKeyDown(key: key, modifiers: modifiers, isRepeat: isRepeat, kbType: kbType, event: event)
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

        // 原生 Cmd+Tab / Cmd+W 收尾：Cmd 松开时，这两个序列才算真正完成。
        // 只在没有 held 规则激活时处理；合成事件在 handle() 入口已放行，不会走到这里。
        if heldRuleID == nil,
           let changedMod = modifier(forKeyCode: key),
           changedMod == .command,
           !modifiers.contains(.command) {
            if nativeCmdTabObserved {
                nativeCmdTabObserved = false
                // Cmd+Tab：切换器关闭、目标应用已激活，恢复它的最小化窗口。
                if config.autoRestoreMinimized { scheduleRestoreMinimizedWindows() }
            }
            if nativeCmdWObserved {
                nativeCmdWObserved = false
                // Cmd+W：等窗口关闭动画完成，若前台应用已无可见窗口则切到上一个应用。
                if config.switchAfterCloseAllWindows { scheduleSwitchFromWindowlessApp() }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleKeyDown(key: UInt16, modifiers: ModifierMask, isRepeat: Bool,
                               kbType: Int64, event: CGEvent) -> Unmanaged<CGEvent>? {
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

        guard let rule = config.rules.first(where: { $0.enabled && $0.matches(key: key, modifiers: modifiers, keyboardType: kbType) }) else {
            // 原生 Cmd+Tab：没被任何规则拦截，放行给系统切换器。记一笔，等 Cmd 松开
            // （切换真正生效）后恢复目标应用的最小化窗口，与 Alt+Tab 行为统一。
            // 被映射规则吃掉的 Cmd+Tab（如外接键盘→Ctrl+Tab）不会走到这里。
            if config.autoRestoreMinimized && key == KeyCode.tab && modifiers.contains(.command) {
                nativeCmdTabObserved = true
            }
            // 原生 Cmd+W：放行给应用关窗。之后 Cmd 松开时检查前台是否已无可见窗口。
            if config.switchAfterCloseAllWindows && key == KeyCode.w && modifiers.contains(.command) {
                nativeCmdWObserved = true
            }
            return Unmanaged.passUnretained(event)
        }

        switch rule.action {
        case .keyCombo(let k, let mods):
            pressedKeys[key] = .combo(key: k, mods: mods)
            postKey(k, down: true, flags: mods.cgFlags)
            return nil

        case .heldKeyCombo(let k, let mods):
            heldRuleID = rule.id
            postKey(KeyCode.command, down: true, flags: .maskCommand)
            postKey(k, down: true, flags: mods.cgFlags)
            return nil

        case .launchApp(let bundleID):
            pressedKeys[key] = .consumed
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
            pressedKeys[key] = .consumed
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

        // 按 keyDown 时记录的动作配对收尾。不能用此刻的 event.flags 重新匹配规则：
        // 用户常先松修饰键再松主键，那时 flags 已不含组合修饰键，会配错或配不到。
        if let action = pressedKeys.removeValue(forKey: key) {
            switch action {
            case .combo(let k, let mods):
                postKey(k, down: false, flags: mods.cgFlags)
            case .consumed:
                break
            }
            return nil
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

    /// Alt+Tab / 原生 Cmd+Tab 切换完成后，处理「切过去没窗口」的应用，复现原生 Option 技巧的效果。
    /// 参考 Command Reopen 开源项目的成熟做法：
    ///   1. 用 CGWindowList 判断目标应用有没有「可见窗口」（最小化/关闭都不算）。
    ///   2. 有最小化的窗口 → 用辅助功能 API 直接 unminimize（真机已验证有效）。
    ///   3. 完全没有窗口 → 发 reopen 请求（NSWorkspace.openApplication，
    ///      等价于点击 Dock 图标，应用自己决定恢复或新建默认窗口），不是 Cmd+N。
    ///      Cmd+W 关掉最后一个窗口的场景改由 scheduleSwitchFromWindowlessApp 切到上一个应用。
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

            // 一个窗口都没有 → 发 reopen 请求，让应用自己恢复/新建默认窗口。
            guard let appURL = app.bundleURL else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in }
        }
    }

    /// Cmd+W 关掉最后一个窗口后：若前台应用已无可见窗口，合成一次 Cmd+Tab「点一下」，
    /// 让它按系统 MRU 顺序切到上一个应用（就是手动按 Cmd+Tab 松开的效果）。
    /// 关窗有动画，固定延迟要么等太久要么太早误判；改为每 50ms 轮询，窗口一消失立刻切走。
    private func scheduleSwitchFromWindowlessApp() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let targetPID = pid_t(app.processIdentifier)
        let stepMs = 50
        let maxWaitMs = 500   // 兜底：动画极慢或应用特殊时不再等，避免无限轮询

        // 新链启动即作废旧链；捕获自己的代际，回调里不符就放弃。
        // 快速连按 Cmd+W 时只会让最后一条链切走，不会跳过目标应用。
        switchGeneration += 1
        let generation = switchGeneration

        func poll(_ elapsedMs: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(stepMs)) { [weak self] in
                guard let self, self.config.switchAfterCloseAllWindows else { return }
                guard generation == self.switchGeneration else { return }  // 已被更新的链作废
                // 期间用户自己切了应用 → 不再干预
                guard let current = NSWorkspace.shared.frontmostApplication,
                      pid_t(current.processIdentifier) == targetPID else { return }

                if Self.hasVisibleWindow(ownerPID: targetPID) {
                    // 还有可见窗口：要么关的不是最后一个，要么动画未完成。继续等，超时放弃。
                    if elapsedMs + stepMs < maxWaitMs { poll(elapsedMs + stepMs) }
                    return
                }

                // 窗口已消失 → 合成一次 Cmd+Tab 轻点切走，并作废其它所有存活链。
                // 事件带 syntheticMagic，入口即放行，不会被自己的规则/观察逻辑再次处理。
                self.switchGeneration += 1
                let cmdFlags: CGEventFlags = .maskCommand
                self.postKey(KeyCode.command, down: true, flags: cmdFlags)
                self.postKey(KeyCode.tab, down: true, flags: cmdFlags)
                self.postKey(KeyCode.tab, down: false, flags: cmdFlags)
                self.postKey(KeyCode.command, down: false, flags: [])
            }
        }
        poll(0)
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
