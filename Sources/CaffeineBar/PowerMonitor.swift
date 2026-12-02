import Combine
import Foundation
import IOKit.ps

/// 电源状态监测：判断当前是否在使用电池供电。
///
/// 背景：caffeinate 的 `-s` 断言只在接入交流电时生效，电池供电时系统仍可能因为
/// 电量策略进入睡眠，因此面板需要在电池供电时给出「拦截可能受限」的提示。
@MainActor
final class PowerMonitor: ObservableObject {
    static let shared = PowerMonitor()

    /// 是否正在使用电池（或 UPS 等受限电源）。
    @Published private(set) var isOnBattery: Bool = false

    private var runLoopSource: CFRunLoopSource?
    private var isObserving = false

    private init() {
        refresh()
        startObserving()
    }

    /// 面板文案。
    var hintText: String {
        if isOnBattery {
            return "当前为电池供电，系统休眠拦截可能受限"
        }
        return "当前为外接电源，休眠拦截正常生效"
    }

    /// 重新读取一次电源状态。可安全重复调用。
    func refresh() {
        isOnBattery = Self.isRunningOnLimitedPower()
    }

    /// 订阅 IOKit 电源变更通知，插拔电源时立即刷新。
    func startObserving() {
        guard !isObserving else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource(
            caffeineBarPowerSourceDidChange,
            context
        )?.takeRetainedValue() else {
            // 拿不到通知源时退化为「打开面板时刷新」，功能不受影响。
            return
        }
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        isObserving = true
    }

    /// 文件私有回调的入口：由 C 回调层转发到这里。
    fileprivate func handleExternalPowerSourceChange() {
        refresh()
    }

    // MARK: - IOKit 查询

    /// IOKit 返回值（见 IOPowerSources.h 的 kIOPMACPowerKey / kIOPMBatteryPowerKey / kIOPMUPSPowerKey）。
    private enum ProvidingSource {
        static let acPower = "AC Power"
        static let batteryPower = "Battery Power"
        static let upsPower = "UPS Power"
    }

    /// 是否处于「受限电源」（电池 / UPS）。读取失败时按外接电源处理，避免误报。
    private static func isRunningOnLimitedPower() -> Bool {
        // IOPSCopyPowerSourcesInfo 是 Copy 规则：调用方持有 +1，因此用 takeRetainedValue 平衡引用计数。
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return false
        }
        // IOPSGetProvidingPowerSourceType 是 Get 规则（IOPowerSources.h:317，返回 CFSTR 常量串，
        // 所有权不转移），因此必须用 takeUnretainedValue，否则会过度释放系统常量串。
        guard let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? else {
            return false
        }
        switch type {
        case ProvidingSource.batteryPower, ProvidingSource.upsPower:
            return true
        case ProvidingSource.acPower:
            return false
        default:
            return false
        }
    }
}

/// C 函数指针回调：不能捕获上下文，只能通过 `context` 找回实例。
private func caffeineBarPowerSourceDidChange(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        monitor.handleExternalPowerSourceChange()
    }
}
