import Foundation
import SwiftUI
import Testing

@testable import CaffeineBar

/// 面板 UI 的冒烟测试：在没有菜单栏窗口的测试进程里离屏渲染一次面板，
/// 用来证明视图树可以正常构建与绘制（不依赖点击菜单栏图标）。
///
/// - `.serialized`：本套件与 `QAVerificationTests` 共用 `SleepAssertion.shared` 单例，
///   串行化套件避免与「真实 spawn 子进程」的用例产生竞态窗口。
/// - 本套件只**读取**共享实例状态，绝不调用 `start` / `stop`，
///   因此不会打断其它套件里正在运行的 caffeinate 子进程。
@MainActor
@Suite("面板 UI 冒烟", .serialized)
struct MenuPanelViewSmokeTests {
    @Test("面板可以离屏渲染（只读共享状态，不改变运行状态）")
    func renderPanel() {
        let view = MenuPanelView(
            assertion: .shared,
            loginItem: .shared,
            powerMonitor: .shared
        )
        .frame(width: 332)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.0
        let image = renderer.cgImage

        #expect(image != nil, "面板离屏渲染失败")
        #expect((image?.height ?? 0) > 100, "面板高度异常：\(image?.height ?? 0)")
    }

    @Test("两种模式 x 全部时长都能给出正确的标题文案")
    func titlesAreNonEmpty() {
        for mode in AssertionMode.allCases {
            #expect(!mode.title.isEmpty)
            #expect(!mode.summary.isEmpty)
        }
        for duration in AssertionDuration.allCases {
            #expect(!duration.title.isEmpty)
            #expect(!duration.shortTitle.isEmpty)
        }
    }
}
