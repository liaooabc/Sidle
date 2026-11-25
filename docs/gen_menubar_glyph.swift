import AppKit

// 精确复刻 App.swift makeMenuBarIcon(anchor: .leftCenter) 的几何：
// 18×18 基准、fill() 里 +1.7 偏移、以画布中心放大 1.35 倍。
// 输出透明底、1024×1024 的高分辨率图形（主体占 820，四周 102 透明边距）。
// 这样应用图标的竖线/药丸跟菜单栏图标是同一份代码画出来的，不会"看着不一样"。

let N = 4096                      // 4x 超采样
let side: CGFloat = 18
let margin = CGFloat(N) / 1024 * 102   // 对应 1024 里的 102px 边距
let scale = (CGFloat(N) - 2 * margin) / side
let grow: CGFloat = 1.35

guard let ctx = CGContext(data: nil, width: N, height: N, bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { exit(1) }

func fill(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat,
          color: CGColor, alpha: CGFloat = 1) {
    let rect = CGRect(x: (x + 1.7) * scale + margin,
                      y: (side - top - h) * scale + margin,
                      width: w * scale, height: h * scale)
    ctx.saveGState()
    ctx.setAlpha(alpha)
    ctx.setFillColor(color)
    // 原代码 corner = h/2，roundedRect 会自动 clamp 到 w/2（竖线因此是细胶囊）
    ctx.addPath(CGPath(roundedRect: rect,
                       cornerWidth: h / 2 * scale,
                       cornerHeight: h / 2 * scale, transform: nil))
    ctx.fillPath()
    ctx.restoreGState()
}

let ink = CGColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1)
let dim = CGColor(red: 0.66, green: 0.69, blue: 0.75, alpha: 1)

ctx.saveGState()
ctx.translateBy(x: CGFloat(N) / 2, y: CGFloat(N) / 2)
ctx.scaleBy(x: grow, y: grow)                  // .leftCenter 无镜像无旋转
ctx.translateBy(x: -CGFloat(N) / 2, y: -CGFloat(N) / 2)

fill(2.4, 5.1, 1.6, 7.6, color: ink)           // 屏幕边缘竖线（小夭要求收短变细一点）
fill(6.5, 4.5, 4.3, 1.6, color: dim)           // 上药丸（淡）
fill(7.2, 8.15, 5.2, 1.7, color: ink)          // 中药丸（实心、更靠右）
fill(6.5, 11.9, 4.3, 1.6, color: dim)          // 下药丸（淡）
ctx.restoreGState()

guard let cg = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: cg)
guard let tiff = rep.representation(using: .png, properties: [:]) else { exit(1) }
let out = URL(fileURLWithPath: "/Users/hushixiong/Documents/我的软件/Sidle/docs/icon-menubar-exact-glyph.png")
try? tiff.write(to: out)
print("saved \(out.path)")
