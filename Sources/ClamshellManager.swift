import Foundation
import IOKit
import IOKit.pwr_mgt

/// 合盖不休眠：通过 IOKit 电源管理接口设置内核的合盖睡眠位。
///
/// caffeinate / IOPMAssertion 只阻止空闲睡眠，拦不住合盖触发的睡眠；
/// 该开关直接关闭合盖这条睡眠路径：内核收到 1 禁用，0 恢复。
/// 该位是内核全局状态，不随进程退出自动清除，因此启动时按配置对齐、退出时复位，
/// 运行期间每秒重设一次防止被系统重置；调用失败会回滚配置开关。
/// 内核接口编号可能随 macOS 版本变化，失效时开关无效，不会崩溃。
final class ClamshellManager {

    /// 内核方法号：设置合盖睡眠禁用位。
    private let selector: UInt32 = 12

    /// 连续失败达到此次数即判定功能失效，回滚开关并停止轮询。
    private static let maxFailures = 3

    /// 状态变更收口到串行队列，避免主线程与看门狗之间的数据竞争。
    private let queue = DispatchQueue(label: "KeyLink.ClamshellManager", qos: .utility)

    /// 当前是否生效。配置以 AppConfig.clamshellNoSleep 为准，内核失败时回滚。
    private var isActive = false
    private var generation: UInt64 = 0
    private var consecutiveFailures = 0

    /// 内核调用失败时回调（切到主线程执行），让上层回滚开关，保持 UI 与实际一致。
    var onFailure: (() -> Void)?

    // MARK: - 生命周期

    /// 启动时无条件按配置对齐一次内核位，清掉上次进程异常退出留下的残留。
    func repair(enabled: Bool) {
        queue.sync {
            self.isActive = enabled
            self.consecutiveFailures = 0
            self.transition(to: enabled)
        }
    }

    /// 运行中切换开关：幂等，状态没变就不重复调用内核。
    func apply(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, self.isActive != enabled else { return }
            self.consecutiveFailures = 0
            self.transition(to: enabled)
        }
    }

    /// 退出时同步复位内核位（sync 保证进程退出前完成）。
    /// 崩溃/强杀时靠下次 repair 兜底。
    func shutdown() {
        queue.sync { [weak self] in
            guard let self, self.isActive else { return }
            self.isActive = false
            self.generation += 1   // 让在途看门狗链失效
            _ = self.callKernel(disable: false)
        }
    }

    // MARK: - 核心

    /// 调用方须在 queue 内。
    private func transition(to enabled: Bool) {
        generation += 1
        let myGeneration = generation
        isActive = enabled

        let ok = callKernel(disable: enabled)
        if !ok {
            fail()
            return
        }
        guard enabled else { return }
        scheduleWatchdog(generation: myGeneration)
    }

    /// 失败：停止轮询、让在途看门狗链失效、回调上层回滚。调用方须在 queue 内。
    private func fail() {
        isActive = false
        generation += 1
        consecutiveFailures = 0
        DispatchQueue.main.async { [weak self] in
            self?.onFailure?()
        }
    }

    /// 调用方须在 queue 内。
    private func scheduleWatchdog(generation: UInt64) {
        queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.isActive, generation == self.generation else { return }
            if self.callKernel(disable: true) {
                self.consecutiveFailures = 0
            } else {
                self.consecutiveFailures += 1
                NSLog("[KeyLink] 合盖不休眠：看门狗第 \(self.consecutiveFailures) 次失败")
                if self.consecutiveFailures >= Self.maxFailures {
                    self.fail()
                    return
                }
            }
            self.scheduleWatchdog(generation: generation)
        }
    }

    /// 设置内核合盖睡眠位。
    /// - parameter disable: true = 禁用（内核收到 1），false = 恢复（内核收到 0）
    /// - returns: 是否成功
    @discardableResult
    private func callKernel(disable: Bool) -> Bool {
        // 部署目标 macOS 13.0，kIOMainPortDefault 可用（macOS 12+ 引入）。
        let connect = IOPMFindPowerManagement(kIOMainPortDefault)
        guard connect != 0 else {
            NSLog("[KeyLink] 合盖不休眠：IOPMFindPowerManagement 失败")
            return false
        }
        defer { IOServiceClose(connect) }

        var value: UInt64 = disable ? 1 : 0
        let kr = withUnsafeMutablePointer(to: &value) {
            IOConnectCallScalarMethod(connect, selector, $0, 1, nil, nil)
        }
        guard kr == KERN_SUCCESS else {
            NSLog("[KeyLink] 合盖不休眠：IOConnectCallScalarMethod 失败 kr=\(kr)")
            return false
        }
        return true
    }
}
