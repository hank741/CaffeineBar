#!/usr/bin/env swift
//
//  make-icon.swift
//  CaffeineBar
//
//  用 AppKit + Core Graphics 离屏绘制 App 图标，产出标准 macOS iconset 并转成 .icns。
//
//  用法（在项目根目录或任意目录均可）：
//      swift tools/make-icon.swift
//
//  产物：
//      build/CaffeineBar.iconset/   （10 张 PNG，16pt..512pt @1x/@2x）
//      Resources/AppIcon.icns       （由 iconutil 打包）
//
//  绘制规格（由设计定稿，请勿随意调整配色）：
//      - 画布 1024x1024，圆角半径 = 边长 * 22.37%（squircle 近似）
//      - 底色：垂直渐变 #1C2541（顶） -> #0B132B（底）
//      - 顶部高光：y=100%..45% 的白色线性渐变，alpha 8% -> 0
//      - 杯身光晕：中心偏上一枚径向渐变圆，#FFB340 alpha 25% -> 0，半径约 38%
//      - 主体：SF Symbol "cup.and.saucer.fill"，暖色垂直渐变 #FFC46B（顶） -> #FF8A00（底），
//             通过符号 alpha 遮罩 + 渐变填充实现；符号高约 46%，居中后整体上移 3%
//
//  所有尺寸都由同一套矢量绘制逻辑重新光栅化（scale = 边长/1024），
//  不是把小图拉伸，因此小尺寸下依然是重新绘制的清晰边缘。
//
//  仅依赖系统框架（AppKit / CoreGraphics / Foundation），无第三方依赖。
//

import AppKit
import CoreGraphics
import Foundation

// MARK: - 设计常量
//
// 设计稿基于 1024x1024 的逻辑画布，下面所有比例常量都相对于「当前画布边长」，
// 因此每个输出尺寸都是按同一套比例重新光栅化的，而不是把 1024 的图缩下去。

/// 圆角半径占画布边长的比例。
private let cornerRadiusRatio: CGFloat = 0.2237

/// 主体符号高度占画布边长的比例。
private let symbolHeightRatio: CGFloat = 0.46

/// 主体符号整体上移量占画布边长的比例。
private let symbolLiftRatio: CGFloat = 0.03

/// 杯身光晕半径占画布边长的比例。
private let glowRadiusRatio: CGFloat = 0.38

/// 杯身光晕圆心纵向位置占画布边长的比例（0.5 为正中，>0.5 表示偏上）。
private let glowCenterYRatio: CGFloat = 0.56

/// 高光渐变的终点纵向位置占画布边长的比例。
private let highlightEndYRatio: CGFloat = 0.45

/// SF Symbol 名称。
private let symbolName: String = "cup.and.saucer.fill"

// MARK: - 配色

/// 单色（sRGB 分量 0...255）。
private struct RGB {
  let red: CGFloat
  let green: CGFloat
  let blue: CGFloat

  init(_ red: Int, _ green: Int, _ blue: Int) {
    self.red = CGFloat(red) / 255.0
    self.green = CGFloat(green) / 255.0
    self.blue = CGFloat(blue) / 255.0
  }

  /// 生成带指定不透明度的 sRGB 颜色。
  func color(alpha: CGFloat) -> CGColor {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CGColor(
      colorSpace: space,
      components: [red, green, blue, alpha]
    ) ?? CGColor(gray: 0.0, alpha: alpha)
  }
}

private enum Palette {
  /// 底色渐变：顶部深夜蓝。
  static let backgroundTop = RGB(0x1C, 0x25, 0x41)
  /// 底色渐变：底部更深的夜蓝。
  static let backgroundBottom = RGB(0x0B, 0x13, 0x2B)
  /// 杯身光晕暖光。
  static let glow = RGB(0xFF, 0xB3, 0x40)
  /// 符号渐变：顶部暖金。
  static let symbolTop = RGB(0xFF, 0xC4, 0x6B)
  /// 符号渐变：底部暖橙。
  static let symbolBottom = RGB(0xFF, 0x8A, 0x00)
  /// 顶部玻璃高光。
  static let highlight = RGB(0xFF, 0xFF, 0xFF)
}

// MARK: - 错误

private enum IconError: Error, CustomStringConvertible {
  case symbolUnavailable(String)
  case configurationFailed(String)
  case bitmapCreationFailed(Int)
  case contextCreationFailed(Int)
  case maskCreationFailed(Int)
  case pngEncodingFailed(Int)
  case icnsGenerationFailed(String)
  case iconsetVerificationFailed(String)

  var description: String {
    switch self {
    case .symbolUnavailable(let name):
      return "无法取得 SF Symbol \"\(name)\"（返回 nil），请确认系统版本支持该符号。"
    case .configurationFailed(let name):
      return "无法为 SF Symbol \"\(name)\" 应用 SymbolConfiguration。"
    case .bitmapCreationFailed(let side):
      return "创建 \(side)x\(side) 位图失败。"
    case .contextCreationFailed(let side):
      return "创建 \(side)x\(side) 绘图上下文失败。"
    case .maskCreationFailed(let side):
      return "创建 \(side)x\(side) 符号遮罩失败。"
    case .pngEncodingFailed(let side):
      return "\(side)x\(side) PNG 编码失败。"
    case .icnsGenerationFailed(let message):
      return "iconutil 打包 .icns 失败：\(message)"
    case .iconsetVerificationFailed(let message):
      return "iconset 校验失败：\(message)"
    }
  }
}

// MARK: - 符号遮罩

/// 负责把 SF Symbol 光栅化成一个纯 alpha 遮罩位图（RGB 恒为黑，只取 alpha 通道）。
private struct SymbolMask {
  /// 遮罩像素图。
  let image: CGImage
  /// 遮罩点尺寸（与像素图的 1x 尺寸一致）。
  let size: CGSize

  /// 以 `targetHeight`（点）为目标高度光栅化符号。
  ///
  /// - Parameters:
  ///   - base: 未配置的原始符号图像。
  ///   - targetHeight: 期望的渲染高度（单位与画布一致）。
  /// - Throws: `IconError`
  static func make(base: NSImage, targetHeight: CGFloat) throws -> SymbolMask {
    // 1) 先用一个基准 pointSize 测量「pointSize -> 高度」的线性系数。
    let probePointSize: CGFloat = 100.0
    let probeImage = try configured(base: base, pointSize: probePointSize)
    let probeHeight = probeImage.size.height
    guard probeHeight > 0 else {
      throw IconError.configurationFailed(symbolName)
    }
    let heightPerPointSize = probeHeight / probePointSize

    // 2) 反解出需要的 pointSize，并再次应用配置。
    let pointSize = max(1.0, targetHeight / heightPerPointSize)
    let symbolImage = try configured(base: base, pointSize: pointSize)

    // 3) 把符号画进一张位图，拿到它的 alpha 遮罩。
    let pixelWidth = max(1, Int(symbolImage.size.width.rounded()))
    let pixelHeight = max(1, Int(symbolImage.size.height.rounded()))

    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      )
    else {
      throw IconError.maskCreationFailed(pixelWidth)
    }
    rep.size = NSSize(width: pixelWidth, height: pixelHeight)

    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
      throw IconError.maskCreationFailed(pixelWidth)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    graphicsContext.imageInterpolation = .high
    symbolImage.draw(
      in: NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
      from: .zero,
      operation: .sourceOver,
      fraction: 1.0
    )
    graphicsContext.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = rep.cgImage else {
      throw IconError.maskCreationFailed(pixelWidth)
    }

    return SymbolMask(
      image: cgImage,
      size: CGSize(width: pixelWidth, height: pixelHeight)
    )
  }

  /// 应用 `.regular` 字重的 `SymbolConfiguration`。
  private static func configured(base: NSImage, pointSize: CGFloat) throws -> NSImage {
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    guard let configuredImage = base.withSymbolConfiguration(configuration) else {
      throw IconError.configurationFailed(symbolName)
    }
    return configuredImage
  }
}

// MARK: - 图标绘制

/// 一次性绘制器：持有符号遮罩缓存，按需为每种尺寸重新光栅化。
private final class IconRenderer {
  private let baseSymbol: NSImage
  private var maskCache: [CGFloat: SymbolMask] = [:]

  init() throws {
    guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else {
      throw IconError.symbolUnavailable(symbolName)
    }
    self.baseSymbol = symbol
  }

  /// 绘制指定边长的图标（像素），返回 CGImage。
  ///
  /// - Parameter side: 目标画布边长（像素 = 点，72dpi）。
  /// - Throws: `IconError`
  func render(side: Int) throws -> CGImage {
    let extent: CGFloat = CGFloat(side)

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
      throw IconError.contextCreationFailed(side)
    }
    guard
      let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      throw IconError.contextCreationFailed(side)
    }

    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    context.clear(CGRect(x: 0, y: 0, width: extent, height: extent))

    // 1) 裁剪到圆角矩形（squircle 近似），圆角外保持透明。
    context.saveGState()
    let radius = cornerRadiusRatio * extent
    let bodyPath = CGPath(
      roundedRect: CGRect(x: 0, y: 0, width: extent, height: extent),
      cornerWidth: radius,
      cornerHeight: radius,
      transform: nil
    )
    context.addPath(bodyPath)
    context.clip()

    // 2) 底色垂直渐变：底部 #0B132B -> 顶部 #1C2541。
    drawBackground(in: context, extent: extent)

    // 3) 顶部玻璃高光：y=100%..45%，白色 alpha 8% -> 0。
    drawHighlight(in: context, extent: extent)

    // 4) 杯身光晕：中心偏上的暖光径向渐变。
    drawGlow(in: context, extent: extent)

    // 5) 主体符号：暖色渐变 + 符号 alpha 遮罩。
    try drawSymbol(in: context, extent: extent)

    context.restoreGState()

    guard let image = context.makeImage() else {
      throw IconError.bitmapCreationFailed(side)
    }
    return image
  }

  /// 底色垂直渐变。
  private func drawBackground(in context: CGContext, extent: CGFloat) {
    guard
      let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [
          Palette.backgroundBottom.color(alpha: 1.0),
          Palette.backgroundTop.color(alpha: 1.0),
        ] as CFArray,
        locations: [0.0, 1.0]
      )
    else {
      return
    }
    context.drawLinearGradient(
      gradient,
      start: CGPoint(x: 0, y: 0),
      end: CGPoint(x: 0, y: extent),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
  }

  /// 顶部玻璃高光：从画布顶端到 45% 高度的白色渐变，alpha 由 8% 衰减到 0。
  private func drawHighlight(in context: CGContext, extent: CGFloat) {
    guard
      let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [
          Palette.highlight.color(alpha: 0.0),
          Palette.highlight.color(alpha: 0.08),
        ] as CFArray,
        locations: [0.0, 1.0]
      )
    else {
      return
    }
    // 渐变区间之外不绘制，避免高光渗到下半部分。
    context.drawLinearGradient(
      gradient,
      start: CGPoint(x: 0, y: highlightEndYRatio * extent),
      end: CGPoint(x: 0, y: extent),
      options: []
    )
  }

  /// 杯身光晕：中心偏上的径向渐变暖光。
  private func drawGlow(in context: CGContext, extent: CGFloat) {
    guard
      let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [
          Palette.glow.color(alpha: 0.25),
          Palette.glow.color(alpha: 0.0),
        ] as CFArray,
        locations: [0.0, 1.0]
      )
    else {
      return
    }
    let center = CGPoint(x: 0.5 * extent, y: glowCenterYRatio * extent)
    context.drawRadialGradient(
      gradient,
      startCenter: center,
      startRadius: 0.0,
      endCenter: center,
      endRadius: glowRadiusRatio * extent,
      options: []
    )
  }

  /// 主体符号：先用暖色垂直渐变铺满符号外框，再用符号 alpha 遮罩裁出杯形。
  ///
  /// 实现上先把「渐变 + 遮罩」合成到一张独立的离屏位图，再整张贴回主画布。
  /// 直接在主画布上做 destinationIn 需要先裁剪到符号外框，而裁剪边缘会留下
  /// 一圈半透明的 Antialiasing 接缝；离屏合成则完全避开这个接缝。
  private func drawSymbol(in context: CGContext, extent: CGFloat) throws {
    let targetHeight = symbolHeightRatio * extent
    let mask = try symbolMask(targetHeight: targetHeight)

    let pixelWidth = Int(mask.size.width.rounded())
    let pixelHeight = Int(mask.size.height.rounded())
    guard pixelWidth > 0, pixelHeight > 0 else {
      throw IconError.maskCreationFailed(1)
    }

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
      throw IconError.contextCreationFailed(pixelWidth)
    }
    guard
      let symbolContext = CGContext(
        data: nil,
        width: pixelWidth,
        height: pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      throw IconError.contextCreationFailed(pixelWidth)
    }

    symbolContext.setShouldAntialias(true)
    symbolContext.interpolationQuality = .high
    symbolContext.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

    if
      let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
          Palette.symbolBottom.color(alpha: 1.0),
          Palette.symbolTop.color(alpha: 1.0),
        ] as CFArray,
        locations: [0.0, 1.0]
      )
    {
      symbolContext.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: 0, y: CGFloat(pixelHeight)),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
    }

    // 用符号自身的不透明度作为蒙版，把渐变裁成杯形。
    symbolContext.setBlendMode(.destinationIn)
    symbolContext.draw(
      mask.image,
      in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
    )
    symbolContext.setBlendMode(.normal)

    guard let filledSymbol = symbolContext.makeImage() else {
      throw IconError.bitmapCreationFailed(pixelWidth)
    }

    // 贴回主画布：水平垂直居中后整体上移。
    let center = CGPoint(
      x: 0.5 * extent,
      y: 0.5 * extent + symbolLiftRatio * extent
    )
    let drawRect = CGRect(
      x: center.x - mask.size.width / 2.0,
      y: center.y - mask.size.height / 2.0,
      width: mask.size.width,
      height: mask.size.height
    )

    context.saveGState()
    context.interpolationQuality = .high
    context.draw(filledSymbol, in: drawRect)
    context.restoreGState()
  }

  /// 取指定目标高度的符号遮罩（同一高度复用，避免重复光栅化）。
  private func symbolMask(targetHeight: CGFloat) throws -> SymbolMask {
    if let cached = maskCache[targetHeight] {
      return cached
    }
    let mask = try SymbolMask.make(base: baseSymbol, targetHeight: targetHeight)
    maskCache[targetHeight] = mask
    return mask
  }
}

// MARK: - 输出

/// 一个 iconset 条目：文件名 + 像素边长。
private struct IconsetEntry {
  let fileName: String
  let pixelSide: Int
}

/// 标准 macOS iconset 的 10 个条目。
private let iconsetEntries: [IconsetEntry] = [
  IconsetEntry(fileName: "icon_16x16.png", pixelSide: 16),
  IconsetEntry(fileName: "icon_16x16@2x.png", pixelSide: 32),
  IconsetEntry(fileName: "icon_32x32.png", pixelSide: 32),
  IconsetEntry(fileName: "icon_32x32@2x.png", pixelSide: 64),
  IconsetEntry(fileName: "icon_128x128.png", pixelSide: 128),
  IconsetEntry(fileName: "icon_128x128@2x.png", pixelSide: 256),
  IconsetEntry(fileName: "icon_256x256.png", pixelSide: 256),
  IconsetEntry(fileName: "icon_256x256@2x.png", pixelSide: 512),
  IconsetEntry(fileName: "icon_512x512.png", pixelSide: 512),
  IconsetEntry(fileName: "icon_512x512@2x.png", pixelSide: 1024),
]

/// 解析项目根目录（本脚本位于 <root>/tools/make-icon.swift）。
private func resolveProjectRoot() -> URL {
  let scriptPath = URL(fileURLWithPath: #filePath)
  let absoluteScript = scriptPath.standardizedFileURL
  if absoluteScript.path.hasPrefix("/") {
    return absoluteScript.deletingLastPathComponent().deletingLastPathComponent()
  }
  let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
  return cwd.appendingPathComponent(#filePath)
    .standardizedFileURL
    .deletingLastPathComponent()
    .deletingLastPathComponent()
}

/// 把 CGImage 编码成 PNG 数据。
private func pngData(from image: CGImage, pixelSide: Int) throws -> Data {
  let rep = NSBitmapImageRep(cgImage: image)
  rep.size = NSSize(width: pixelSide, height: pixelSide)
  guard let data = rep.representation(using: .png, properties: [:]) else {
    throw IconError.pngEncodingFailed(pixelSide)
  }
  return data
}

/// 用 iconutil 把 iconset 目录打包成 .icns。
private func runIconutil(iconsetURL: URL, outputURL: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
  process.arguments = [
    "-c", "icns",
    iconsetURL.path,
    "-o", outputURL.path,
  ]

  let errorPipe = Pipe()
  process.standardError = errorPipe
  process.standardOutput = Pipe()

  do {
    try process.run()
  } catch {
    throw IconError.icnsGenerationFailed("无法启动 iconutil：\(error.localizedDescription)")
  }
  process.waitUntilExit()

  let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
  let errorText = String(data: errorData, encoding: .utf8) ?? ""
  guard process.terminationStatus == 0 else {
    throw IconError.icnsGenerationFailed(
      "退出码 \(process.terminationStatus)；\(errorText.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
  }
}

/// 校验 iconset 目录里 10 个文件都在。
private func verifyIconset(at iconsetURL: URL) throws {
  let fileManager = FileManager.default
  let missing = iconsetEntries.compactMap { entry -> String? in
    let fileURL = iconsetURL.appendingPathComponent(entry.fileName)
    return fileManager.fileExists(atPath: fileURL.path) ? nil : entry.fileName
  }
  if !missing.isEmpty {
    throw IconError.iconsetVerificationFailed("缺少文件：\(missing.joined(separator: ", "))")
  }
}

/// 人类可读的字节数。
private func formatBytes(_ bytes: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

// MARK: - 入口

private func main() throws {
  let fileManager = FileManager.default
  let projectRoot = resolveProjectRoot()

  let buildDirectory = projectRoot.appendingPathComponent("build", isDirectory: true)
  let iconsetURL = buildDirectory.appendingPathComponent("CaffeineBar.iconset", isDirectory: true)
  let resourcesDirectory = projectRoot.appendingPathComponent("Resources", isDirectory: true)
  let icnsURL = resourcesDirectory.appendingPathComponent("AppIcon.icns")

  print("==> 项目根目录：\(projectRoot.path)")

  // 清理旧的 iconset，保证结果可复现（不留上一次的残留文件）。
  if fileManager.fileExists(atPath: iconsetURL.path) {
    try fileManager.removeItem(at: iconsetURL)
  }
  try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
  try fileManager.createDirectory(at: resourcesDirectory, withIntermediateDirectories: true)

  let renderer = try IconRenderer()

  print("==> 绘制 iconset（\(iconsetEntries.count) 个尺寸）")
  var rendered: Set<Int> = []
  for entry in iconsetEntries {
    let image = try renderer.render(side: entry.pixelSide)
    let data = try pngData(from: image, pixelSide: entry.pixelSide)
    let fileURL = iconsetURL.appendingPathComponent(entry.fileName)
    try data.write(to: fileURL)
    rendered.insert(entry.pixelSide)
    print("    \(entry.fileName)  \(entry.pixelSide)x\(entry.pixelSide)  \(formatBytes(data.count))")
  }

  try verifyIconset(at: iconsetURL)
  print("    已生成独立像素尺寸：\(rendered.sorted().map(String.init).joined(separator: ", "))")

  print("==> iconutil -c icns \(iconsetURL.lastPathComponent) -o Resources/AppIcon.icns")
  if fileManager.fileExists(atPath: icnsURL.path) {
    try fileManager.removeItem(at: icnsURL)
  }
  try runIconutil(iconsetURL: iconsetURL, outputURL: icnsURL)

  let attributes = try fileManager.attributesOfItem(atPath: icnsURL.path)
  let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
  print("==> 完成：\(icnsURL.path)（\(formatBytes(size))）")
}

do {
  try main()
} catch {
  let message: String
  if let iconError = error as? IconError {
    message = iconError.description
  } else {
    message = error.localizedDescription
  }
  FileHandle.standardError.write(Data("make-icon 失败：\(message)\n".utf8))
  exit(1)
}
