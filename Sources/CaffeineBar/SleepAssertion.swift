import Combine
import Foundation

/// `SleepAssertion` 可能抛出的错误。文案直接面向用户，用于面板内提示。
enum SleepAssertionError: LocalizedError, Equatable {
    case executableMissing(path: String)
    case launchFailed(reason: String)
    case unexpectedExit(status: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let path):
            return "找不到可执行文件：\(path)"
        case .launchFailed(let reason):
            return "启动 caffeinate 失败：\(reason)"
        case .unexpectedExit(let status, let message):
            if message.isEmpty {
                return "caffeinate 意外退出（状态码 \(status)）"
            }
            return "caffeinate 意外退出：\(message)"
        }
    }
}

/// 线程安全的 stderr 缓冲区。
///
/// `Process.terminationHandler` 与 `FileHandle.readabilityHandler` 都在后台线程回调，
/// Swift 6 的严格并发检查不允许在闭包里直接捕获可变状态，因此把收集逻辑收敛到这个
/// `@unchecked Sendable` 容器中（内部用锁保护，实际是安全的）。
final class ErrorBuffer: @unchecked Sendable {
    /// 上限 8KB：stderr 只用于错误提示，留头部即可，避免极端情况下无限增长。
    static let maxBytes = 8 * 1024

    private let lock = NSLock()
    private var storage = Data()

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard storage.count < Self.maxBytes else { return }
        let remainingCapacity = Self.maxBytes - storage.count
        if chunk.count <= remainingCapacity {
            storage.append(chunk)
        } else {
            storage.append(chunk.prefix(remainingCapacity))
        }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        let decoded = String(decoding: storage, as: UTF8.self)
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 通过 spawn `/usr/bin/caffeinate` 子进程来抑制系统休眠。
///
/// 设计要点：
/// - 只暴露「开始 / 停止」两个动作，UI 状态（是否运行、剩余秒数、实际参数）全部由本类型持有；
/// - 不限时模式把 `-w <自身 pid>` 绑到 App 进程上，App 崩溃/被强杀时断言自动释放；
/// - 定时模式依赖 `-t`，App 侧用 `Timer` 驱动倒计时，并用 `terminationHandler` 做双保险。
@MainActor
final class SleepAssertion: ObservableObject {
    /// App 内唯一实例：`AppDelegate` 退出钩子也需要访问同一个对象。
    static let shared = SleepAssertion()

    /// 是否正在拦截休眠。
    @Published private(set) var isRunning = false
    /// 当前真实传给 caffeinate 的参数（不含可执行文件名）。
    @Published private(set) var activeArguments: [String] = []
    /// 当前生效的模式。
    @Published private(set) var activeMode: AssertionMode?
    /// 当前生效的时长。
    @Published private(set) var activeDuration: AssertionDuration?
    /// 倒计时剩余秒数；不限时模式为 `nil`。
    @Published private(set) var remainingSeconds: Int?
    /// 最近一次失败的文案；成功启动或手动停止后清空。
    @Published private(set) var errorMessage: String?

    private var process: Process?
    private var stderrPipe: Pipe?
    private var timer: Timer?
    private var deadline: Date?
    /// 主动停止期间置为 true，用于让 terminationHandler 忽略这次退出（不当作异常）。
    private var isStopping = false

    /// 停止原因：用户主动停止会清掉「上次运行中」标记，App 退出则保留该标记以便下次恢复。
    private enum StopReason {
        case userInitiated
        case applicationTermination
    }

    private init() {}

    /// 面向用户的完整命令行，例如 `caffeinate -i -s -w 4312`。
    var argumentsText: String {
        activeArguments.isEmpty ? "" : CaffeinateArgumentBuilder.displayString(activeArguments)
    }

    // MARK: - 开始 / 停止

    /// 以指定模式与时长开始拦截。
    ///
    /// 防重入：内部先 `stop()` 清理旧进程，因此运行中调用等价于「以新参数重启」。
    func start(mode: AssertionMode, duration: AssertionDuration) {
        stop()

        let path = CaffeinateArgumentBuilder.executablePath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            fail(with: .executableMissing(path: path))
            return
        }

        let arguments = CaffeinateArgumentBuilder.arguments(
            mode: mode,
            duration: duration,
            selfPID: ProcessInfo.processInfo.processIdentifier
        )

        let buffer = ErrorBuffer()
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                // EOF（子进程已关闭 stderr）：立刻摘掉回调，
                // 否则在进程退出到 teardown() 之间会被这个"永远可读"的句柄高频唤醒。
                handle.readabilityHandler = nil
                return
            }
            buffer.append(chunk)
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let message = buffer.text
            Task { @MainActor in
                self?.handleTermination(status: status, stderr: message)
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            fail(with: .launchFailed(reason: error.localizedDescription))
            return
        }

        self.process = process
        self.stderrPipe = pipe
        activeArguments = arguments
        activeMode = mode
        activeDuration = duration
        isRunning = true
        isStopping = false
        errorMessage = nil
        persistDesiredRunning(true)

        if let seconds = duration.seconds {
            deadline = Date().addingTimeInterval(TimeInterval(seconds))
            remainingSeconds = seconds
            startTimer()
        } else {
            deadline = nil
            remainingSeconds = nil
        }
    }

    /// 停止拦截并释放断言（用户主动停止）。可安全重复调用。
    func stop() {
        stop(reason: .userInitiated)
    }

    /// App 退出时调用：释放断言，但**保留**「上次是运行中」的意图标记，
    /// 这样下次登录/启动时还能据此自动恢复拦截。
    func releaseForApplicationTermination() {
        stop(reason: .applicationTermination)
    }

    private func stop(reason: StopReason) {
        timer?.invalidate()
        timer = nil

        if let process {
            isStopping = true
            // 清掉 handler，避免把这次 SIGTERM 当异常退出处理。
            process.terminationHandler = nil
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        teardown()
        isStopping = false
        errorMessage = nil

        switch reason {
        case .userInitiated:
            persistDesiredRunning(false)
        case .applicationTermination:
            break
        }
    }

    // MARK: - 内部状态机

    private func handleTermination(status: Int32, stderr: String) {
        guard !isStopping else { return }
        let expiredByTimer = activeDuration?.seconds != nil && status == 0
        teardown()
        if expiredByTimer {
            persistDesiredRunning(false)
        } else {
            fail(with: .unexpectedExit(status: status, message: stderr))
        }
    }

    private func fail(with error: SleepAssertionError) {
        teardown()
        errorMessage = error.errorDescription
        persistDesiredRunning(false)
    }

    /// 记录「用户希望正在拦截」的意图，供下次启动判断是否自动恢复。
    private func persistDesiredRunning(_ running: Bool) {
        UserDefaults.standard.set(running, forKey: Preferences.wasRunningKey)
    }

    /// 复位所有运行期状态（不碰进程本身，进程由调用方负责回收）。
    private func teardown() {
        timer?.invalidate()
        timer = nil
        deadline = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe = nil
        process = nil
        isRunning = false
        remainingSeconds = nil
        activeArguments = []
        activeMode = nil
        activeDuration = nil
    }

    // MARK: - 倒计时

    private func startTimer() {
        timer?.invalidate()
        let newTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        // 用 .common 模式，保证菜单打开/拖动时倒计时不暂停。
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func tick() {
        guard isRunning, let deadline else { return }
        let remaining = Int(deadline.timeIntervalSinceNow.rounded(.up))
        guard remaining > 0 else {
            expireByCountdown()
            return
        }
        remainingSeconds = remaining
    }

    /// 倒计时归零：caffeinate 的 `-t` 也已到期并自行退出，这里主动复位 UI 状态。
    private func expireByCountdown() {
        timer?.invalidate()
        timer = nil
        deadline = nil

        if let process, process.isRunning {
            isStopping = true
            process.terminationHandler = nil
            process.terminate()
            process.waitUntilExit()
        }

        teardown()
        isStopping = false
        errorMessage = nil
        persistDesiredRunning(false)
    }
}
