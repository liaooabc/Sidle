import AppKit
import SwiftUI

/// 拖拽落点的全部瞬时状态（Tier 2④ 从 RingController 拆出）。
/// RingController 通过同名计算属性转发，故 poll/show/hide/hosting 回调的调用点不变。
/// weak controller 留给下一步搬进来的协调器方法用；单 module app，weak 避免循环引用。
final class DropCoordinator {
    weak var controller: RingController?

    /// 正在从桌面/访达拖动文件：poll 里靠 dragPboard 判定，用来让面板自动弹出。
    var fileDragActive = false
    /// 拖进来的是纯 .app：不切到文件收藏页，盘上摆出「各页」药丸当落点。
    var draggingAppOnly = false
    /// 盘面正处于「app 拖入选页落点」状态（pageItems 是页药丸）。
    var appPageDropMode = false
    var appPageDropSavedItems: [RingItem] = []
    var appPageDropSavedCursor: CGFloat = 0
    /// 拖 app 悬停时最后高亮的那颗药丸序号。松手时优先认它，保证「看着哪颗就进哪页」；
    /// 只有它失效（盘面变了 / 从没悬停过）才退回按落点坐标重算。
    var dragHoverTargetIndex: Int?
    /// 盘面正处于「文件拖入落点」状态（pageItems 是一颗「添加文件」药丸）。
    var fileDropMode = false
    var fileDropSavedItems: [RingItem] = []
    var fileDropSavedCursor: CGFloat = 0
    /// 下一次 show 时强制切到文件夹页（拖文件靠近屏幕边时置位）。
    var revealFolderOnShow = false
    /// 面板没展开时先钉一块「页码圆点条」当落点指示，
    /// 让用户一眼看到要拖去哪儿；指针进到面板范围再展开完整拨盘。
    var dropGuide: NSPanel?
    /// guide 的位置/页数签名，没变就不重建窗口。
    var dropGuideKey = ""
    /// 弹「加入哪一页」窗口用的状态和全局监视器。
    var appPicker: NSPanel?
    var appPickerMonitor: Any?
    var pendingApp: (id: String, name: String)?

    /// 左键按下瞬间的屏幕位置和 drag 剪贴板版本号。
    /// 用来把「真的在拖文件」跟「剪贴板残留 fileURL + 只是按了一下鼠标」区分开。
    var dragPressPoint: NSPoint?
    var dragPasteboardAtPress = -1

    deinit {
        // 控制器若在选页窗口开着时被释放，兜底摘掉全局监视器，
        // 避免监视器 block 捕获已释放的对象。
        if let monitor = appPickerMonitor { NSEvent.removeMonitor(monitor) }
    }
}

// MARK: - 拖拽判定 / 落点模式 / 落点指示（Tier 2④ step2，从 RingController 整段搬入）
extension RingController {
    /// 读拖动剪贴板判断「用户正在拖文件」。
    ///
    /// 不能只看 `types 有 fileURL && 左键按住`：dragPboard 里的类型会残留，
    /// 之前拖过文件后，随手按住鼠标（点药丸、拖页码条换边）都会被误判成拖文件，
    /// 彩虹条和面板就跟着弹出来。真正的拖动有三个特征：
    /// 1. 左键按住；2. 按住后鼠标真的移动过；3. 系统往 dragPboard 重新写入了内容
    /// （changeCount 变化）。三个同时满足才算。
    func updateFileDragState() {
        let pressing = (NSEvent.pressedMouseButtons & 1) != 0
        guard pressing else {
            dragPressPoint = nil
            if fileDragActive {
                fileDragActive = false
                draggingAppOnly = false
                hideDropGuide()
            }
            page.dropHovering = false
            // 拖 app / 文件结束却没落在药丸上（拖出面板 / 取消）：恢复原盘面。
            if appPageDropMode { exitAppPageDropMode() }
            if fileDropMode { exitFileDropMode() }
            return
        }

        let pb = NSPasteboard(name: .drag)
        let now = NSEvent.mouseLocation
        if dragPressPoint == nil {
            dragPressPoint = now
            dragPasteboardAtPress = pb.changeCount
            return
        }
        let moved = hypot(now.x - dragPressPoint!.x, now.y - dragPressPoint!.y) > 5
        let rewritten = pb.changeCount != dragPasteboardAtPress
        let hasFiles = pb.types?.contains(.fileURL) ?? false
        let active = moved && rewritten && hasFiles

        // .drag 剪贴板在拖拽翻转那一帧常还没写入 URL，会把 app 误判成普通文件。
        // 拖拽期间每帧重判一次，一旦读到就纠正盘面（draggingEntered 那边还有可靠兜底）。
        if active {
            let urls = sidleDragURLs(from: pb)
            // 读不到 URL 是「这一帧没证据」，不是「证据表明拖的不是 app」。
            // 旧写法 `!urls.isEmpty && allSatisfy` 在读空时会得到 false，把已经确立的
            // app 判定翻回普通文件 → exitAppPageDropMode（wheel 回 savedCursor），
            // 下一帧 draggingUpdated 从可靠的 draggingPasteboard 又判回 app → enter
            // （wheel.seed(0)）。两条路径反复打架，盘面药丸列表和焦点来回横跳，
            // 同一个落点就被判到不同的页——这就是「乱跑的页」的根因。
            // 读空时保持原判定，等有数据的帧或可靠的 draggingInfo 回调来定夺。
            if !urls.isEmpty {
                let appOnly = urls.allSatisfy {
                    $0.pathExtension.lowercased() == "app"
                }
                if appOnly != draggingAppOnly {
                    draggingAppOnly = appOnly
                    if appOnly {
                        revealFolderOnShow = false
                        page.dropHovering = false
                        if fileDropMode { exitFileDropMode() }
                        if panel != nil, !appPageDropMode { enterAppPageDropMode() }
                    } else {
                        if appPageDropMode { exitAppPageDropMode() }
                        let onFileTop = panels.panels.indices.contains(pageIndex)
                            && panels.panels[pageIndex].isFilePage && folderBrowseRoot == nil
                        if onFileTop, panel != nil { enterFileDropMode() }
                    }
                    // 判定翻转：提示条要从「页码圆点」换成「页药丸」（或反过来）。
                    // 面板已展开时 showDropGuide 会自己 early return，不干扰盘面。
                    if fileDragActive { showDropGuide() }
                }
            }
        }

        guard active != fileDragActive else { return }
        fileDragActive = active
        if active {
            // app / 文件都提前显示落点提示：app 是页药丸，文件是页码圆点。
            showDropGuide()
        } else {
            draggingAppOnly = false
            hideDropGuide()
            if appPageDropMode { exitAppPageDropMode() }
            if fileDropMode { exitFileDropMode() }
        }
    }

    /// 拖进面板窗口时，用 draggingInfo 的可靠 URL 二次判定 app，纠正 poll() 的误判。
    /// poll() 读 .drag 剪贴板那帧常读不到 URL，会把 app 当文件、先切到文件页；
    /// 真正拖进来后这里一旦发现全是 .app，就立刻把盘面换成「各页药丸」落点。
    func applyDragClassification(_ appOnly: Bool) {
        guard panel != nil else { return }
        if appOnly {
            if !draggingAppOnly {
                draggingAppOnly = true
                revealFolderOnShow = false
                if fileDropMode { exitFileDropMode() }
            }
            page.dropHovering = false
            // 面板已展开但被 poll 误切到别页/普通盘面：强制换成页药丸。
            // enterAppPageDropMode 内部有 !appPageDropMode 守卫，重复调用安全。
            if !appPageDropMode { enterAppPageDropMode() }
            // 面板尚未展开时，把提前提示条从圆点切成页药丸，让落点一拖就可见。
            showDropGuide()
        } else {
            // 普通文件：面板已展开且停在文件收藏页顶层时，换成「添加文件」落点药丸。
            // 不在文件页（如文件夹页）就别切——那是要把文件存进文件夹的场景。
            if draggingAppOnly {
                draggingAppOnly = false
                if appPageDropMode { exitAppPageDropMode() }
            }
            page.dropHovering = false
            let onFileTop = panels.panels.indices.contains(pageIndex)
                && panels.panels[pageIndex].isFilePage && folderBrowseRoot == nil
            if onFileTop { enterFileDropMode() }
        }
    }

    /// 拖 .app 时把盘面临时换成「可编辑 app 页」的一排药丸。
    /// 每颗就是一个落点：松手命中哪颗，就把 app 加进那一页。
    /// 面板没展开时先不切（show() 里会按 draggingAppOnly 直接摆），避免空切一次。
    func enterAppPageDropMode() {
        guard panel != nil, !appPageDropMode else { return }
        let chips = appPageDropChips()
        guard !chips.isEmpty else { return }
        appPageDropMode = true
        appPageDropSavedItems = pageItems
        appPageDropSavedCursor = wheel.cur
        pageItems = chips
        page.items = chips
        page.dropHovering = false
        page.dropTargetIndex = nil
        wheel.reset(count: chips.count)
        wheel.seed(0)
        resyncTick()
    }

    /// 退出 app 落点模式，恢复拖进来之前的盘面。
    func exitAppPageDropMode() {
        guard appPageDropMode else { return }
        appPageDropMode = false
        dragHoverTargetIndex = nil
        pageItems = appPageDropSavedItems
        page.items = pageItems
        page.dropTargetIndex = nil
        wheel.reset(count: pageItems.count)
        wheel.seed(appPageDropSavedCursor)
        resyncTick()
    }

    /// 把每个可编辑 app 页（appIDs != nil，自动页/文件页/文件夹页排除）做成一颗药丸。
    /// url 用占位，kind=.appPage 不会被启动；真正认页靠 id 里的前缀 + 页 id。
    func appPageDropChips() -> [RingItem] {
        Self.appPageDropChipItems(from: panels.panels)
    }

    /// 纯核：只吃页数组，不碰控制器状态。测试直接调这个（Tier 2④ 前置安全网）。
    static func appPageDropChipItems(from pages: [OrbitPanel]) -> [RingItem] {
        let editable = pages.filter { $0.appIDs != nil }
        return editable.enumerated().map { i, p in
            RingItem(id: appPageChipPrefix + p.id,
                     name: p.name,
                     url: URL(fileURLWithPath: "/"),
                     hue: Double(i) / Double(max(editable.count, 1)),
                     icon: nil,
                     kind: .appPage)
        }
    }

    // MARK: 文件拖入落点（跟 app 落点对称）

    /// 拖普通文件/文件夹进来时，盘上临时摆的那一颗「添加文件」药丸。
    /// 复用 .addFile 的渲染（蓝底加号），只是 id 带前缀，launch 时不弹选择器。
    func fileDropChips() -> [RingItem] {
        Self.fileDropChipItems()
    }

    /// 纯核：无状态构造，测试直接调（Tier 2④ 前置安全网）。
    static func fileDropChipItems() -> [RingItem] {
        [RingItem(id: fileDropChipID, name: "添加文件",
                  url: URL(fileURLWithPath: NSHomeDirectory()),
                  hue: 0.55, icon: nil, kind: .addFile)]
    }

    /// 面板已展开时才把盘面换成落点药丸；面板收起时留给 show() 处理。
    func enterFileDropMode() {
        guard panel != nil, !fileDropMode, !appPageDropMode else { return }
        fileDropSavedItems = pageItems
        fileDropSavedCursor = wheel.cur
        fileDropMode = true
        pageItems = fileDropChips()
        page.items = pageItems
        page.dropHovering = false
        page.dropTargetIndex = nil
        wheel.reset(count: pageItems.count)
        wheel.seed(0)
        resyncTick()
    }

    func exitFileDropMode() {
        guard fileDropMode else { return }
        fileDropMode = false
        pageItems = fileDropSavedItems
        page.items = pageItems
        page.dropTargetIndex = nil
        wheel.reset(count: pageItems.count)
        wheel.seed(fileDropSavedCursor)
        resyncTick()
    }

    // MARK: 拖文件时的落点指示

    /// 只画一块页码圆点条的小窗口，钉在当前吸附边、跟面板里页码条同一个位置。
    /// 用户一开始拖东西就能看见「拖到哪儿」，进到面板展开范围后由 show() 撤掉它。
    /// 拖 app 也用同一条圆点（用户要的：提示条保持小圆点，彩色页药丸只在拨盘展开后出现）。
    func showDropGuide() {
        guard panel == nil, fileDragActive else { return }
        let count = panels.panels.count
        guard count > 1 else { hideDropGuide(); return }  // 单页没有页码条
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }

        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let frame = layout.frame(on: screen.frame, anchor: anchor)
        let vertical = layout.edge == .left || layout.edge == .right
        let dotSize = Self.pageDotsSize(pageCount: count, vertical: vertical)
        let center = Self.dotsCenter(layout: layout, metrics: metrics)
        // 多留一圈透明边给阴影，别被窗口边界切掉。
        let size = CGSize(width: dotSize.width + 24, height: dotSize.height + 24)
        let origin = NSPoint(x: frame.minX + center.x - size.width / 2,
                             y: frame.maxY - center.y - size.height / 2)
        let key = "\(Int(screen.frame.minX)),\(Int(screen.frame.minY)),\(Int(screen.frame.width))|"
                  + "\(anchor.rawValue)|\(count)|\(pageIndex)"
        if let guide = dropGuide, dropGuideKey == key {
            guide.setFrame(NSRect(origin: origin, size: size), display: true)
            guide.orderFrontRegardless()
            return
        }
        hideDropGuide()

        let guide = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        guide.isOpaque = false
        guide.backgroundColor = .clear
        guide.hasShadow = false
        guide.level = .popUpMenu
        guide.ignoresMouseEvents = true          // 纯指示，绝不吃拖放/点击
        guide.hidesOnDeactivate = false
        guide.becomesKeyOnlyIfNeeded = true
        guide.animationBehavior = .none
        guide.isMovable = false
        guide.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: PageDotsView(pageCount: count,
                                                        pageIndex: pageIndex,
                                                        vertical: vertical,
                                                        themeColor: dialAppearance.themeColor,
                                                        guideMotion: true,
                                                        motionStyle: dialAppearance.motionStyle)
            .frame(width: size.width, height: size.height))
        guide.contentView = host
        guide.orderFrontRegardless()
        dropGuide = guide
        dropGuideKey = key
    }

    func hideDropGuide() {
        guard let guide = dropGuide else { return }
        guide.orderOut(nil)
        guide.contentView = nil
        dropGuide = nil
        dropGuideKey = ""
    }

    /// 页码条中心，视图坐标 y 向下。跟 RingView.dotsAnchor 一一对应。
    static func dotsCenter(layout: BandLayout, metrics: RingMetrics) -> CGPoint {
        let inset = metrics.cardInset + 8
        switch layout.edge {
        case .left:   return CGPoint(x: inset, y: layout.size.height / 2)
        case .right:  return CGPoint(x: layout.size.width - inset, y: layout.size.height / 2)
        case .bottom: return CGPoint(x: layout.size.width / 2, y: layout.size.height - inset)
        case .top:    return CGPoint(x: layout.size.width / 2, y: inset)
        }
    }

    /// 页码条本体尺寸（含内边距），跟 PageDotsView 的排版一致。
    static func pageDotsSize(pageCount: Int, vertical: Bool) -> CGSize {
        if pageCount <= 5 {
            return vertical
                ? CGSize(width: 10 + 8, height: CGFloat(pageCount) * 11 + 6)
                : CGSize(width: CGFloat(pageCount) * 10 + 6, height: 11 + 8)
        }
        return vertical ? CGSize(width: 18 + 8, height: 28 + 6)
                        : CGSize(width: 28 + 6, height: 18 + 8)
    }
}
