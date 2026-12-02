import AppKit
import SwiftUI

/// UserDefaults 键名集中管理，供 `@AppStorage` 与 `AppDelegate` 共用。
enum Preferences {
    static let modeKey = "caffeineBar.mode"
    static let durationKey = "caffeineBar.duration"
    static let resumeOnLaunchKey = "caffeineBar.resumeOnLaunch"
    static let wasRunningKey = "caffeineBar.wasRunning"
}

@main
struct CaffeineBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var assertion = SleepAssertion.shared
    @StateObject private var loginItem = LoginItem.shared
    @StateObject private var powerMonitor = PowerMonitor.shared

    var body: some Scene {
        MenuBarExtra {
            MenuPanelView(
                assertion: assertion,
                loginItem: loginItem,
                powerMonitor: powerMonitor
            )
        } label: {
            MenuBarIcon(isRunning: assertion.isRunning)
        }
        .menuBarExtraStyle(.window)
    }
}

/// 菜单栏图标：空闲用空心杯子，拦截中用实心杯子作为高亮标识。
///
/// 说明：macOS 会把菜单栏图标当作模板图像渲染（自动适配深浅色菜单栏），
/// 因此这里同时给出填充样式与色调，若系统忽略色调，仍能靠实心/空心区分状态。
private struct MenuBarIcon: View {
    let isRunning: Bool

    var body: some View {
        Image(systemName: isRunning ? "cup.and.saucer.fill" : "cup.and.saucer")
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isRunning ? Color.accentColor : Color.primary)
            .accessibilityLabel(isRunning ? "CaffeineBar 正在拦截休眠" : "CaffeineBar 空闲")
    }
}

/// App 生命周期钩子：保证退出时释放断言，并在需要时恢复上次的拦截状态。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 无 Dock 图标。Info.plist 已设置 LSUIElement，这里再兜一层，
    /// 方便直接运行可执行文件调试时也不出现 Dock 图标。
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        restoreAssertionIfNeeded()
    }

    /// 退出前必须释放断言：定时模式下没有 `-w` 绑定，靠这里兜底清理子进程。
    /// 这里刻意使用 `releaseForApplicationTermination()`，它会保留「上次运行中」标记，
    /// 以便下次启动时按需自动恢复拦截。
    func applicationWillTerminate(_ notification: Notification) {
        SleepAssertion.shared.releaseForApplicationTermination()
    }

    /// 若上次退出时正在拦截，且用户勾选了「启动后自动恢复休眠拦截」，则重新 spawn。
    private func restoreAssertionIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: Preferences.resumeOnLaunchKey) else { return }
        guard defaults.bool(forKey: Preferences.wasRunningKey) else { return }

        let storedMode = defaults.string(forKey: Preferences.modeKey) ?? ""
        let storedDuration = defaults.string(forKey: Preferences.durationKey) ?? ""
        let mode = AssertionMode(rawValue: storedMode) ?? .systemOnly
        let duration = AssertionDuration(rawValue: storedDuration) ?? .unlimited

        // 旧进程必然已随上次进程退出（不限时模式的 -w 绑定的是旧 pid），必须重新拉起。
        SleepAssertion.shared.start(mode: mode, duration: duration)
    }
}
