import Foundation

/// caffeinate 的断言模式。
///
/// `rawValue` 会被写入 `UserDefaults`（经 `@AppStorage`）用于持久化，
/// 因此**不可随意修改**，否则用户已保存的偏好会失效。
enum AssertionMode: String, CaseIterable, Identifiable, Sendable {
    /// 仅防系统休眠：阻止系统因空闲而睡眠，屏幕仍可正常熄灭。
    case systemOnly = "systemOnly"

    /// 屏幕常亮：在上一档基础上再阻止显示器休眠。
    case displayAwake = "displayAwake"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemOnly:
            return "仅防系统休眠"
        case .displayAwake:
            return "屏幕常亮"
        }
    }

    var summary: String {
        switch self {
        case .systemOnly:
            return "屏幕可正常熄灭，系统不因空闲休眠"
        case .displayAwake:
            return "屏幕保持点亮，系统不因空闲休眠"
        }
    }

    /// 除时长参数以外的 caffeinate 开关。
    ///
    /// - `-i`：阻止因空闲导致的系统睡眠；
    /// - `-s`：在接入交流电时阻止系统睡眠（电池供电时该断言无效）；
    /// - `-d`：阻止显示器休眠。为了参数可读性固定放在最前面。
    var flags: [String] {
        switch self {
        case .systemOnly:
            return ["-i", "-s"]
        case .displayAwake:
            return ["-d", "-i", "-s"]
        }
    }
}

/// 拦截时长。`rawValue` 同样用于 `@AppStorage` 持久化，不可随意修改。
enum AssertionDuration: String, CaseIterable, Identifiable, Sendable {
    case min15 = "15"
    case min30 = "30"
    case min60 = "60"
    case min120 = "120"
    case unlimited = "unlimited"

    var id: String { rawValue }

    /// 定时秒数；`nil` 表示不限时。
    var seconds: Int? {
        switch self {
        case .min15:
            return 15 * 60
        case .min30:
            return 30 * 60
        case .min60:
            return 60 * 60
        case .min120:
            return 120 * 60
        case .unlimited:
            return nil
        }
    }

    var title: String {
        switch self {
        case .min15:
            return "15 分钟"
        case .min30:
            return "30 分钟"
        case .min60:
            return "60 分钟"
        case .min120:
            return "120 分钟"
        case .unlimited:
            return "不限时"
        }
    }

    /// 分段控件里用的紧凑标题（面板宽度有限）。
    var shortTitle: String {
        switch self {
        case .min15:
            return "15"
        case .min30:
            return "30"
        case .min60:
            return "60"
        case .min120:
            return "120"
        case .unlimited:
            return "不限"
        }
    }
}

/// caffeinate 命令行参数拼装。全部为纯函数，便于单元测试覆盖。
enum CaffeinateArgumentBuilder {
    static let executablePath = "/usr/bin/caffeinate"

    /// 根据模式与时长拼装 caffeinate 参数。
    ///
    /// - 不限时：`[<模式开关...>, "-w", "<自身 pid>"]`
    /// - 定时：`[<模式开关...>, "-t", "<秒数>"]`
    ///
    /// - Important: `-w` 与 `-t` **互斥**。caffeinate 同时收到两者时会忽略 `-w`，
    ///   于是子进程不会随 App 退出而退出，进而留下孤儿进程（并且定时行为也会变得不可预期）。
    ///   因此这里用 switch 显式保证二者只出现其一，任何分支都不会同时拼出两个参数。
    ///
    /// `-w <pid>` 绑定到 App 自身 pid 的意图是：App 崩溃或被强杀时，
    /// caffeinate 发现被等待的进程已消失并自动退出，从而释放断言，绝不残留孤儿进程。
    static func arguments(
        mode: AssertionMode,
        duration: AssertionDuration,
        selfPID: Int32
    ) -> [String] {
        var arguments = mode.flags
        switch duration.seconds {
        case .some(let seconds):
            arguments.append(contentsOf: ["-t", String(seconds)])
        case .none:
            arguments.append(contentsOf: ["-w", String(selfPID)])
        }
        return arguments
    }

    /// 面向用户的完整命令行字符串，例如 `caffeinate -i -s -w 4312`。
    static func displayString(_ arguments: [String]) -> String {
        let executableName = (executablePath as NSString).lastPathComponent
        return ([executableName] + arguments).joined(separator: " ")
    }
}

/// 倒计时格式化。
enum CountdownFormatter {
    /// 剩余秒数 -> `mm:ss`（不足 1 小时）或 `h:mm:ss`（1 小时及以上）。负数按 0 处理。
    static func string(fromRemainingSeconds seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let remainingSeconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}
