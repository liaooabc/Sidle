import AppKit
import SwiftUI

/// sidle:// URL scheme 的解析结果。解析与派发分离，纯函数部分可单测（Tier 3）。
enum SidleCommand: Equatable {
    case reveal
    case page(String)
    case launch(String)

    /// 解析 sidle:// 链接。兼容 sidle://launch/x 与 sidle:///launch/x 两种写法，
    /// host + path 逐段百分号解码（中文页名 / App 名）；裸 sidle:// 当呼出。
    /// 非 sidle scheme / 未知动词返回 nil（不派发）。
    static func parse(_ url: URL) -> SidleCommand? {
        // 改名后同时认 slide:// 与旧的 sidle://，老链接不断。
        guard let scheme = url.scheme?.lowercased(), scheme == "slide" || scheme == "sidle",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        var parts: [String] = []
        if let host = comps.host, !host.isEmpty {
            parts.append(host.removingPercentEncoding ?? host)
        }
        parts += comps.path.split(separator: "/")
            .map { $0.removingPercentEncoding ?? String($0) }
        guard let verb = parts.first?.lowercased() else { return .reveal }
        let arg = parts.count > 1 ? parts[1] : ""

        switch verb {
        case "open", "show", "present": return .reveal
        case "page": return arg.isEmpty ? .reveal : .page(arg)
        case "launch", "app": return arg.isEmpty ? .reveal : .launch(arg)
        default: return nil
        }
    }
}

/// 手写入口而不是 `SwiftUI.App`：这个 app 是 accessory（无 Dock 图标），
/// SwiftUI 的 `Settings` scene 会往菜单栏塞一个「设置…」，点开却是一张空窗口；
/// 菜单栏、⌘, 这些自己管反而更可控。
#if !SIDLE_TESTS
@main
#endif
enum OrbitApp {
    private static var delegate: AppDelegate?

    static func main() {
        // Sidle → Slide 一次性迁移：必须在 AppDelegate（及其属性 RingController/PanelStore）
        // 创建之前跑完，否则那些 store 会从新 plist 读到空数据。
        Migration.runIfNeeded()

        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    /// GitHub 发布页：字面量常量的 URL，定义处解包一次，使用点不再强解包。
    private static let releasesURL = URL(string: "https://github.com/liaooabc/Sidle/releases")!

    private let controller = RingController()
    private let store = SettingsStore()
    private lazy var settingsWindow = SettingsWindowController(store: store, controller: controller,
                                                                onGuide: { [weak self] in self?.openGuide() })
    private lazy var onboardingWindow = OnboardingWindowController()
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let bundleID = Bundle.main.bundleIdentifier ?? "com.hushixiong.Slide"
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
        // 调试钩子：ORBIT_OPEN_SETTINGS=1 直接打开设置面板（截图验版面用）。
        if env["ORBIT_OPEN_SETTINGS"] == "1" {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
        }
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
        // 首次启动引导：没看过就弹一次；看完写标记，以后不再打扰。
        // 演示/调试参数下不弹，免得挡截图。
        if env["ORBIT_DEMO"] == nil && !args.contains("--demo")
            && !UserDefaults.standard.bool(forKey: OnboardingKey.done) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.onboardingWindow.onFinish = { [weak self] in
                    // 引导看完立刻弹一下拨盘，让人马上知道东西在哪。
                    self?.controller.flashPreview()
                }
                self?.onboardingWindow.show(firstRun: true)
            }
        }
    }

    // MARK: URL scheme — sidle://open · sidle://page/<id或名> · sidle://launch/<bundleID或名>

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { handleSidleURL(url) }
    }

    /// 解析 sidle:// 链接并派发到拨盘统一入口。解析逻辑在 SidleCommand.parse，
    /// 这里只做派发（Tier 3 纯函数测试直接测 parse，不起 App）。
    private func handleSidleURL(_ url: URL) {
        guard let command = SidleCommand.parse(url) else { return }
        switch command {
        case .reveal:
            controller.revealFromExternal()
        case .page(let name):
            controller.openPage(fromExternal: name)
        case .launch(let name):
            controller.launchApp(fromExternal: name)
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
        // 滚动音色：没存过 / 无效值都回默认 Pop。
        controller.soundName = ScrollSound.named(defaults.string(forKey: PrefKey.soundName) ?? "").rawValue
        // 常驻显示：没存过默认关，走贴边自动弹收；显式开过才一直挂着。
        if defaults.object(forKey: PrefKey.persistent) != nil {
            controller.persistent = defaults.bool(forKey: PrefKey.persistent)
        }
    }

    // MARK: 菜单栏

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = makeMenuBarIcon(anchor: controller.anchor)
            button.setAccessibilityLabel("Slide")
            // 左右键都走 button 的 action，自己在 statusItemClicked 里分流：
            // 左键 toggle 面板，右键弹菜单。不能给 item.menu 赋值——那会让左键被系统拿去弹菜单。
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.target = self
            button.action = #selector(statusItemClicked(_:))
        }

        statusMenu = makeStatusMenu()
        statusItem = item
    }

    /// 菜单纯文字，不带图标：这个 popUpMenu 不渲染 NSMenuItem.image，
    /// 手绘栅格化符号又会发虚，索性全部去掉，清爽利落。
    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem(L("关于"), action: #selector(showAbout)))
        menu.addItem(menuItem(L("设置"), action: #selector(openSettings), key: ","))
        menu.addItem(menuItem(L("重新扫描"), action: #selector(rescan)))
        menu.addItem(menuItem(L("检测更新"), action: #selector(checkForUpdates)))
        menu.addItem(.separator())
        menu.addItem(menuItem(L("退出"), action: #selector(quit), key: "q"))
        return menu
    }

    private func menuItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        // AppKit 给 ⌘, 且标题含「设置」的菜单项强制配齿轮。塞一张透明空图占位，
        // 让系统以为已有图就不再配；这个 popUpMenu 不渲染 image，空图也不会显示。
        item.image = NSImage(size: NSSize(width: 1, height: 1))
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
        let appMenu = NSMenu(title: "Slide")
        appMenu.addItem(withTitle: L("关于"),
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        let settings = NSMenuItem(title: L("设置…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("隐藏"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("退出"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("编辑"))
        editMenu.addItem(withTitle: L("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: L("窗口"))
        windowMenu.addItem(withTitle: L("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: L("最小化"),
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

    /// 设置 → 关于 →「使用指南」：复用引导窗，但不写首次标记、看完也不弹预览。
    private func openGuide() {
        onboardingWindow.onFinish = nil
        onboardingWindow.show(firstRun: false)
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
        guard let url = URL(string: "https://api.github.com/repos/liaooabc/Sidle/releases/latest") else {
            NSWorkspace.shared.open(Self.releasesURL)
            return
        }
        URLSession.shared.dataTask(with: url) { data, response, error in
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = L("检测更新")
                var remote: String?
                if let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let tag = json["tag_name"] as? String {
                    remote = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                }
                if let remote, remote.compare(local, options: .numeric) == .orderedDescending {
                    alert.informativeText = String(format: L("发现新版本 %@，当前是 %@。是否打开发布页下载？"), remote, local)
                    alert.addButton(withTitle: L("去看看"))
                    alert.addButton(withTitle: L("稍后"))
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(Self.releasesURL)
                    }
                } else if remote != nil {
                    alert.informativeText = String(format: L("当前已是最新版本 %@。"), local)
                    alert.addButton(withTitle: L("好"))
                    alert.runModal()
                } else {
                    // 没网 / API 限流 / 还没发过 release：直接给个入口，别让用户以为没反应。
                    alert.informativeText = String(format: L("当前版本 %@。暂时没能读到最新版本信息，要打开发布页看看吗？"), local)
                    alert.addButton(withTitle: L("打开发布页"))
                    alert.addButton(withTitle: L("稍后"))
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(Self.releasesURL)
                    }
                }
            }
        }.resume()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
