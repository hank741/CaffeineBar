import Foundation
import Testing

@testable import CaffeineBar

/// QA 独立验收用例。
///
/// 与工程师既有用例的关系：既有用例主要断言「枚举到参数的映射」，本文件额外做三件事：
/// 1. 用**字面量**断言完整参数向量（避免实现与测试用同一个 `mode.flags` 互相印证）；
/// 2. 真的 spawn `/usr/bin/caffeinate`，用 `pgrep -P <测试进程>` 读取**子进程真实命令行**，
///    校验 `-w <App pid>` / `-t <秒>` 的落盘形态；
/// 3. 覆盖既有用例没触及的状态机分支：运行中切换模式、运行中切换时长、停止后清扫、
///    20 次快速开关的残留、以及 `wasRunning` 在「用户停止 / App 退出」两种语义下的区分。
///
/// 说明：`SleepAssertion` 是 App 内单例（`private init`），因此本套件会复用同一个实例；
/// 为避免与其他套件并发争用同一实例，套件标记 `serialized`，并建议用
/// `swift test --no-parallel` 执行。
@MainActor
@Suite("QA 独立验收：真实子进程与状态机", .serialized)
struct QAVerificationTests {

    // MARK: - 被测实例

    /// App 内唯一实例。每个用例结束都会 `stop()` 复位。
    private let assertion = SleepAssertion.shared

    // MARK: - 子进程观测工具

    /// 执行外部命令并返回 stdout。
    private static func shell(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 当前测试进程的 caffeinate 子进程命令行，形如 `"12345 /usr/bin/caffeinate -d -i -s -w 6789"`。
    ///
    /// 这里用 `pgrep -fl -P <pid>` 而不是 `ps`：本机受限执行环境下 `ps` 会被拒绝，
    /// 而 `pgrep` 可用，且能同时给出 pid 与完整命令行。
    private static func caffeinateChildren() -> [String] {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        return shell("/usr/bin/pgrep", ["-fl", "-P", pid])
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("caffeinate") }
    }

    /// 轮询等待子进程数量达到期望值（spawn 后 exec 完成存在极小时间窗）。
    private static func waitForChildren(
        count expected: Int,
        timeout: TimeInterval = 2.0
    ) -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        var latest = caffeinateChildren()
        while latest.count != expected, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            latest = caffeinateChildren()
        }
        return latest
    }

    /// 每个用例结束后确保不残留子进程。
    private func cleanup() {
        assertion.stop()
        _ = Self.waitForChildren(count: 0)
    }

    // MARK: - 1. 参数拼装：字面量断言（不依赖 mode.flags）

    @Test("参数向量字面量：不限时必须 -w <pid>，定时必须 -t <秒>")
    func argumentVectorLiterals() {
        let pid: Int32 = 4242

        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .systemOnly, duration: .unlimited, selfPID: pid)
                == ["-i", "-s", "-w", "4242"]
        )
        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .displayAwake, duration: .unlimited, selfPID: pid)
                == ["-d", "-i", "-s", "-w", "4242"]
        )
        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .systemOnly, duration: .min15, selfPID: pid)
                == ["-i", "-s", "-t", "900"]
        )
        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .displayAwake, duration: .min30, selfPID: pid)
                == ["-d", "-i", "-s", "-t", "1800"]
        )
        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .displayAwake, duration: .min60, selfPID: pid)
                == ["-d", "-i", "-s", "-t", "3600"]
        )
        #expect(
            CaffeinateArgumentBuilder.arguments(mode: .displayAwake, duration: .min120, selfPID: pid)
                == ["-d", "-i", "-s", "-t", "7200"]
        )
    }

    @Test("-w 的取值来自传入的自 pid，而不是固定值或父 pid 猜测")
    func waitFlagCarriesGivenPID() {
        for pid in [Int32(1), 42, 9999, Int32.max] {
            let arguments = CaffeinateArgumentBuilder.arguments(
                mode: .displayAwake,
                duration: .unlimited,
                selfPID: pid
            )
            #expect(arguments.suffix(2) == ["-w", String(pid)])
        }
    }

    @Test("全矩阵：-w 与 -t 严格互斥，且 -w 只在 unlimited 出现")
    func writeAndTimeMutualExclusion() {
        for mode in AssertionMode.allCases {
            for duration in AssertionDuration.allCases {
                let arguments = CaffeinateArgumentBuilder.arguments(
                    mode: mode,
                    duration: duration,
                    selfPID: 4242
                )
                let waitIndex = arguments.firstIndex(of: "-w")
                let timeIndex = arguments.firstIndex(of: "-t")

                #expect((waitIndex == nil) != (timeIndex == nil),
                        "\(mode.rawValue)/\(duration.rawValue) 参数 \(arguments) 必须且只能含 -w 或 -t")
                if duration == .unlimited {
                    #expect(waitIndex != nil, "不限时模式必须带 -w")
                } else {
                    #expect(timeIndex != nil, "定时模式必须带 -t")
                    #expect(waitIndex == nil, "定时模式绝不能带 -w（同时传时 -w 会被静默忽略）")
                }
            }
        }
    }

    @Test("模式开关具体形态：仅防系统休眠不含 -d，屏幕常亮首参数是 -d")
    func modeFlagShape() {
        #expect(AssertionMode.systemOnly.flags == ["-i", "-s"])
        #expect(AssertionMode.displayAwake.flags == ["-d", "-i", "-s"])
        #expect(AssertionMode.displayAwake.flags.first == "-d")
    }

    // MARK: - 2. 真实 spawn：不限时模式

    @Test("真实 spawn 不限时：子进程命令行是 caffeinate -d -i -s -w <本进程pid>")
    func realSpawnUnlimitedUsesSelfPID() {
        defer { cleanup() }
        assertion.stop()

        let selfPID = ProcessInfo.processInfo.processIdentifier
        assertion.start(mode: .displayAwake, duration: .unlimited)

        #expect(assertion.isRunning)
        #expect(assertion.activeMode == .displayAwake)
        #expect(assertion.activeDuration == .unlimited)
        #expect(assertion.remainingSeconds == nil, "不限时模式不应有倒计时")
        #expect(assertion.errorMessage == nil)

        let expected = ["-d", "-i", "-s", "-w", String(selfPID)]
        #expect(assertion.activeArguments == expected, "实际参数 \(assertion.activeArguments)")
        #expect(assertion.argumentsText == "caffeinate -d -i -s -w \(selfPID)",
                "实际文案 \(assertion.argumentsText)")

        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1, "应恰好有 1 个 caffeinate 子进程，实际 \(children)")
        if let line = children.first {
            #expect(line.contains("-w \(selfPID)"), "子进程命令行缺少 -w <自身pid>：\(line)")
            #expect(!line.contains("-t"), "不限时模式子进程不应出现 -t：\(line)")
            #expect(line.contains("-d"), "屏幕常亮模式子进程缺少 -d：\(line)")
            #expect(line.contains("-s"), "子进程缺少 -s：\(line)")
            #expect(line.contains("-i"), "子进程缺少 -i：\(line)")
        }
    }

    @Test("仅防系统休眠模式真实子进程不含 -d")
    func realSpawnSystemOnlyOmitsDisplayFlag() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .systemOnly, duration: .unlimited)
        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1)
        if let line = children.first {
            #expect(!line.contains(" -d"), "仅防系统休眠不应带 -d：\(line)")
            #expect(line.contains("-i"))
            #expect(line.contains("-s"))
        }
    }

    // MARK: - 3. 真实 spawn：定时模式

    @Test("真实 spawn 定时 15 分钟：子进程命令行是 -t 900 且不含 -w")
    func realSpawnTimedUsesTimeFlag() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .displayAwake, duration: .min15)

        #expect(assertion.isRunning)
        #expect(assertion.activeArguments == ["-d", "-i", "-s", "-t", "900"],
                "实际参数 \(assertion.activeArguments)")
        #expect(assertion.remainingSeconds == 900, "初始倒计时应为 900 秒")

        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1)
        if let line = children.first {
            #expect(line.contains("-t 900"), "子进程命令行缺少 -t 900：\(line)")
            #expect(!line.contains(" -w"), "定时模式子进程绝不能出现 -w：\(line)")
        }
    }

    @Test("定时 120 分钟：参数为 -t 7200，初始倒计时 7200 秒")
    func realSpawnTimedLongDuration() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .displayAwake, duration: .min120)
        #expect(assertion.activeArguments.suffix(2) == ["-t", "7200"])
        #expect(assertion.remainingSeconds == 7200)
        #expect(Self.waitForChildren(count: 1).count == 1)
    }

    // MARK: - 4. 运行中切换（P0-4 要求「停止后以新参数重启」）

    @Test("运行中切换模式：旧进程被回收，只剩 1 个新参数进程")
    func restartOnModeChangeWhileRunning() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .systemOnly, duration: .unlimited)
        #expect(Self.waitForChildren(count: 1).count == 1)

        assertion.start(mode: .displayAwake, duration: .unlimited)

        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1, "重启后不应残留旧进程，实际 \(children)")
        if let line = children.first {
            #expect(line.contains("-d"), "切换后应为屏幕常亮，实际 \(line)")
        }
        #expect(assertion.activeMode == .displayAwake)
        #expect(assertion.isRunning)
    }

    @Test("运行中把不限时改成定时：重启为 -t，且 -w 消失")
    func restartOnDurationChangeWhileRunning() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .displayAwake, duration: .unlimited)
        #expect(Self.waitForChildren(count: 1).count == 1)

        assertion.start(mode: .displayAwake, duration: .min15)

        #expect(assertion.activeDuration == .min15)
        #expect(assertion.activeArguments == ["-d", "-i", "-s", "-t", "900"])
        #expect(assertion.remainingSeconds == 900)

        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1)
        if let line = children.first {
            #expect(line.contains("-t 900"), "实际 \(line)")
            #expect(!line.contains(" -w"), "重启后不应残留 -w：\(line)")
        }
    }

    @Test("运行中把定时改成不限时：重启为 -w，且 -t 消失")
    func restartFromTimedToUnlimitedWhileRunning() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .systemOnly, duration: .min15)
        #expect(Self.waitForChildren(count: 1).count == 1)

        let selfPID = ProcessInfo.processInfo.processIdentifier
        assertion.start(mode: .systemOnly, duration: .unlimited)

        #expect(assertion.activeArguments == ["-i", "-s", "-w", String(selfPID)])
        #expect(assertion.remainingSeconds == nil)

        let children = Self.waitForChildren(count: 1)
        #expect(children.count == 1)
        if let line = children.first {
            #expect(line.contains("-w \(selfPID)"), "实际 \(line)")
            #expect(!line.contains("-t"), "实际 \(line)")
        }
    }

    // MARK: - 5. 停止语义

    @Test("stop 后子进程消失且运行期状态全部复位，重复 stop 不崩溃")
    func stopReleasesChildAndClearsState() {
        defer { cleanup() }
        assertion.stop()

        assertion.start(mode: .displayAwake, duration: .min15)
        #expect(Self.waitForChildren(count: 1).count == 1)

        assertion.stop()

        #expect(!assertion.isRunning)
        #expect(assertion.activeArguments.isEmpty)
        #expect(assertion.activeMode == nil)
        #expect(assertion.activeDuration == nil)
        #expect(assertion.remainingSeconds == nil)
        #expect(assertion.errorMessage == nil)
        #expect(assertion.argumentsText.isEmpty)
        #expect(Self.waitForChildren(count: 0).isEmpty, "停止后仍有残留 caffeinate")

        // 幂等：重复调用不应崩溃或产生副作用。
        assertion.stop()
        assertion.stop()
        #expect(!assertion.isRunning)
        #expect(Self.waitForChildren(count: 0).isEmpty)
    }

    // MARK: - 6. 快速开关不残留

    @Test("不限时模式连续 20 次开关：结束后零子进程残留")
    func rapidToggleUnlimitedLeavesNoResidue() {
        defer { cleanup() }
        assertion.stop()

        for index in 1...20 {
            assertion.start(mode: .displayAwake, duration: .unlimited)
            #expect(assertion.isRunning, "第 \(index) 次启动失败")
            assertion.stop()
        }

        #expect(!assertion.isRunning)
        #expect(Self.waitForChildren(count: 0).isEmpty, "20 次开关后仍有残留 caffeinate")
    }

    @Test("不限时/定时交替连续 20 次开关：结束后零子进程残留")
    func rapidToggleMixedLeavesNoResidue() {
        defer { cleanup() }
        assertion.stop()

        let durations: [AssertionDuration] = [.unlimited, .min15, .unlimited, .min30]
        for index in 0..<20 {
            let duration = durations[index % durations.count]
            assertion.start(
                mode: index.isMultiple(of: 2) ? .systemOnly : .displayAwake,
                duration: duration
            )
            #expect(assertion.isRunning, "第 \(index + 1) 次启动失败")
            assertion.stop()
            #expect(Self.caffeinateChildren().isEmpty, "第 \(index + 1) 次停止后仍有残留")
        }

        #expect(Self.waitForChildren(count: 0).isEmpty)
        #expect(assertion.errorMessage == nil)
    }

    // MARK: - 7. wasRunning 持久化语义（区分「用户停止」与「App 退出」）

    @Test("用户主动停止会把 wasRunning 置 false")
    func userStopClearsWasRunning() {
        defer { cleanup() }

        assertion.start(mode: .systemOnly, duration: .unlimited)
        #expect(UserDefaults.standard.bool(forKey: Preferences.wasRunningKey),
                "启动后应记录「用户希望正在拦截」")

        assertion.stop()
        #expect(!UserDefaults.standard.bool(forKey: Preferences.wasRunningKey),
                "用户主动停止后不应再被视为「上次运行中」")
    }

    @Test("App 退出释放断言但保留 wasRunning，供下次启动自动恢复")
    func applicationTerminationKeepsWasRunning() {
        defer { cleanup() }

        assertion.start(mode: .displayAwake, duration: .unlimited)
        #expect(Self.waitForChildren(count: 1).count == 1)

        assertion.releaseForApplicationTermination()

        #expect(!assertion.isRunning)
        #expect(assertion.activeArguments.isEmpty)
        #expect(Self.waitForChildren(count: 0).isEmpty, "退出后仍有残留 caffeinate")
        #expect(UserDefaults.standard.bool(forKey: Preferences.wasRunningKey),
                "App 退出场景必须保留 wasRunning，否则无法在下一次启动自动恢复")
    }

    @Test("偏好键名与持久化契约保持稳定（外部 defaults 驱动依赖这些键）")
    func preferenceKeyContract() {
        #expect(Preferences.modeKey == "caffeineBar.mode")
        #expect(Preferences.durationKey == "caffeineBar.duration")
        #expect(Preferences.resumeOnLaunchKey == "caffeineBar.resumeOnLaunch")
        #expect(Preferences.wasRunningKey == "caffeineBar.wasRunning")

        // rawValue 用于 @AppStorage 持久化，改动会让老用户的偏好失效。
        #expect(AssertionMode.systemOnly.rawValue == "systemOnly")
        #expect(AssertionMode.displayAwake.rawValue == "displayAwake")
        #expect(AssertionDuration.min15.rawValue == "15")
        #expect(AssertionDuration.min30.rawValue == "30")
        #expect(AssertionDuration.min60.rawValue == "60")
        #expect(AssertionDuration.min120.rawValue == "120")
        #expect(AssertionDuration.unlimited.rawValue == "unlimited")
    }

    // MARK: - 8. 倒计时

    @Test("倒计时格式化覆盖分界值")
    func countdownBoundaries() {
        #expect(CountdownFormatter.string(fromRemainingSeconds: 900) == "15:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 599) == "09:59")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 3600) == "1:00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 7200) == "2:00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 7199) == "1:59:59")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 0) == "00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: -42) == "00:00")
    }

    // MARK: - 9. 电源提示文案（P1-9）

    @Test("电池供电与接电源给出不同提示，且电池提示包含关键措辞")
    func powerHintText() {
        let monitor = PowerMonitor.shared
        let onBattery = monitor.isOnBattery
        if onBattery {
            #expect(monitor.hintText.contains("电池供电"))
            #expect(monitor.hintText.contains("可能受限"))
        } else {
            #expect(monitor.hintText.contains("外接电源"))
        }
    }
}
