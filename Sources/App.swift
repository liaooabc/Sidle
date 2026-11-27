import AppKit
import SwiftUI

/// 手写入口而不是 `SwiftUI.App`：这个 app 是 accessory（无 Dock 图标），
/// SwiftUI 的 `Settings` scene 会往菜单栏塞一个「设置…」，点开却是一张空窗口；
/// 菜单栏、⌘, 这些自己管反而更可控。
@main
enum OrbitApp {
    private static var delegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let controller = RingController()
    private let store = SettingsStore()
    private lazy var settingsWindow = SettingsWindowController(store: store, controller: controller)
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let bundleID = Bundle.main.bundleIdentifier ?? "com.hushixiong.Orbit"
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            NSApp.terminate(nil)
            return
        }

        restorePreferences()

        // 调试钩子：环境变量 / 启动参数覆盖吸附位置与尺寸，方便截图验版面。
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        if let raw = env["ORBIT_ANCHOR"] ?? argValue("--anchor", in: args),
           let value = Anchor(rawValue: raw) {
            controller.anchor = value
        }
        if let raw = env["ORBIT_SIZE"] {
            controller.metrics = RingMetrics.preset(raw)
        }

        store.bind(controller)
        // 全局热键：Carbon 回调切回主线程后走这里，跟菜单栏点击共用 toggle 语义。
        HotKeyManager.shared.onTrigger = { [weak self] in
            self?.controller.toggleFromMenuBar()
        }
        // 空页提示的「去设置添加 app」：打开设置并直接落到「面板」页。
        controller.onOpenSettings = { [weak self] in self?.openSettingsPanels() }
        // 吸附点一变就换菜单栏图标：朝向表示贴哪条边，高亮药丸表示沿边的上/中/下。
        controller.onAnchorChanged = { [weak self] anchor in
            guard let self else { return }
            self.statusItem?.button?.image = self.makeMenuBarIcon(anchor: anchor)
        }
        installMainMenu()
        controller.start()
        installStatusItem()

        if env["ORBIT_DEMO"] != nil || args.contains("--demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.controller.presentForPreview()
            }
        }
        if args.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.openSettings()
            }
        }
    }

    // MARK: URL scheme — sidle://open · sidle://page/<id或名> · sidle://launch/<bundleID或名>

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handleSidleURL(url) }
    }

    /// 解析 sidle:// 链接并派发到拨盘统一入口。兼容两种写法：
    /// sidle://launch/com.apple.Safari 与 sidle:///launch/com.apple.Safari。
    private func handleSidleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "sidle",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return }

        // host + path 拼成一段段命令，逐段百分号解码（中文页名/App 名）。
        var parts: [String] = []
        if let host = comps.host, !host.isEmpty {
            parts.append(host.removingPercentEncoding ?? host)
        }
        parts += comps.path.split(separator: "/")
            .map { $0.removingPercentEncoding ?? String($0) }
        guard let verb = parts.first?.lowercased() else {
            // 裸 sidle:// 也当呼出。
            controller.revealFromExternal()
            return
        }
        let arg = parts.count > 1 ? parts[1] : ""

        switch verb {
        case "open", "show", "present":
            controller.revealFromExternal()
        case "page":
            if arg.isEmpty { controller.revealFromExternal() }
            else { controller.openPage(fromExternal: arg) }
        case "launch", "app":
            if arg.isEmpty { controller.revealFromExternal() }
            else { controller.launchApp(fromExternal: arg) }
        default:
            break
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 从 `--anchor=leftCenter` 这种参数里取值。
    private func argValue(_ name: String, in args: [String]) -> String? {
        for arg in args where arg.hasPrefix(name + "=") {
            return String(arg.dropFirst(name.count + 1))
        }
        return nil
    }

    // MARK: 偏好

    private func restorePreferences() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: PrefKey.anchor),
           let value = Anchor(rawValue: raw),
           Anchor.sideAnchors.contains(value) {
            controller.anchor = value
        }
        controller.metrics = RingMetrics.preset(defaults.string(forKey: PrefKey.size) ?? "medium")
        let dwell = defaults.double(forKey: PrefKey.dwell)
        controller.dwell = dwell > 0 ? dwell : 0.14
        // 滚动音效：bool(forKey:) 没存过返回 false，用 object 判空区分「没设过」。
        if defaults.object(forKey: PrefKey.soundEnabled) != nil {
            controller.soundEnabled = defaults.bool(forKey: PrefKey.soundEnabled)
        }
        let vol = defaults.float(forKey: PrefKey.soundVolume)
        controller.soundVolume = vol > 0 ? vol : 0.5
        // 靠边把手：bool(forKey:) 没存过返回 false，用 object 判空区分「没设过」（缺省开）。
        if defaults.object(forKey: PrefKey.edgeHandle) != nil {
            controller.edgeHandleEnabled = defaults.bool(forKey: PrefKey.edgeHandle)
        }
    }

    // MARK: 菜单栏

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = makeMenuBarIcon(anchor: controller.anchor)
            button.setAccessibilityLabel("Sidle")
            // 左右键都走 button 的 action，自己在 statusItemClicked 里分流：
            // 左键 toggle 面板，右键弹菜单。不能给 item.menu 赋值——那会让左键被系统拿去弹菜单。
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self
            button.action = #selector(statusItemClicked(_:))
        }

        statusMenu = makeStatusMenu()
        statusItem = item
    }

    /// 每次弹菜单都重建一次：图标按当前外观染色，深浅模式切换后立即跟上。
    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem("关于 Sidle", symbol: "info.circle", action: #selector(showAbout)))
        // 「设置」系统会自动配齿轮图标，不用再加，交给系统。
        menu.addItem(menuItem("设置 Sidle", symbol: nil, action: #selector(openSettings), key: ","))
        menu.addItem(menuItem("重新扫描", symbol: "arrow.triangle.2.circlepath", action: #selector(rescan)))
        menu.addItem(menuItem("检测更新", symbol: "bell", action: #selector(checkForUpdates)))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 Sidle", symbol: "power", action: #selector(quit), key: "q"))
        return menu
    }

    /// 菜单项前面放一个 SF Symbol。关键：不走 NSMenuItem.image（这个 popUpMenu 不渲染它），
    /// 而是把栅格化的符号塞进标题的 NSTextAttachment——走文本渲染，必定显示。
    /// 全部符号统一 16pt 见方、同一基线，大小自然一致。symbol 传 nil 交给系统自配（「设置」齿轮）。
    ///
    /// 颜色必须跟菜单文字一致（深色白、浅色黑）：以前设 isTemplate=true 指望菜单染色，
    /// 但 attributedTitle 里的附件不吃这套，画出来永远是黑的——深色菜单上几乎看不见。
    /// 现在按当前外观取 .labelColor，栅格化时直接染成那个色；每次弹菜单都重建，
    /// 所以系统深浅色切换后立刻跟上，跟系统自配的「设置」齿轮同色。
    private func menuItem(_ title: String, symbol: String?,
                          action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        guard let symbol,
              let sf = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        else { return item }

        let side: CGFloat = 16
        // SF Symbol 在 lockFocus 里画出来恒为黑色（setFill / template 染色都不吃），
        // 所以先画一张黑白图当 alpha 遮罩，再用 CGContext 按文字色填充它的形状。
        let mask = NSImage(size: NSSize(width: side, height: side))
        mask.lockFocus()
        let w = sf.size.width, h = sf.size.height
        sf.draw(in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        mask.unlockFocus()
        guard let maskCG = mask.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return item }

        // 不用 labelColor.usingColorSpace：动态色经 deviceRGB 静态转换会丢掉外观，
        // 深色下仍返回黑色。effectiveAppearance 能正确识别，直接按它选黑白。
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint = (dark ? NSColor.white : NSColor.black).cgColor
        let px = Int(side)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return item }
        ctx.clip(to: CGRect(x: 0, y: 0, width: px, height: px), mask: maskCG)
        ctx.setFillColor(tint)
        ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
        guard let tintedCG = ctx.makeImage() else { return item }
        let raster = NSImage(cgImage: tintedCG, size: NSSize(width: side, height: side))
        // 已按文字色画好，不能再让系统当 template 二次染色。
        raster.isTemplate = false

        let attachment = NSTextAttachment()
        attachment.image = raster
        attachment.bounds = NSRect(x: 0, y: -3, width: side, height: side)
        let attributed = NSMutableAttributedString(attachment: attachment)
        attributed.append(NSAttributedString(string: "  " + title))
        item.attributedTitle = attributed
        return item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let isRight = (NSApp.currentEvent?.type == .rightMouseUp
                       || NSApp.currentEvent?.type == .rightMouseDown)
        if isRight {
            if let item = statusItem {
                // 每次重建：图标按当前外观染色，深浅模式切换后立刻跟文字同色。
                let menu = makeStatusMenu()
                statusMenu = menu
                item.popUpMenu(menu)
            }
        } else {
            controller.toggleFromMenuBar()
        }
    }

    /// 菜单栏图标的简化版：屏幕边缘竖线 + 三颗药丸，中间那颗更靠右。
    /// 按面板吸附的边变形，扫一眼菜单栏就知道面板现在在哪条边：
    /// 左=原样（竖线在左、药丸朝右），右=水平镜像，上下=旋转 90°。
    /// 菜单栏图标：竖线表示贴边，三颗药丸从上到下对应「上/中/下」三个吸附位。
    /// 当前位置那颗画实心、另两颗淡下去（template 图标按 alpha 染色，深浅主题都清楚）。
    /// 朝向表示贴哪条边（左原样 / 右镜像 / 上下旋转），高亮表示沿边停在哪一段。
    private func makeMenuBarIcon(anchor: Anchor) -> NSImage {
        let edge = anchor.edge
        // 上下边只有一个居中锚点，图标旋转后三颗是横排，没有上中下之分 → 不高亮。
        let highlight: Int?
        switch anchor {
        case .leftTop, .rightTop:       highlight = 0
        case .leftCenter, .rightCenter: highlight = 1
        case .leftBottom, .rightBottom: highlight = 2
        case .topCenter, .bottomCenter: highlight = nil
        }

        let side: CGFloat = 18
        let image = NSImage(size: NSSize(width: side, height: side))
        for scale in [1, 2] {
            let pixels = Int(side) * scale
            guard let ctx = CGContext(data: nil, width: pixels, height: pixels,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { continue }

            func fill(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat,
                      alpha: CGFloat = 1) {
                let s = CGFloat(scale)
                // 图形在 18×18 里偏左，先右移 1.7 让视觉居中
                let rect = CGRect(x: (x + 1.7) * s, y: (side - top - h) * s,
                                  width: w * s, height: h * s)
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: alpha))
                ctx.addPath(CGPath(roundedRect: rect,
                                   cornerWidth: h / 2 * s,
                                   cornerHeight: h / 2 * s,
                                   transform: nil))
                ctx.fillPath()
            }

            // 以画布中心为原点做整体变换：放大 + 按吸附边镜像/旋转。
            // 基准图形是「贴左边」的样子（竖线在左、药丸朝右）：
            //   右 → 水平镜像（竖线在右、药丸朝左）
            //   下 → 旋转 +90°（竖线在下、药丸朝上）
            //   上 → 旋转 -90°（竖线在上、药丸朝下）
            let grow: CGFloat = 1.35
            ctx.saveGState()
            ctx.translateBy(x: side / 2 * CGFloat(scale), y: side / 2 * CGFloat(scale))
            if edge == .right { ctx.scaleBy(x: -1, y: 1) }            // 左右镜像
            if edge == .bottom { ctx.rotate(by: .pi / 2) }            // 贴下边：竖线转到下方
            if edge == .top { ctx.rotate(by: -.pi / 2) }              // 贴上边：竖线转到上方
            ctx.scaleBy(x: grow, y: grow)
            ctx.translateBy(x: -side / 2 * CGFloat(scale), y: -side / 2 * CGFloat(scale))

            // 屏幕边缘的竖线
            fill(2.2, 4.2, 2.0, 9.6)
            // 三颗药丸：当前位置那颗实心，另两颗淡下去；中间那颗长一点，暗示弧线。
            let dim: CGFloat = 0.3
            fill(6.5,  4.5,  4.3, 1.6, alpha: highlight == 0 ? 1 : dim)  // 上
            fill(7.2,  8.15, 5.2, 1.7, alpha: highlight == 1 ? 1 : dim)  // 中
            fill(6.5, 11.9,  4.3, 1.6, alpha: highlight == 2 ? 1 : dim)  // 下

            ctx.restoreGState()

            guard let cgImage = ctx.makeImage() else { continue }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = NSSize(width: side, height: side)
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        return image
    }

    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Sidle")
        appMenu.addItem(withTitle: "关于 Sidle",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Sidle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Sidle", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化",
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    // MARK: 动作

    @objc private func openSettings() {
        settingsWindow.show()
    }

    /// 空页提示按钮用：打开设置并定位到「面板」页，方便直接勾选 app。
    private func openSettingsPanels() {
        settingsWindow.show(section: .panels)
    }

    @objc private func preview() {
        controller.flashPreview()
    }

    @objc private func rescan() {
        controller.reloadApps(force: true)
        store.refreshCount()
    }

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 打开 GitHub 上最新 release 的 API，取 tag_name 跟本机版本比。
    /// 有新版就弹窗给「去看看」按钮打开 releases 页；没新版 / 网络失败也给明确反馈。
    @objc private func checkForUpdates() {
        let local = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let releasesPage = "https://github.com/liaooabc/Sidle/releases"
        guard let url = URL(string: "https://api.github.com/repos/liaooabc/Sidle/releases/latest") else {
            NSWorkspace.shared.open(URL(string: releasesPage)!)
            return
        }
        URLSession.shared.dataTask(with: url) { data, response, error in
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "检测更新"
                var remote: String?
                if let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let tag = json["tag_name"] as? String {
                    remote = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                }
                if let remote, remote.compare(local, options: .numeric) == .orderedDescending {
                    alert.informativeText = "发现新版本 \(remote)，当前是 \(local)。是否打开发布页下载？"
                    alert.addButton(withTitle: "去看看")
                    alert.addButton(withTitle: "稍后")
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(URL(string: releasesPage)!)
                    }
                } else if remote != nil {
                    alert.informativeText = "当前已是最新版本 \(local)。"
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                } else {
                    // 没网 / API 限流 / 还没发过 release：直接给个入口，别让用户以为没反应。
                    alert.informativeText = "当前版本 \(local)。暂时没能读到最新版本信息，要打开发布页看看吗？"
                    alert.addButton(withTitle: "打开发布页")
                    alert.addButton(withTitle: "稍后")
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(URL(string: releasesPage)!)
                    }
                }
            }
        }.resume()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
