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
    /// 拖文件进文件收藏页顶层时摆两颗落点药丸：收录 + 隔空投送。
    /// 两颗都复用 .addFile 的蓝底加号渲染，靠 id 区分行为；hue 拉开一点便于分辨。
    static func fileDropChipItems() -> [RingItem] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [
            RingItem(id: fileDropChipID, name: L("添加文件"),
                     url: home, hue: 0.55, icon: nil, kind: .addFile),
            RingItem(id: RingController.airDropChipID, name: L("隔空投送"),
                     url: home, hue: 0.35, icon: nil, kind: .addFile),
        ]
    }

    /// 落点药丸里哪一颗是「隔空投送」。纯判定，测试直接调。
    static func isAirDropChip(_ item: RingItem) -> Bool {
        item.id == RingController.airDropChipID
    }

    /// 调起系统 AirDrop 面板投送文件。必须在主线程调用（perform 会弹面板）。
    /// 只投送、不碰原件：AirDrop 面板让用户选接收人，选完系统自己传。
    /// 没有接收人 / 取消都不影响拨盘和文件——这里是纯动作，不产生收录结果。
    /// 返回是否真的弹出了面板，调用方据此决定是否播确认音（落点没生效就不响）。
    @discardableResult
    static func airDrop(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: urls) else { return false }
        service.perform(withItems: urls)
        return true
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
                                                        motionStyle: dialAppearance.motionStyle,
                                                        glassOpacity: dialAppearance.glassOpacity)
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

    /// Finder 拖进来的文件夹：每个建一页文件夹页，并切到第一个。
    /// 文件夹真移动到该页专属目录，药丸指向新位置——跟 addFilePages 对文件一模一样。
    func addFolderPages(_ urls: [URL]) {
        var firstNewIndex: Int?
        for url in urls {
            // 先建空页拿 id（专属目录按 id 命名），再把文件夹真移动进去并收录新路径。
            guard let id = panels.addFolderPanel(path: ""),
                  let at = panels.panels.firstIndex(where: { $0.id == id }) else { break }
            collectFolders([url], into: panels.panels[at])
            if firstNewIndex == nil { firstNewIndex = at }
        }
        guard let target = firstNewIndex else { return }
        // 直接切过去展示：拖进来就能看到结果，不用再去翻页。
        pageIndex = target
        folderSubPath = ""
        folderBrowseRoot = nil
        refreshPage()
        let defaults = UserDefaults.standard
        defaults.set(panels.panels[target].id, forKey: LastSpot.panelID)
        defaults.set(0, forKey: LastSpot.cursor)
        // 拖放结束后指针多半还在面板上，别立刻收起。
        cancelHide()
        scheduleHide()
    }

    /// Finder 拖进来的文件：先找已有的混合收纳页，没有就新建一页并选中。
    /// 文件真移动到该页专属目录，药丸指向新位置。
    func addFilePages(_ urls: [URL]) {
        var targetID: String?
        var targetIndex: Int?
        var targetPanel: OrbitPanel?
        if let at = panels.panels.firstIndex(where: { $0.isFilePage }) {
            targetIndex = at
            targetID = panels.panels[at].id
            targetPanel = panels.panels[at]
        } else if let id = panels.addFilePage(paths: [], name: L("文件收藏")) {
            targetID = id
            targetIndex = panels.panels.firstIndex { $0.id == id }
            targetPanel = targetIndex.flatMap { panels.panels.indices.contains($0) ? panels.panels[$0] : nil }
        }
        guard let target = targetIndex, let id = targetID, let shelf = targetPanel else { return }
        collectFiles(urls, into: shelf)
        pageIndex = target
        folderSubPath = ""
        folderBrowseRoot = nil
        refreshPage()
        let defaults = UserDefaults.standard
        defaults.set(id, forKey: LastSpot.panelID)
        defaults.set(0, forKey: LastSpot.cursor)
        cancelHide()
        scheduleHide()
    }


    // MARK: 拖 .app 进来 → 选页加入

    /// 从拖进来的 .app 里解析出可加入的 app（bundle id + 显示名），跳过自身/无效的。
    func appInfo(from urls: [URL]) -> [(id: String, name: String)] {
        let selfPath = Bundle.main.bundleURL.standardizedFileURL.path
        var result: [(id: String, name: String)] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            guard path != selfPath, let bundle = Bundle(url: url) else { continue }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let id = bundle.bundleIdentifier ?? path
            result.append((id, name))
        }
        return result
    }

    /// 拖 app 松手：按落点命中的「页药丸」把 app 加进那一页。
    /// 命中不到（落在空白处）就落到当前焦点最近的那颗，尽量不让这次拖拽白费。
    func addAppsToDroppedPage(_ urls: [URL], at viewPoint: CGPoint) {
        let appInfos = appInfo(from: urls)
        guard !appInfos.isEmpty else { exitAppPageDropMode(); return }
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        // 优先认松手前最后高亮的那颗：所见即所得，不受松手瞬间坐标细微抖动影响。
        // 它失效（没悬停过 / 盘面换过）才按落点重算。用完全部清掉，避免污染下一次拖拽。
        var idx = dragHoverTargetIndex
        dragHoverTargetIndex = nil
        if let i = idx, (!pageItems.indices.contains(i) || pageItems[i].kind != .appPage) {
            idx = nil
        }
        if idx == nil { idx = dropIndex(at: viewPoint, layout: layout) }
        if idx == nil {
            // 还没压在任何药丸上：离落点最近的那颗 app 页药丸当落点，
            // 而不是无条件回 wheel.cur——拖拽中焦点可能被重置到第一页，
            // 那样会把 app 塞进错误的第一页，正是「乱跑的页」的另一来源。
            idx = nearestAppPageIndex(at: viewPoint, layout: layout)
        }
        guard let idx, pageItems.indices.contains(idx),
              pageItems[idx].kind == .appPage else { exitAppPageDropMode(); return }
        let chipID = pageItems[idx].id
        guard chipID.hasPrefix(Self.appPageChipPrefix) else { exitAppPageDropMode(); return }
        let pageID = String(chipID.dropFirst(Self.appPageChipPrefix.count))
        guard panels.panel(id: pageID)?.appIDs != nil else { exitAppPageDropMode(); return }

        for info in appInfos { panels.place(info.id, in: pageID, at: Int.max) }
        exitAppPageDropMode()
        // 切到目标页让用户看到结果。
        if let at = panels.panels.firstIndex(where: { $0.id == pageID }) {
            pageIndex = at
            refreshPage()
        }
        playDropSound()
    }

    /// 兜底：没进落点模式时把 app 静默加进第一个可编辑页，不弹任何窗口。
    func addAppsQuietly(_ urls: [URL], at viewPoint: CGPoint) {
        let appInfos = appInfo(from: urls)
        guard !appInfos.isEmpty else { return }
        var target = panels.panels.first(where: { $0.appIDs != nil })
        if target == nil, let id = panels.addPanel(named: L("应用")) {
            target = panels.panels.first(where: { $0.id == id })
        }
        guard let target else { return }
        for info in appInfos { panels.place(info.id, in: target.id, at: Int.max) }
        if let at = panels.panels.firstIndex(where: { $0.id == target.id }) {
            pageIndex = at
            refreshPage()
        }
        playDropSound()
    }

    /// 弹「加入哪一页」窗口。位置贴着鼠标落点，跟右键菜单同一套定位逻辑。
    /// 现在仅保留作历史兜底，正常流程不再调用（弹窗曾导致面板卡住）。
    func offerAppPages(_ urls: [URL], at viewPoint: CGPoint) {
        let apps = appInfo(from: urls)
        guard !apps.isEmpty, let host = panel else { return }
        // 可编辑的 app 页：appIDs != nil（自动页为 nil，文件页/文件夹页也排除）。
        var editable = panels.panels.filter { $0.appIDs != nil }
        // 一个可编辑 app 页都没有：先建一个，别让拖进来的 app 无处可去、窗口弹不出来。
        if editable.isEmpty, let id = panels.addPanel(named: L("应用")) {
            editable = panels.panels.filter { $0.id == id }
        }
        let pages = editable.map {
            AppPagePicker.Page(id: $0.id, name: $0.name, appCount: $0.appCount)
        }
        guard !pages.isEmpty else { return }

        dismissAppPicker(rescheduleHide: false)
        cancelHide()

        // 多 app 只取第一个显示名做标题；加入时全部一起加。
        pendingApp = apps.first
        let anchor = NSPoint(x: host.frame.minX + viewPoint.x,
                             y: host.frame.maxY - viewPoint.y)
        let visible = host.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? host.frame
        // 高度随页数增长：头部 32 + 分隔 1 + 每页 38 + 分隔 1 + 取消 26 + padding 12。
        let height = CGFloat(32 + 1 + pages.count * 38 + 1 + 26 + 12)
        let size = CGSize(width: 222, height: height)
        var x = anchor.x + 8
        if x + size.width > visible.maxX - 8 { x = anchor.x - 8 - size.width }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = min(max(anchor.y - size.height / 2, visible.minY + 8),
                    visible.maxY - size.height - 8)

        let picker = AppPickerPanel(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size),
                                    styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        picker.isOpaque = false
        picker.backgroundColor = .clear
        picker.hasShadow = false
        picker.level = .popUpMenu
        picker.ignoresMouseEvents = false
        picker.hidesOnDeactivate = false
        picker.becomesKeyOnlyIfNeeded = true
        picker.animationBehavior = .none
        picker.isMovable = false
        picker.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = AppPagePicker(pages: pages, appName: apps.first?.name ?? "app",
                                 onPick: { [weak self] pageID in
                                     guard let self else { return }
                                     let ids = apps.map { $0.id }
                                     for id in ids { self.panels.place(id, in: pageID, at: Int.max) }
                                     self.dismissAppPicker()
                                     self.refreshPage()
                                     self.playDropSound()
                                     // 若加进的不是当前页，切过去让用户看到结果。
                                     if let at = self.panels.panels.firstIndex(where: { $0.id == pageID }),
                                        at != self.pageIndex {
                                         self.pageIndex = at
                                         self.refreshPage()
                                     }
                                 },
                                 onCancel: { [weak self] in self?.dismissAppPicker() },
                                 glassOpacity: dialAppearance.glassOpacity)
        picker.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        picker.orderFrontRegardless()
        appPicker = picker

        // 下一帧装监视器，免得这次拖放的点立刻被判成「点外面」。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.appPicker === picker else { return }
            self.appPickerMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                guard let self, let open = self.appPicker else { return }
                if !open.frame.contains(NSEvent.mouseLocation) { self.dismissAppPicker() }
            }
        }
    }

    /// 关掉选页窗口并恢复拨盘收起计时。
    func dismissAppPicker(rescheduleHide: Bool = true) {
        if let monitor = appPickerMonitor {
            NSEvent.removeMonitor(monitor)
            appPickerMonitor = nil
        }
        appPicker = nil
        pendingApp = nil
        if rescheduleHide {
            cancelHide()
            scheduleHide()
        }
    }


    // MARK: 文件拖放 → 存进文件夹

    /// 当前聚焦位置（跟 RingView.focusPosition 同一套公式），用于把落点换算成药丸序号。
    private var dropFocus: CGFloat {
        metrics.focusPosition(cur: wheel.cur, rubber: wheel.rubber, count: pageItems.count)
    }

    /// 某颗药丸中心的视图坐标（跟 RingView.chip 的定位同一套几何）。
    func dropChipCenter(_ idx: Int, layout: BandLayout) -> CGPoint {
        let rel = (CGFloat(idx) - dropFocus) * metrics.chipStep
        let a = layout.arcAngle(for: rel)
        let p = CGPoint(x: layout.center.x + cos(a) * metrics.arcRadius,
                        y: layout.center.y + sin(a) * metrics.arcRadius)
        // 贴左/右时药丸整体往屏幕内挪半个身位；贴上下时不挪。
        // 用显示名算宽度：改名后药丸变短，命中中心也跟着挪，跟视图一致。
        let half = chipWidthForDisplay(catalog.displayName(for: pageItems[idx])) / 2
        switch layout.edge {
        case .left:  return CGPoint(x: p.x + half, y: p.y)
        case .right: return CGPoint(x: p.x - half, y: p.y)
        case .top, .bottom: return p
        }
    }

    /// 药丸显示宽度。名字宽度缓存由 RingView 持有时，这里用一个近似值即可——
    /// 落点判断只需要区分「哪一颗」，半颗宽度的误差不影响结论。
    func chipWidthForDisplay(_ name: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        let textW = (name as NSString).size(withAttributes: [.font: font]).width
        return min(max(textW + 3.5 + metrics.chipHeight - 7 + 10 + 10 + 12 + 2,
                       metrics.chipMinWidth), metrics.chipWidth)
    }

    /// 落点视图坐标 → 最近药丸序号；超出可点范围返回 nil。
    func dropIndex(at viewPoint: CGPoint, layout: BandLayout) -> Int? {
        guard !pageItems.isEmpty else { return nil }
        var best: Int?
        var bestDist: CGFloat = .greatestFiniteMagnitude
        let reach = Int(ceil(metrics.chipSpan / metrics.chipStep)) + 1
        let lo = max(0, Int(floor(dropFocus)) - reach)
        let hi = min(pageItems.count - 1, Int(ceil(dropFocus)) + reach)
        for idx in lo...hi {
            let c = dropChipCenter(idx, layout: layout)
            let d = hypot(viewPoint.x - c.x, viewPoint.y - c.y)
            if d < bestDist { bestDist = d; best = idx }
        }
        // 太远（落在刻度带外侧空白）就不认定任何药丸。
        return bestDist <= metrics.chipPitch * 1.6 ? best : nil
    }

    /// 不限距离，取离落点最近的一颗 app 页药丸。只在 app 落点松手时兜底用：
    /// 宁可进到最靠近的那页，也不要因为落点偏了就丢回第一页。
    func nearestAppPageIndex(at viewPoint: CGPoint, layout: BandLayout) -> Int? {
        var best: Int?
        var bestDist: CGFloat = .greatestFiniteMagnitude
        for idx in pageItems.indices where pageItems[idx].kind == .appPage {
            let c = dropChipCenter(idx, layout: layout)
            let d = hypot(viewPoint.x - c.x, viewPoint.y - c.y)
            if d < bestDist { bestDist = d; best = idx }
        }
        return best
    }

    /// 拖动悬停：把命中药丸记下来，交给视图高亮。
    /// 混合页顶层有东西拖进来时，开启「只显示添加文件提示卡」状态。
    func hoverDrop(at viewPoint: CGPoint?) {
        guard let viewPoint, panel != nil else {
            page.dropTargetIndex = nil
            // 这里不清 dragHoverTargetIndex：performDragOperation 松手时会先发
            // onDropHover(nil) 再发落点，清早了就丢失用户亲眼看到的目标。
            // 它的清理交给 exitAppPageDropMode / addAppsToDroppedPage。
            page.dropHovering = false
            return
        }
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let hit = dropIndex(at: viewPoint, layout: layout)
        page.dropTargetIndex = hit
        // 只在 app 页落点模式下记：这颗高亮是用户松手前亲眼看到的目标，
        // 松手时优先认它，避免边界抖动导致「看的是 A 页、进的是 B 页」。
        if appPageDropMode { dragHoverTargetIndex = hit }
        // 落点药丸（app 页药丸 / 文件「添加文件」药丸）靠 dropTargetIndex 高亮即可。
        // 玻璃提示卡彻底不用了，任何拖拽都不再开 dropHovering。
        page.dropHovering = false
    }

    /// 文件落到面板上：判断目标文件夹，把文件复制（或 Option 移动）进去。
    func dropFiles(_ urls: [URL], at viewPoint: CGPoint, move: Bool) {
        guard panels.panels.indices.contains(pageIndex) else { return }
        // 落地后一定退出落点状态，让内容药丸恢复显示。
        page.dropHovering = false
        // 文件落点药丸模式：先记下标志、立刻退出恢复原盘面，再做收录。
        // 不能等收录完再退——collectFiles 里 refreshPage 已写入含新文件的盘面，
        // 那时再退出会把旧盘面盖回去，新加的文件就不显示了。
        let wasFileDrop = fileDropMode
        // 隔空投送药丸命中判定必须在 exitFileDropMode 之前做：退出会把 pageItems
        // 恢复成正常盘面，落点药丸（含隔空投送那颗）就没了。
        var dropOnAirDrop = false
        if wasFileDrop {
            let layout = BandLayout(edge: anchor.edge, metrics: metrics)
            if let idx = dropIndex(at: viewPoint, layout: layout),
               pageItems.indices.contains(idx), RingController.isAirDropChip(pageItems[idx]) {
                dropOnAirDrop = true
            }
        }
        if fileDropMode { exitFileDropMode() }
        // 命中隔空投送落点：只把所有拖进来的文件投送出去，不收录、不移动原件。
        // 确认音复用落盘那声 Glass，跟随音效开关/音量；面板没弹成（无接收人等）就不响。
        if dropOnAirDrop {
            if RingController.airDrop(urls) { playDropSound() }
            return
        }
        // .app 是 bundle（目录），要最先摘出来，否则会被当成普通文件夹收录。
        // 纯 app 拖拽：盘上摆的是「各页药丸」，松手命中哪颗就加进那页（不弹窗）。
        let apps = urls.filter { $0.pathExtension.lowercased() == "app" }
        if !apps.isEmpty {
            if appPageDropMode {
                addAppsToDroppedPage(apps, at: viewPoint)
            } else {
                // 兜底：拖拽太快没经过 draggingEntered 的可靠判定时，也绝不弹选页窗
                // （那个窗口卡住过）。静默把 app 加进第一个可编辑页，保证不丢、不卡。
                addAppsQuietly(apps, at: viewPoint)
            }
            // 同一批里若还混着别的文件/文件夹，也照旧处理。
            let rest = urls.filter { $0.pathExtension.lowercased() != "app" }
            if rest.isEmpty { return }
            return dropFiles(rest, at: viewPoint, move: move)
        }
        let current = panels.panels[pageIndex]
        let folders = urls.filter { urlIsDirectory($0) }
        let files = urls.filter { !urlIsDirectory($0) }
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let idx = dropIndex(at: viewPoint, layout: layout)
        // 落点命中文件夹药丸 → 用户明确要存进那个文件夹，优先照办。
        // 但文件拖入落点模式（盘上只有一颗「添加文件」药丸）时，不能按看不见的槽位
        // 把文件塞进某个文件夹——文件一律收成顶层药丸，文件夹上、文件下。
        let atMixedTop = (current.isFilePage && folderBrowseRoot == nil) || wasFileDrop
        var hitFolder: URL?
        if !atMixedTop, let idx, pageItems.indices.contains(idx),
           pageItems[idx].kind == .folder || pageItems[idx].kind == .goUp {
            hitFolder = pageItems[idx].url
        }

        if current.isFolder {
            // 文件夹页：文件夹收录进来，文件存进落点文件夹 / 当前目录（Option=移动）。
            var landed = false
            if !folders.isEmpty {
                addFoldersTo(panelID: current.id, urls: folders)
                landed = true
            }
            var targetDir = hitFolder
            if targetDir == nil {
                if let root = folderBrowseRoot {
                    targetDir = URL(fileURLWithPath: root, isDirectory: true)
                        .appendingPathComponent(folderSubPath, isDirectory: true)
                } else if let first = current.effectivePaths.first {
                    targetDir = URL(fileURLWithPath: first, isDirectory: true)
                }
            }
            if let dir = targetDir, urlIsDirectory(dir), !files.isEmpty {
                _ = importFiles(files, into: dir, move: move)
                landed = true
            }
            if landed { playDropSound() }
            return
        }

        if current.isFilePage {
            // 混合收纳页：文件夹收录进这一页；文件真移动到这页专属目录，收成药丸。
            var landed = false
            if !folders.isEmpty {
                // 跟文件走同一条带刷新路径：收录后药丸立刻出现，不用关开面板。
                addFoldersTo(panelID: current.id, urls: folders)
                landed = true
            }
            if !files.isEmpty {
                if let dir = hitFolder, urlIsDirectory(dir) {
                    // 仅在进了某个文件夹内部时：落在子文件夹上 → 存进那个文件夹。
                    _ = importFiles(files, into: dir, move: true)
                } else {
                    // 顶层提示卡落点：收成顶层文件药丸，跟文件夹一起自动排列。
                    collectFiles(files, into: current)
                }
                landed = true
            }
            if landed { playDropSound() }
            return
        }

        // 普通 app 页：文件夹 → 建文件夹页；文件 → 建/加混合收纳页。
        if !folders.isEmpty { addFolderPages(folders) }
        if !files.isEmpty { addFilePages(files) }
        if !folders.isEmpty || !files.isEmpty { playDropSound() }
    }

    /// 混合页专属目录：拖进来的文件真移动到这里，药丸指向新位置。
    /// 用页 id 当目录名，页改名也不会让已收的文件失联。
    func shelfDirectory(for panel: OrbitPanel) -> URL {
        sidleShelfDirectory(for: panel.id)
    }

    /// 把文件真移动到专属目录，再把新路径收进这一页。
    func collectFiles(_ urls: [URL], into panel: OrbitPanel) {
        let dir = shelfDirectory(for: panel)
        let landed = importFiles(urls, into: dir, move: true)
        guard !landed.isEmpty else { return }
        _ = panels.addFiles(to: panel.id, paths: landed.map { $0.standardizedFileURL.path })
        refreshPage()
    }

    /// 把文件夹真移动到专属目录，再把新路径收进这一页——跟 collectFiles 一模一样。
    /// 面板是中转站：从哪拖进来都先落进 ~/Sidle 收藏/<页>，拖出去时从这个位置移走。
    func collectFolders(_ urls: [URL], into panel: OrbitPanel) {
        let dir = shelfDirectory(for: panel)
        let landed = importFiles(urls, into: dir, move: true)
        guard !landed.isEmpty else { return }
        for url in landed {
            _ = panels.addFolder(to: panel.id, path: url.standardizedFileURL.path)
        }
        refreshPage()
    }

    /// 往文件夹页（收纳盘）收录若干文件夹：同样真移动进中转目录，跟文件一致。
    func addFoldersTo(panelID: String, urls: [URL]) {
        guard let panel = panels.panels.first(where: { $0.id == panelID }) else { return }
        collectFolders(urls, into: panel)
    }

    func urlIsDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 把文件复制/移动进目标目录，同名自动加序号，不覆盖已有文件。
    /// 返回实际落地的 URL（同名加过序号），调用方据此记录新路径。
    @discardableResult
    func importFiles(_ urls: [URL], into dir: URL, move: Bool) -> [URL] {
        let landed = sidleImportFiles(urls, into: dir, move: move)
        // 导入后重扫当前目录，让新文件立刻出现在拨盘上。
        refreshPage()
        return landed
    }

}
