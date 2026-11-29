import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

/// 鼠标滚轮处理：垂直方向反转 + 平滑滚动。
/// 设计参考 Mos(Caldis/Mos) 的实现原理，用 Swift 独立重写简化版。
/// 只处理鼠标滚轮；触控板事件（带 phase/count 特征）原样放行，不干扰 macOS 原生手感。
final class ScrollEngine {

    // 自己合成的滚动事件标记，避免被自己的 tap 再次处理
    private let syntheticMarker: Int64 = 0x4B4C5343 // "KLSC"

    // 固定参数（参考 Mos 默认值，手感接近）
    private let step: Double = 33.6        // 单次滚轮事件的最小位移，避免过慢
    private let speed: Double = 2.7        // 增益
    private let transition: Double = 0.085 // 每帧逼近剩余距离的比例（60fps 下时间常数约 0.2s）
    private let deadZone: Double = 1.0     // 收敛阈值（像素）

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var timer: DispatchSourceTimer?

    // 平滑滚动状态（全部在主线程访问，无需加锁）
    private var buffer: Double = 0
    private var current: Double = 0
    private var targetPID: pid_t = 0
    // 平滑帧的事件模板：必须克隆原始滚轮事件，保留设备/行增量等字段，
    // 否则目标应用会忽略新建的空事件（表现为吞掉滚动但没有任何效果）。
    private var eventTemplate: CGEvent?

    private var config: AppConfig

    init(config: AppConfig) {
        self.config = config
    }

    func updateConfig(_ newConfig: AppConfig) {
        let wasSmooth = config.smoothScroll
        config = newConfig
        // 平滑开关被关掉时，立刻收尾，避免残留帧继续投递
        if wasSmooth && !newConfig.smoothScroll {
            stopTimer()
        }
    }

    // MARK: - 生命周期

    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let newTap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<ScrollEngine>.fromOpaque(refcon).takeUnretainedValue()
                // tap 被系统禁用时重新启用，避免滚动处理静默失效
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    engine.reenable()
                    return Unmanaged.passUnretained(event)
                }
                return engine.handle(event)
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
        stopTimer()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
        buffer = 0
        current = 0
        eventTemplate = nil
    }

    private func reenable() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    // MARK: - 事件处理

    private func handle(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // 自己合成的事件直接放行
        if event.getIntegerValueField(.eventSourceUserData) == syntheticMarker {
            return Unmanaged.passUnretained(event)
        }

        // 触控板原样放行：Magic Mouse 与触控板特征一致，也会被跳过（与 Mos 相同的局限）
        if Self.isTrackpad(event) {
            return Unmanaged.passUnretained(event)
        }

        let y = Self.deltaY(event)
        guard y != 0 else { return Unmanaged.passUnretained(event) }

        let pid = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        let reversed = config.reverseVerticalScroll

        // 某些场景不适合平滑：
        // 1. 按住 Command：用户要的是瞬时响应（比如缩放），平滑会拖慢。
        // 2. Launchpad：翻页式界面需要一次较大的位移才翻页，平滑拆成几十个小帧后
        //    要攒够多帧才翻页，表现为「滚一下先卡半天才切过去」。
        // 这些场景直接按原始滚轮响应（反转仍生效），并停掉可能还在跑的平滑动画。
        let launchpad = Self.isLaunchpad(event)
        let skipSmooth = event.flags.contains(.maskCommand) || launchpad
        // 诊断：记录滚动事件的目标进程与是否命中 Launchpad 豁免
        Self.logScrollTarget(pid: pid, launchpad: launchpad)
        if skipSmooth { stopTimer() }

        if config.smoothScroll && !skipSmooth {
            // 吞掉原事件，改由逐帧合成的小增量事件驱动滚动。
            // 先克隆一份已应用反转的事件作为模板：行增量/fixed 增量的方向也要跟着反转，
            // 否则只认行增量的应用会滚反方向。
            let template = event.copy() ?? event
            if reversed { Self.reverseY(template) }
            accumulate(y: reversed ? -y : y, pid: pid, template: template)
            startTimerIfNeeded()
            return nil
        }

        // 直接反转：三个字段同时取负，行增量必须最先写
        if reversed { Self.reverseY(event) }
        return Unmanaged.passUnretained(event)
    }

    /// Launchpad 是否处于激活状态（即滚动事件的目标是 Dock）。
    /// 参考 Mos 的做法：macOS 10.15+ 的 Launchpad 依附在 Dock 进程里，事件目标 PID
    /// 属于 Dock，而不是独立的 Launchpad.app。用 bundle id 判断会漏掉。
    private static let dockExecutablePath = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
    private static var launchpadCache = false
    private static var launchpadCacheTime: TimeInterval = 0

    private static func isLaunchpad(_ event: CGEvent) -> Bool {
        // macOS 26+ 的 Launchpad 已无分页，平滑是预期行为，不豁免
        if #available(macOS 26.0, *) { return false }
        // 1 秒内复用判断结果，避免每个滚动事件都遍历运行应用
        let now = Date().timeIntervalSince1970
        if now - launchpadCacheTime < 1.0 { return launchpadCache }

        var active = false
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier == pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        }), running.executableURL?.path == dockExecutablePath {
            active = true
        }
        launchpadCache = active
        launchpadCacheTime = now
        return active
    }

    /// 把最近一次滚动的目标进程写到诊断文件，便于确认 Launchpad 豁免是否命中。
    private static func logScrollTarget(pid: pid_t, launchpad: Bool) {
        let app = NSWorkspace.shared.runningApplications.first { $0.processIdentifier == pid }
        let name = app?.localizedName ?? "?"
        let path = app?.executableURL?.path ?? "?"
        let line = "pid=\(pid) name=\(name) path=\(path) launchpad=\(launchpad)\n"
        let file = NSHomeDirectory() + "/Library/Application Support/KeyLink/scroll-debug.log"
        if let handle = FileHandle(forWritingAtPath: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            handle.closeFile()
        } else {
            try? line.write(toFile: file, atomically: true, encoding: .utf8)
        }
    }

    /// 触控板判定：momentumPhase / scrollPhase / scrollCount 任一非 0 即为触控板手势
    private static func isTrackpad(_ event: CGEvent) -> Bool {
        if event.getDoubleValueField(.scrollWheelEventMomentumPhase) != 0 { return true }
        if event.getDoubleValueField(.scrollWheelEventScrollPhase) != 0 { return true }
        if event.getDoubleValueField(.scrollWheelEventScrollCount) != 0 { return true }
        return false
    }

    /// 取值优先级：Point > FixedPt > Delta（像素精度最高）
    private static func deltaY(_ event: CGEvent) -> Double {
        let pt = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        if pt != 0 { return pt }
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        if fixed != 0 { return fixed }
        return Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
    }

    private static func reverseY(_ event: CGEvent) {
        let line = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let point = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        // 行增量必须最先写：系统会按 1 行 = 8 像素自动重算定点/像素增量
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -line)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: -point)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
    }

    // MARK: - 平滑滚动

    private func accumulate(y: Double, pid: pid_t, template: CGEvent) {
        targetPID = pid
        eventTemplate = template
        // 过小的位移抬升到统一幅度，保证手感一致
        let ny = abs(y) < step ? (y >= 0 ? step : -step) : y
        let sy = ny * speed
        // 同向累加，反向重置缓冲与当前位置
        if sy * buffer > 0 { buffer += sy } else { buffer = sy; current = 0 }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        buffer = 0
        current = 0
        eventTemplate = nil
    }

    private func tick() {
        let remaining = buffer - current
        // 按剩余距离判断收敛（不是单帧增量）：单帧 < 1px 时残差仍有约 12px，
        // 那样提前停表会造成末尾顿挫。这里与 Mos 一致，收敛到 1px 内才停。
        if abs(remaining) < deadZone {
            stopTimer()
            return
        }
        let fy = remaining * transition
        current += fy
        postScroll(y: fy)
    }

    private func postScroll(y: Double) {
        // 克隆原始滚轮事件作为模板：保留设备信息、行增量等字段，
        // 只覆盖像素增量。新建的空 CGEvent 很多应用会直接忽略。
        guard let event = eventTemplate?.copy() else { return }
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
        event.setDoubleValueField(.scrollWheelEventIsContinuous, value: 1.0)
        event.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        // 直投目标进程，不经过自己的 tap 链路，从根本上避免重入
        event.postToPid(targetPID)
    }
}
