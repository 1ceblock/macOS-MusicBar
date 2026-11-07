// 生成 AppIcon.icns：苹果音乐风格的渐变圆角方块 + 音符
// 用法: swift Scripts/gen_icon.swift <输出目录>

import AppKit
import Foundation

let outputDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset")
try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func makeIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    // macOS 图标规范：内容占 80%，四周留白
    let inset = size * 0.098
    let body = rect.insetBy(dx: inset, dy: inset)
    let radius = body.width * 0.2237
    let path = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    // 阴影
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.045,
                  color: NSColor.black.withAlphaComponent(0.28).cgColor)
    NSColor.black.setFill()
    ctx.addPath(path)
    ctx.fillPath()
    ctx.restoreGState()

    // 渐变底色
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let colors = [
        NSColor(srgbRed: 1.00, green: 0.42, blue: 0.50, alpha: 1).cgColor,
        NSColor(srgbRed: 0.976, green: 0.129, blue: 0.235, alpha: 1).cgColor
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: body.minX, y: body.maxY),
                               end: CGPoint(x: body.maxX, y: body.minY),
                               options: [])
    }
    // 顶部高光
    let highlight = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [NSColor.white.withAlphaComponent(0.22).cgColor,
                                        NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                               locations: [0, 1])
    if let highlight {
        ctx.drawLinearGradient(highlight,
                               start: CGPoint(x: body.midX, y: body.maxY),
                               end: CGPoint(x: body.midX, y: body.midY),
                               options: [])
    }
    ctx.restoreGState()

    // 音符
    let symbolSize = size * 0.46
    let config = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {

        let symbolRect = NSRect(
            x: (size - symbol.size.width) / 2,
            y: (size - symbol.size.height) / 2 - size * 0.01,
            width: symbol.size.width,
            height: symbol.size.height
        )

        let tinted = NSImage(size: symbol.size)
        tinted.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: symbol.size).fill()
        symbol.draw(in: NSRect(origin: .zero, size: symbol.size),
                    from: .zero, operation: .destinationIn, fraction: 1.0)
        tinted.unlockFocus()

        tinted.draw(in: symbolRect)
    }

    image.unlockFocus()
    return image
}

func writePNG(_ image: NSImage, size: CGFloat, to url: URL) {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return }
    rep.size = NSSize(width: size, height: size)
    guard let data = rep.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: url)
}

let variants: [(name: String, pixels: CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

let cache = NSMutableDictionary()
for variant in variants {
    let key = NSNumber(value: Float(variant.pixels))
    let image: NSImage
    if let existing = cache[key] as? NSImage {
        image = existing
    } else {
        image = makeIcon(size: variant.pixels)
        cache[key] = image
    }
    writePNG(image, size: variant.pixels, to: outputDir.appendingPathComponent("\(variant.name).png"))
}

print("图标已生成: \(outputDir.path)")
