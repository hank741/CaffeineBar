import Combine
import Foundation
import ServiceManagement

/// 登录项（开机自启）封装。
///
/// `SMAppService.mainApp` 的注册能否成功取决于系统策略：App 未做正规签名、或不在
/// `/Applications` 目录时系统会拒绝登记。这里必须捕获错误并在 UI 上展示原因，
/// 绝不能因为注册失败而崩溃，也不能让 Toggle 与系统真实状态不一致。
@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem()

    /// 以系统真实状态为准，而不是以用户点击的意愿为准。
    @Published private(set) var isEnabled: Bool = false
    /// 注册/注销失败，或需要用户在系统设置里手动批准时的提示文案。
    @Published private(set) var errorMessage: String?

    private let service: SMAppService

    private init() {
        service = SMAppService.mainApp
        syncStatus()
    }

    /// 从系统读取当前登录项状态，用于初始化 Toggle。
    func syncStatus() {
        let status = service.status
        isEnabled = status == .enabled
        switch status {
        case .requiresApproval:
            errorMessage = Self.approvalHint
        case .enabled, .notRegistered, .notFound:
            // .notFound 也必须清空：否则上一次的失败文案会一直挂在面板上。
            errorMessage = nil
        @unknown default:
            errorMessage = nil
        }
    }

    /// 用户切换 Toggle 时调用。失败不抛出，只记录文案。
    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        var registrationError: String?
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            registrationError = "\(enabled ? "注册" : "取消注册")登录项失败：\(error.localizedDescription)"
        }
        // 无论成功与否都与系统状态对齐，避免 Toggle 停留在用户期望值上骗人。
        syncStatus()
        if let registrationError {
            // 系统抛出的具体原因比推断文案更有价值，放在状态同步之后写回。
            errorMessage = registrationError
        } else {
            reportUnexpectedStatusIfNeeded(desiredEnabled: enabled)
        }
    }

    // MARK: - 私有

    private static let approvalHint = "已登记，但需要你在「系统设置 > 通用 > 登录项」中手动允许后才会生效。"

    /// 没有抛错但系统状态并非期望值时，补充可操作的说明（例如 ad-hoc 签名会被拒绝登记）。
    ///
    /// 只在用户**想开启**时才提示：用户主动关闭登录项时状态出现偏差属于静默容错场景，
    /// 不应该再弹「系统未能登记」之类的噪音。
    private func reportUnexpectedStatusIfNeeded(desiredEnabled: Bool) {
        guard desiredEnabled else { return }
        guard errorMessage == nil else { return }
        guard service.status != .enabled else { return }

        switch service.status {
        case .requiresApproval:
            errorMessage = Self.approvalHint
        case .notFound:
            errorMessage = "系统未能登记本 App 的登录项，常见原因是 App 签名不完整或不在「应用程序」文件夹。"
        case .notRegistered:
            errorMessage = "系统未登记本 App 的登录项，请稍后重试。"
        case .enabled:
            break
        @unknown default:
            errorMessage = "登录项状态异常：\(String(describing: service.status))"
        }
    }
}
