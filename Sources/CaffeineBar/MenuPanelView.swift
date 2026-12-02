import AppKit
import SwiftUI

/// 菜单栏弹出面板。
///
/// 全部使用系统语义色（`.primary` / `.secondary` / `Color.accentColor` 与
/// `Color.primary.opacity(...)`），因此深浅色模式自动适配，没有硬编码黑白。
struct MenuPanelView: View {
    @ObservedObject var assertion: SleepAssertion
    @ObservedObject var loginItem: LoginItem
    @ObservedObject var powerMonitor: PowerMonitor

    // 持久化：上次使用的模式 / 时长 / 是否启动后自动恢复。
    @AppStorage(Preferences.modeKey) private var mode: AssertionMode = .systemOnly
    @AppStorage(Preferences.durationKey) private var duration: AssertionDuration = .unlimited
    @AppStorage(Preferences.resumeOnLaunchKey) private var resumeOnLaunch: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            primaryButton
            Divider()
            modeSection
            durationSection
            if assertion.isRunning {
                runningSection
            }
            if let message = assertion.errorMessage {
                warningRow(message)
            }
            Divider()
            launchSection
            Divider()
            batteryRow
            footerRow
        }
        .padding(14)
        .frame(width: 332)
        .onAppear {
            loginItem.syncStatus()
            powerMonitor.refresh()
        }
    }

    // MARK: - 顶部

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: assertion.isRunning ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(assertion.isRunning ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("CaffeineBar")
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var statusText: String {
        guard assertion.isRunning else { return "空闲 · 未阻止休眠" }
        let modeTitle = assertion.activeMode?.title ?? ""
        return "拦截中 · \(modeTitle)"
    }

    private var primaryButton: some View {
        Button {
            toggleAssertion()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: assertion.isRunning ? "stop.circle.fill" : "play.circle.fill")
                Text(assertion.isRunning ? "停止阻止休眠" : "开始阻止休眠")
                    .fontWeight(.medium)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(assertion.isRunning ? Color.orange : Color.accentColor)
        .accessibilityLabel(assertion.isRunning ? "停止阻止休眠" : "开始阻止休眠")
    }

    // MARK: - 模式与时长

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("模式")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("模式", selection: modeBinding) {
                ForEach(AssertionMode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(mode.summary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("时长")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(duration.seconds == nil ? "直到手动停止" : "\(duration.title)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Picker("时长", selection: durationBinding) {
                ForEach(AssertionDuration.allCases) { item in
                    Text(item.shortTitle).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    /// 切换模式：运行中先停止再以新参数重启。
    private var modeBinding: Binding<AssertionMode> {
        Binding(
            get: { mode },
            set: { newValue in
                mode = newValue
                restartIfRunning(mode: newValue, duration: assertion.activeDuration ?? duration)
            }
        )
    }

    /// 切换时长：运行中先停止再以新时长重启。
    private var durationBinding: Binding<AssertionDuration> {
        Binding(
            get: { duration },
            set: { newValue in
                duration = newValue
                restartIfRunning(mode: assertion.activeMode ?? mode, duration: newValue)
            }
        )
    }

    // MARK: - 运行状态

    private var runningSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(countdownText)
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                Spacer(minLength: 0)
                Text(assertion.activeDuration?.title ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(assertion.argumentsText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    private var countdownText: String {
        guard let remaining = assertion.remainingSeconds else { return "不限时" }
        return CountdownFormatter.string(fromRemainingSeconds: remaining)
    }

    private func warningRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(Color.orange)
    }

    // MARK: - 登录项

    private var launchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: loginItemBinding) {
                Text("登录时自动启动 App")
                    .font(.callout)
            }
            .toggleStyle(.switch)
            if let message = loginItem.errorMessage {
                warningRow(message)
            }

            Toggle(isOn: $resumeOnLaunch) {
                Text("启动后自动恢复休眠拦截")
                    .font(.callout)
            }
            .toggleStyle(.switch)
            Text("会记住上次的模式与时长；勾选后 App 启动时重新拉起 caffeinate。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var loginItemBinding: Binding<Bool> {
        Binding(
            get: { loginItem.isEnabled },
            set: { newValue in
                loginItem.setEnabled(newValue)
            }
        )
    }

    // MARK: - 电源与退出

    private var batteryRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: powerMonitor.isOnBattery ? "battery.50" : "powerplug.fill")
            Text(powerMonitor.hintText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(powerMonitor.isOnBattery ? Color.orange : Color.secondary)
    }

    private var footerRow: some View {
        HStack {
            Text(versionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Button("退出 CaffeineBar") {
                quitApplication()
            }
            .buttonStyle(.link)
            .accessibilityLabel("退出 CaffeineBar")
        }
    }

    /// 版本号取自 Info.plist，避免硬编码后忘记同步（例如 build.sh 改版本号时）。
    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        guard let version, !version.isEmpty else { return "版本未知" }
        return version
    }

    // MARK: - 动作

    private func toggleAssertion() {
        if assertion.isRunning {
            assertion.stop()
        } else {
            assertion.start(mode: mode, duration: duration)
        }
    }

    private func restartIfRunning(mode: AssertionMode, duration: AssertionDuration) {
        guard assertion.isRunning else { return }
        // `start` 内部会先 stop 旧进程，因此这里直接以新参数重启。
        assertion.start(mode: mode, duration: duration)
    }

    private func quitApplication() {
        // 退出前必须释放断言，避免留下 caffeinate 子进程；
        // applicationWillTerminate 里还有一道同样的兜底，重复调用是安全的。
        assertion.releaseForApplicationTermination()
        NSApplication.shared.terminate(nil)
    }
}
