import Foundation
import Testing

@testable import CaffeineBar

/// caffeinate 参数拼装与相关格式化的单元测试。
@Suite("caffeinate 参数拼装")
struct AssertionModeTests {
    /// 测试里用的假 pid，模拟 App 自身进程号。
    private let selfPID: Int32 = 4312

    private let timedDurations: [(duration: AssertionDuration, seconds: Int)] = [
        (.min15, 900),
        (.min30, 1800),
        (.min60, 3600),
        (.min120, 7200)
    ]

    @Test("时长枚举的秒数映射正确")
    func durationSecondsMapping() {
        #expect(AssertionDuration.min15.seconds == 900)
        #expect(AssertionDuration.min30.seconds == 1800)
        #expect(AssertionDuration.min60.seconds == 3600)
        #expect(AssertionDuration.min120.seconds == 7200)
        #expect(AssertionDuration.unlimited.seconds == nil)
        #expect(AssertionDuration.allCases.count == 5)
    }

    @Test("两种模式 x 五种时长：定时模式参数矩阵完全符合规则")
    func timedArgumentMatrix() {
        for mode in AssertionMode.allCases {
            for item in timedDurations {
                let arguments = CaffeinateArgumentBuilder.arguments(
                    mode: mode,
                    duration: item.duration,
                    selfPID: selfPID
                )
                let expected = mode.flags + ["-t", String(item.seconds)]
                #expect(
                    arguments == expected,
                    "模式 \(mode.rawValue) 时长 \(item.duration.rawValue) 期望 \(expected) 实际 \(arguments)"
                )
                #expect(!arguments.contains("-w"), "定时模式不应出现 -w")
            }
        }
    }

    @Test("两种模式 x 五种时长：不限时模式参数矩阵完全符合规则")
    func unlimitedArgumentMatrix() {
        for mode in AssertionMode.allCases {
            let arguments = CaffeinateArgumentBuilder.arguments(
                mode: mode,
                duration: .unlimited,
                selfPID: selfPID
            )
            let expected = mode.flags + ["-w", String(selfPID)]
            #expect(
                arguments == expected,
                "模式 \(mode.rawValue) 不限时期望 \(expected) 实际 \(arguments)"
            )
            #expect(!arguments.contains("-t"), "不限时模式不应出现 -t")
        }
    }

    @Test("完整参数矩阵中 -w 与 -t 永远互斥")
    func writeAndTimeAreMutuallyExclusive() {
        for mode in AssertionMode.allCases {
            for duration in AssertionDuration.allCases {
                let arguments = CaffeinateArgumentBuilder.arguments(
                    mode: mode,
                    duration: duration,
                    selfPID: selfPID
                )
                let hasWaitFlag = arguments.contains("-w")
                let hasTimeFlag = arguments.contains("-t")
                #expect(
                    hasWaitFlag != hasTimeFlag,
                    "模式 \(mode.rawValue) 时长 \(duration.rawValue) 参数 \(arguments) 必须且只能包含 -w 或 -t 之一"
                )
            }
        }
    }

    @Test("模式开关定义正确且 -d 只在屏幕常亮模式出现")
    func modeFlags() {
        #expect(AssertionMode.systemOnly.flags == ["-i", "-s"])
        #expect(AssertionMode.displayAwake.flags == ["-d", "-i", "-s"])
        #expect(!AssertionMode.systemOnly.flags.contains("-d"))
        for mode in AssertionMode.allCases {
            #expect(mode.flags.contains("-i"))
            #expect(mode.flags.contains("-s"))
        }
    }

    @Test("命令行可读字符串包含可执行文件名与全部参数")
    func displayString() {
        let arguments = CaffeinateArgumentBuilder.arguments(
            mode: .displayAwake,
            duration: .min15,
            selfPID: selfPID
        )
        let text = CaffeinateArgumentBuilder.displayString(arguments)
        #expect(text == "caffeinate -d -i -s -t 900")
    }

    @Test("倒计时格式化")
    func countdownFormatting() {
        #expect(CountdownFormatter.string(fromRemainingSeconds: 0) == "00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 9) == "00:09")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 59) == "00:59")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 60) == "01:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 900) == "15:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 1800) == "30:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 3599) == "59:59")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 3600) == "1:00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 3661) == "1:01:01")
        #expect(CountdownFormatter.string(fromRemainingSeconds: 7200) == "2:00:00")
    }

    @Test("倒计时遇到负数时按 0 处理")
    func countdownClampsNegative() {
        #expect(CountdownFormatter.string(fromRemainingSeconds: -1) == "00:00")
        #expect(CountdownFormatter.string(fromRemainingSeconds: -900) == "00:00")
    }

    @Test("模式与时长 rawValue 可用于持久化往返")
    func rawValueRoundTrip() {
        for mode in AssertionMode.allCases {
            #expect(AssertionMode(rawValue: mode.rawValue) == mode)
        }
        for duration in AssertionDuration.allCases {
            #expect(AssertionDuration(rawValue: duration.rawValue) == duration)
        }
        #expect(AssertionMode(rawValue: "systemOnly") == .systemOnly)
        #expect(AssertionMode(rawValue: "displayAwake") == .displayAwake)
        #expect(AssertionDuration(rawValue: "unlimited") == .unlimited)
        #expect(AssertionMode(rawValue: "no-such-mode") == nil)
        #expect(AssertionDuration(rawValue: "no-such-duration") == nil)
    }

    @Test("可执行文件路径固定为 /usr/bin/caffeinate")
    func executablePath() {
        #expect(CaffeinateArgumentBuilder.executablePath == "/usr/bin/caffeinate")
    }
}
