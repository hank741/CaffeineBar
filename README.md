# CaffeineBar

[![CI](https://github.com/hank741/CaffeineBar/actions/workflows/ci.yml/badge.svg)](https://github.com/hank741/CaffeineBar/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)

一个常驻 macOS 菜单栏的免休眠小工具。底层通过 spawn `/usr/bin/caffeinate` 子进程实现断言，
无 Dock 图标（`LSUIElement`），点击菜单栏图标弹出面板，面板外点击自动收起。

<img src="docs/images/panel.png" width="360" alt="CaffeineBar 面板截图">

## 环境要求

- macOS 13.0 及以上（本机实测 macOS 27.3 / arm64）
- Swift 6.0 及以上（本机 `swift --version` = 6.4.2）
- **只需要 Command Line Tools，不需要 Xcode.app**：本项目是纯 SwiftPM 包，
  没有任何 `.xcodeproj`，也不依赖 `xcodebuild`。

## 直接下载

不想自己编译的话，到 [Releases](https://github.com/hank741/CaffeineBar/releases/latest) 下载
`CaffeineBar-v1.0.0.zip`，解压后把 `CaffeineBar.app` 拖进「应用程序」。

> 本包是 ad-hoc 签名、未经 Apple 公证，首次打开请右键 →「打开」，或到
> 「系统设置 → 隐私与安全性」点「仍要打开」。
> 想让「登录时自动启动」稳定生效，App 需要放在 `/Applications` 下。

## 构建与运行

```bash
cd CaffeineBar
bash build.sh            # swift build -c release + 手工组装 .app + ad-hoc 签名
open CaffeineBar.app     # 启动；菜单栏会出现咖啡杯图标
```

产物：`./CaffeineBar.app`（`CFBundleIdentifier = com.local.caffeinebar`，ad-hoc 签名 `--sign -`）。

App 图标 `AppIcon.icns` 由 `tools/make-icon.swift` 离屏绘制生成（`build.sh` 在 `Resources/AppIcon.icns`
缺失时会自动调用它），想改配色/造型就改这个脚本再重跑 `bash build.sh`。

运行测试：

```bash
swift test --disable-sandbox
```

> `--disable-sandbox`：SwiftPM 解析 `Package.swift` 时会套一层自己的 `sandbox-exec`，
> 在受限的构建环境里该操作会被拒绝（`sandbox_apply: Operation not permitted`）。
> 普通桌面环境下可以省略这个参数。

当前共 31 个测试、3 个 suite，其中 `QAVerificationTests` 会真实 spawn `caffeinate`
并读取子进程命令行来核对参数，属于「测试行为而非测试实现」。

## 验证工具

判断这类工具是否真的生效，不要看 UI，要看内核断言：

```bash
pmset -g assertions | grep -i -A1 caffeinate   # 断言是否真的存在
pgrep -fl caffeinate                           # 是否有残留子进程
```

## 功能

| 能力 | 说明 |
| --- | --- |
| 菜单栏常驻 | 空闲为空心 `cup.and.saucer`，拦截中为实心 `cup.and.saucer.fill` |
| 主开关 | 开始 / 停止阻止休眠 |
| 仅防系统休眠 | `caffeinate -i -s`，屏幕仍可正常熄灭 |
| 屏幕常亮 | `caffeinate -d -i -s`，屏幕也不熄灭 |
| 时长 | 15 / 30 / 60 / 120 分钟 / 不限时（默认不限时）；运行中切换会先停止再以新参数重启 |
| 运行状态 | 显示倒计时（`mm:ss` 或 `h:mm:ss`）与真实使用的 caffeinate 参数字符串 |
| 退出 | 菜单项退出，退出前同步释放断言（terminate 子进程） |
| 登录项 | `SMAppService.mainApp` 注册/注销，失败原因直接显示在面板里，不会崩溃 |
| 持久化 | `@AppStorage` 记住模式 / 时长 / 是否启动后自动恢复；下次启动重新 spawn |
| 电源提示 | 电池供电时提示「系统休眠拦截可能受限」（IOKit 电源变更通知实时刷新） |
| 深色模式 | 全部使用系统语义色（`.primary` / `.secondary` / `accentColor` / `Color.primary.opacity`），无硬编码黑白 |

## 核心设计：`-w` 与 `-t` 互斥

`SleepAssertion` 只有两条参数形态，由纯函数 `CaffeinateArgumentBuilder.arguments(mode:duration:selfPID:)` 决定：

- **不限时**：`caffeinate [模式开关] -w <App 自身 pid>`
  `-w` 的语义是「等待该 pid 退出后释放断言」。绑到 App 自己身上，就能做到
  **App 崩溃或被强杀时系统自动释放断言，绝不残留孤儿 caffeinate**。
- **定时**：`caffeinate [模式开关] -t <秒数>`
  到点由 caffeinate 自行退出；App 侧用 1 秒间隔的 `Timer` 驱动倒计时，归零时复位 UI，
  并挂 `terminationHandler` 做双保险。

⚠️ **`-w` 和 `-t` 绝对不能同时传**：caffeinate 同时收到两者时会忽略 `-w`，
进程不再随 App 退出，从而留下孤儿进程。因此拼装函数用 `switch` 显式保证二者只出现其一，
`Tests/CaffeineBarTests/AssertionModeTests.swift` 里有一条专门的矩阵测试守护这个不变量。

## 文件结构

```
CaffeineBar/
├── Package.swift                      # swift-tools-version:6.0, platforms: [.macOS(.v13)]
├── Sources/CaffeineBar/
│   ├── CaffeineBarApp.swift           # @main App + MenuBarExtra(.window) + AppDelegate + Preferences 键名
│   ├── SleepAssertion.swift           # caffeinate 进程管理与状态机（@MainActor）
│   ├── AssertionMode.swift            # 模式/时长枚举 + 纯函数参数拼装 + 倒计时格式化
│   ├── MenuPanelView.swift            # 面板 UI
│   ├── PowerMonitor.swift             # IOKit 电源/电池状态
│   └── LoginItem.swift                # SMAppService 封装
├── Tests/CaffeineBarTests/
│   ├── AssertionModeTests.swift       # 参数矩阵 / 互斥 / 格式化 / rawValue 持久化
│   ├── QAVerificationTests.swift      # 真实 spawn 子进程验证参数与状态机
│   └── MenuPanelViewSmokeTests.swift  # 面板离屏渲染冒烟（ImageRenderer）
├── .gitignore
├── Resources/Info.plist
├── Resources/AppIcon.icns           # 由 tools/make-icon.swift 生成的 App 图标
├── tools/make-icon.swift            # 离屏绘制图标 -> iconset -> iconutil 打包 icns
├── .github/workflows/ci.yml         # CI：编译 + 测试 + 打包 + 校验产物
├── docs/images/panel.png            # README 配图
├── LICENSE
├── build.sh
└── README.md
```

## 已知限制

1. **定时模式下被强杀会残留子进程**：`SIGKILL` / `SIGTERM` 不会触发 `applicationWillTerminate`，
   定时模式的 caffeinate 会一直跑到 `-t` 到期为止（实测确认）。正常「退出 App」菜单会同步清理。
   不限时模式因为 `-w` 绑定了 App pid，任何方式退出都不会残留。
2. **登录项注册可能被系统拒绝**：ad-hoc 签名的 App 不在 `/Applications` 下时，`SMAppService`
   常常返回 `.notFound`。此时面板会显示可操作的原因，不会崩溃。想稳定自启，请把 App 放进
   `/Applications` 并用开发者证书签名。
3. **菜单栏图标着色**：macOS 把菜单栏图标当模板图像渲染，系统可能忽略 `foregroundStyle` 的色调。
   代码同时给了空心/实心区分，状态依然一眼可辨。
4. **`-s` 断言在电池供电下无效**：这是 caffeinate 的固有行为，面板会在电池供电时给出提示。
5. 面板内文案为中文，`CFBundleDevelopmentRegion` 设为 `zh_CN`。

## 为什么用 caffeinate 而不是 IOKit

更"干净"的原生做法是 `IOPMAssertionCreateWithName`：不产生子进程，直接向电源管理注册断言。
本项目选择调用 `caffeinate`，换来的是**过程完全可观察**——参数长什么样一眼可见，
`pmset -g assertions` 里能直接和进程对应上，活动监视器里也看得到。

代价是要自己管子进程生命周期，这也正是 `-w` 存在的原因：把子进程的存活绑到父进程身上，
由内核负责兜底回收。如果你要移植到其他场景，记住这一点比记住参数更重要。

## 许可证

MIT License，详见 [LICENSE](LICENSE)。欢迎 fork、提 issue、拿去改造。

