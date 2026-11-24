import AppKit

/// 在屏幕坐标处播一小团烟雾消散动画 + Dock「poof item off dock」音效。
/// 用于 app 药丸拖出移除成功时，给「放手」一个明确的视觉/听觉反馈
/// （跟 macOS 把图标拖出 Dock 移除时的表现一致）。
func playPoof(at screenPoint: NSPoint) {
    // 音效：Dock 移除 app 那一声；系统资源缺失时退回 Pop。
    let dockPoof = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif"
    if FileManager.default.fileExists(atPath: dockPoof),
       let sound = NSSound(contentsOfFile: dockPoof, byReference: false) {
        sound.play()
    } else {
        NSSound(named: .init("Pop"))?.play()
    }

    let side: CGFloat = 190
    let rect = NSRect(x: screenPoint.x - side / 2,
                      y: screenPoint.y - side / 2,
                      width: side, height: side)
    let window = NSPanel(contentRect: rect, styleMask: [.borderless],
                         backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .floating
    window.collectionBehavior = [.transient, .ignoresCycle]
    let host = PoofView(frame: NSRect(x: 0, y: 0, width: side, height: side))
    window.contentView = host
    window.orderFrontRegardless()
    host.animate()

    // 动画最长约 0.8s，留余量后关窗（闭包捕获 window，保证活到这时）。
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        window.orderOut(nil)
    }
}

/// 烟雾粒子宿主：一堆径向渐变的软圆，从中心向外炸开、略微上飘、放大并淡出。
private final class PoofView: NSView {
    /// 生成一张「中心灰白、边缘透明」的软圆，当烟雾粒子贴图。
    private static func puffImage(diameter: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: diameter, height: diameter))
        img.lockFocus()
        let center = NSPoint(x: diameter / 2, y: diameter / 2)
        if let grad = NSGradient(colors: [
            NSColor(white: 0.95, alpha: 0.9),
            NSColor(white: 0.86, alpha: 0.42),
            NSColor(white: 0.78, alpha: 0.0),
        ], atLocations: [0.0, 0.38, 1.0], colorSpace: .deviceRGB) {
            grad.draw(fromCenter: center, radius: 0,
                      toCenter: center, radius: diameter / 2, options: [])
        }
        img.unlockFocus()
        return img
    }

    func animate() {
        wantsLayer = true
        guard let root = layer else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let image = Self.puffImage(diameter: 64)
        let count = 18
        for i in 0..<count {
            let puff = CALayer()
            puff.contents = image
            let start: CGFloat = 24 + CGFloat.random(in: 0...16)
            puff.bounds = CGRect(x: 0, y: 0, width: start, height: start)
            puff.position = center
            puff.opacity = 0
            root.addSublayer(puff)

            // 均匀铺一圈角度 + 随机抖动，避免看着像规整的花瓣。
            let angle = CGFloat(i) / CGFloat(count) * 2 * .pi
                + CGFloat.random(in: -0.22...0.22)
            let radius: CGFloat = 36 + CGFloat.random(in: 0...26)
            let end = CGPoint(x: center.x + cos(angle) * radius,
                              y: center.y + sin(angle) * radius + 12) // 略微上飘
            let grow: CGFloat = 1.7 + CGFloat.random(in: 0...0.7)
            let delay = Double.random(in: 0...0.05)
            let duration = Double.random(in: 0.5...0.76)

            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = center
            move.toValue = end
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.35
            scale.toValue = grow
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.85
            fade.toValue = 0

            let group = CAAnimationGroup()
            group.animations = [move, scale, fade]
            group.duration = duration
            group.beginTime = CACurrentMediaTime() + delay
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            puff.add(group, forKey: "poof")
        }
    }
}
