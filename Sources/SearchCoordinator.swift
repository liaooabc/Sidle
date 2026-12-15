import AppKit
import SwiftUI

/// 搜索输入框的代理：真正的 NSTextField 走完整 IME 流程后，
/// 把上屏后的文本回传给协调器做过滤。键盘只负责 Esc / 回车 / 方向键。
private final class SearchInputDelegate: NSObject, NSTextFieldDelegate {
    var onTextChanged: ((String) -> Void)?
    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        onTextChanged?(field.stringValue)
    }
}

/// 拨盘内全局搜索：持有全部搜索状态与逻辑（Tier 2③ 从 RingController 拆出）。
/// RingController 持有一个实例，经 search.xxx 访问；协调器通过 weak controller
/// 回调控制器的能力（面板 / 盘面 / 滚轮 / 目录 / 启动 / 收起定时）。
/// 单 module app，weak 避免循环引用。
final class SearchCoordinator: ObservableObject {
    weak var controller: RingController?

    // MARK: - 搜索状态

    /// 全局键盘钩子装不上（没给辅助功能权限）：搜索药丸能点开但打字无反应。
    /// 置位后药丸改显「需辅助功能权限」+ 跳转按钮，避免静默失效。
    @Published var keyboardBlocked = false
    /// 被权限拦下时挂着的 didBecomeActive 观察者：用户在系统设置里勾上权限、
    /// 切回 Sidle 就会收到通知，这里补装一次键盘钩子，不用退出重进搜索。
    private var activationObserver: NSObjectProtocol?

    var searchActive = false
    var searchSavedItems: [RingItem] = []
    /// 退出搜索后要回到的原盘面位置。
    var searchReturnCursor: CGFloat = 0
    /// 搜索药丸在「搜索结果 + 搜索药丸」这条临时盘面上的槽位（恒为 0，但按实际条目算）。
    var searchChipIndex: CGFloat = 0
    var searchText = ""
    /// accessory app 拿不到系统键盘焦点，用全局事件捕获把 keyDown 直接喂给药丸里的真输入框。
    private var searchKeyTap: CFMachPort?
    private var searchKeyTapSource: CFRunLoopSource?
    /// 真正的输入框：由 SwiftUI 通过 NSViewRepresentable 嵌进搜索药丸内部。
    /// 控制器持有同一实例，全局键盘事件直接喂它（accessory app 拿不到系统焦点）。
    /// 位置/淡出/缩放全部交给 SwiftUI 药丸，控制器不再自己摆 frame。
    lazy var searchInput: NSTextField = {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        field.isBezeled = false
        field.drawsBackground = false
        field.isBordered = false
        field.focusRingType = .none
        field.cell?.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 14.5, weight: .medium)
        field.textColor = .textColor
        field.alignment = .left
        field.stringValue = ""
        field.delegate = self.searchInputDelegate
        return field
    }()
    private let searchInputDelegate = SearchInputDelegate()
    static let searchChipID = "__search_entry__"

    deinit {
        // 控制器若在没有正常 exitSearchMode 的情况下释放，兜底摘掉全局 tap，
        // 避免 userInfo 里 unretained 的 self 变野指针。
        removeSearchKeyboard()
    }

    // MARK: - 进入 / 退出

    /// 从搜索药丸进入：一次搜全部 app + 全部收藏文件，不再按当前页分范围。
    /// 盘面临时换成过滤结果，面板夺键盘焦点，打字实时筛，回车启动/打开、Esc 退出。
    func enterSearchMode() {
        guard let controller, controller.panel != nil, !searchActive else { return }
        searchSavedItems = controller.pageItems
        searchReturnCursor = controller.wheel.cur
        // 搜索药丸固定在自己原来的槽位，过滤结果排在它后面。
        let chipIdx = controller.pageItems.firstIndex { $0.id == Self.searchChipID } ?? 0
        searchChipIndex = CGFloat(chipIdx)
        searchActive = true
        searchText = ""
        controller.page.searchActive = true
        controller.page.searchHint = "搜索…"
        controller.cancelHide()
        becomeSearchKey()
        // 输入框本身由 SwiftUI 嵌进药丸视图树（page.searchActive 已置 true），
        // 协调器只负责清空内容、接上文本回调、抢焦点。位置/淡出一律不管。
        searchInput.stringValue = ""
        searchInputDelegate.onTextChanged = { [weak self] text in
            guard let self, self.searchActive else { return }
            self.searchText = text
            self.applySearchFilter()
        }
        applySearchFilter()
        installSearchKeyboard()
        grabSearchFocus()
    }

    /// 让嵌在 SwiftUI 药丸里的输入框成为第一响应者。
    /// nonactivatingPanel 下 makeFirstResponder 常常失败，所以再手动拉一次 field editor；
    /// activate / makeKeyAndOrderFront 到下一 run loop 才生效，AppKit 可能把焦点
    /// 重置回宿主视图，因此延迟一帧再抢一次（此时 SwiftUI 也已把输入框挂进层级）。
    func grabSearchFocus() {
        guard let controller else { return }
        controller.panel?.makeFirstResponder(searchInput)
        _ = searchInput.becomeFirstResponder()
        searchInput.selectText(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.searchActive else { return }
            self.controller?.panel?.makeFirstResponder(self.searchInput)
            _ = self.searchInput.becomeFirstResponder()
        }
    }

    /// 所有文件收藏页里收录的文件，跨页汇总、按路径去重、按名字排。
    /// 只取 filePaths（文件收藏页），不递归文件夹页里的目录内容。
    func allFavoritedFiles() -> [RingItem] {
        guard let controller else { return [] }
        var seen = Set<String>()
        var items: [RingItem] = []
        for panel in controller.panels.panels where panel.isFilePage {
            for item in controller.catalog.favoriteFileItems(paths: panel.filePaths ?? []) where seen.insert(item.id).inserted {
                items.append(item)
            }
        }
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return items
    }

    /// 退出搜索时清空输入框并归还焦点。视图本身由 SwiftUI 撤掉，
    /// 协调器不再管它的层级和 frame。
    func resetSearchInput() {
        guard let controller else { return }
        searchInputDelegate.onTextChanged = nil
        searchInput.stringValue = ""
        if let panel = controller.panel, let content = panel.contentView {
            panel.makeFirstResponder(content)
        }
    }

    func exitSearchMode(rescheduleHide: Bool = true) {
        guard let controller, searchActive else { return }
        searchActive = false
        // 权限提示已从药丸内部提到盘面层，退出搜索必须复位拦截态，
        // 否则整盘会一直压着遮罩。面板切回来时钩子装成功也会清这个标记。
        keyboardBlocked = false
        removeSearchKeyboard()
        resetSearchInput()
        // Esc / 点外面退出也要归还 key 行为，不能只在 hide() 里恢复：
        // 否则面板会一直当强制 key window，把后续按键吞掉，除非用户手动点回原 app。
        restorePanelKeyBehavior()
        controller.page.searchActive = false
        controller.pageItems = searchSavedItems
        controller.page.items = controller.pageItems
        controller.page.dropTargetIndex = nil
        controller.wheel.reset(count: controller.pageItems.count)
        controller.wheel.seed(searchReturnCursor)
        controller.resyncTick()
        if rescheduleHide { controller.scheduleHide() }
    }

    /// 按 searchText 过滤：一次搜全部 app + 全部收藏文件。
    /// 结果摆上盘面，app 在前、文件在后，组内按名字排；点击按各自 kind 启动 / 打开。
    func applySearchFilter() {
        guard let controller, searchActive else { return }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            // 空词（尤其刚点进来还没打字）：盘面保持进入搜索前的原样，
            // 不能把全部 app + 文件一口气铺上来。searchSavedItems 里已经
            // 包含第 0 槽的搜索药丸，不要重复插入。
            controller.pageItems = searchSavedItems
        } else {
            // catalog.all 来自扫描、顺序不定；allFavoritedFiles 已按名字排。合并后统一排序。
            let source = controller.catalog.all + allFavoritedFiles()
            var result = source.filter { item in
                // app 拨盘上看到的是显示名（可能被改名），真名也要能搜到——
                // 否则把 Safari 改成「浏览器」后，搜新名字反而没结果。
                controller.catalog.displayName(for: item).localizedCaseInsensitiveContains(query)
                    || item.name.localizedCaseInsensitiveContains(query)
                    || item.id.localizedCaseInsensitiveContains(query)
            }
            // app 在前、文件在后；组内按显示名排（改过名的 app 按新名排）。
            result.sort { a, b in
                let aApp = a.kind == .app
                let bApp = b.kind == .app
                if aApp != bApp { return aApp }
                return controller.catalog.displayName(for: a).localizedStandardCompare(controller.catalog.displayName(for: b)) == .orderedAscending
            }
            // 药丸本身就是输入框：搜索入口始终占第 0 槽，结果排在后面。
            // 这样它不会被结果挤走，也不会冒出第二个框。
            controller.pageItems = [RingItem.searchEntry] + result
        }
        controller.page.items = controller.pageItems
        controller.page.dropTargetIndex = nil
        controller.wheel.reset(count: controller.pageItems.count)
        // 选中态留在搜索药丸上，文字框和它完全重合；回车会落到第一条结果。
        controller.wheel.seed(searchChipIndex)
        controller.resyncTick()
    }

    // MARK: - 键盘捕获

    /// 面板是 nonactivatingPanel，点击它不会激活 App，原生输入框也拿不到系统焦点。
    /// 键盘改由全局事件捕获直接喂给输入框，这里只负责尽量让它成为 key window。
    func becomeSearchKey() {
        guard let panel = controller?.panel else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.becomesKeyOnlyIfNeeded = false
        panel.makeKeyAndOrderFront(nil)
    }

    func restorePanelKeyBehavior() {
        guard let panel = controller?.panel else { return }
        panel.becomesKeyOnlyIfNeeded = true
    }

    /// accessory app 拿不到系统键盘焦点，本地监视器收不到别的 App 的按键。
    /// 用 CGEventTap 在系统层截 keyDown：快捷键自己处理，字符/退格/IME
    /// 一律送给药丸里的 NSTextField，让它自己走完整输入流程。
    func installSearchKeyboard() {
        guard searchKeyTap == nil else { return }
        let mask: CGEventMask = 1 << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: Self.keyTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // 没辅助功能权限时 tapCreate 返回 nil。置位让药丸显提示 + 跳转按钮，
            // 不再静默失效（药丸看着正常、打字却全无反应）。
            keyboardBlocked = true
            watchActivationWhileBlocked()
            return
        }
        keyboardBlocked = false
        stopWatchingActivation()
        searchKeyTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        searchKeyTapSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// 点击是否落在拨盘的「有效交互带」上（药丸弧带 + 页码条），而不是窗口那块透明矩形。
    /// 透明空白处看着像面板、事件却穿到桌面，点在那种地方 = 点外面，该收起。
    func pointIsOnDial(_ screenPoint: NSPoint) -> Bool {
        guard let controller, let panel = controller.panel else { return false }
        let layout = BandLayout(edge: controller.anchor.edge, metrics: controller.metrics)
        // 屏幕坐标（左下原点）→ 视图坐标（左上原点，y 向下）
        let vx = screenPoint.x - panel.frame.minX
        let vy = panel.frame.maxY - screenPoint.y
        if let grip = RingController.pageGripRect(layout: layout, metrics: controller.metrics,
                                                   pageCount: controller.panels.panels.count),
           grip.contains(CGPoint(x: vx, y: vy)) { return true }
        // 药丸弧带：跟 RingView.hitBand 同一套几何
        let dx = vx - layout.center.x
        let dy = vy - layout.center.y
        let r = hypot(dx, dy)
        let rIn = controller.metrics.tickRadius - 60
        let rOut = controller.metrics.arcRadius + controller.metrics.chipWidth + controller.metrics.cardPadding
        let tol: CGFloat = 10
        guard r >= rIn - tol, r <= rOut + tol else { return false }
        let a = atan2(dy, dx)
        let raw = layout.edge == .right ? layout.angle - a : a - layout.angle
        let offset = atan2(sin(raw), cos(raw))   // 归一化到 [-π, π]
        return abs(offset) <= controller.metrics.tickSpan + 0.08
    }

    /// 系统在回调超时或用户强制禁用后会把 tap 停掉。不在这里重开，
    /// 搜索框会从此打不出字，直到退出重进搜索——所以先于一切逻辑处理。
    static func tapNeedsReenable(_ type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    /// 搜索态下带 ⌘ 的按键：编辑类快捷键继续喂给输入框，其余放行给系统。
    /// 否则 ⌘Q / ⌘W / ⌘Tab 会被 tap 静默吞掉，看起来像 App 卡死。
    static func commandShortcutPassesThrough(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 0, 6, 7, 8, 9: return false   // ⌘A / ⌘Z / ⌘X / ⌘C / ⌘V 留给输入框
        default: return true
        }
    }

    private static let keyTapCallback: CGEventTapCallBack = { _, type, event, refcon in
        // 事件本身由系统持有，返回值只借用、不接管（passRetained 会每键泄漏一个引用）。
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let search = Unmanaged<SearchCoordinator>.fromOpaque(refcon).takeUnretainedValue()

        if SearchCoordinator.tapNeedsReenable(type) {
            if let tap = search.searchKeyTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        guard let controller = search.controller, search.searchActive,
              let nsEvent = NSEvent(cgEvent: event) else {
            return Unmanaged.passUnretained(event)
        }
        // ⌘ 组合键：编辑类之外的（⌘Q、⌘W、⌘Tab…）交还系统。
        if nsEvent.modifierFlags.contains(.command),
           SearchCoordinator.commandShortcutPassesThrough(keyCode: nsEvent.keyCode) {
            return Unmanaged.passUnretained(event)
        }
        // 先走快捷键；返回 true = 已消费，系统里这一下不再送给别的 App。
        if search.handleSearchKey(nsEvent) { return nil }
        // 其余键（含 IME 候选键、退格、粘贴）直接喂给药丸里的真输入框。
        // 药丸滚出可见区时 SwiftUI 会把它连带输入框一起撤掉，滚回来时第一响应者
        // 可能丢了：这里重新抢一次，保证 field editor 总在。
        if search.searchInput.currentEditor() == nil {
            controller.panel?.makeFirstResponder(search.searchInput)
            _ = search.searchInput.becomeFirstResponder()
            search.searchInput.selectText(nil)
        }
        // 面板不是 key window，NSTextField.keyDown 会直接忽略；把事件交给它的
        // field editor 解释，insertText 会经 delegate 回写 stringValue。
        if let editor = search.searchInput.currentEditor() {
            editor.interpretKeyEvents([nsEvent])
        } else {
            search.searchInput.keyDown(with: nsEvent)
        }
        return nil
    }

    /// 权限刚勾上时，App 回到前台会收到 didBecomeActive：补装一次键盘钩子。
    /// 仍装不上（用户没勾或 TCC 要重启才生效）就继续保持提示，不反复弹窗。
    private func watchActivationWhileBlocked() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.searchActive, self.keyboardBlocked else { return }
            self.installSearchKeyboard()
        }
    }

    private func stopWatchingActivation() {
        if let observer = activationObserver {
            NotificationCenter.default.removeObserver(observer)
            activationObserver = nil
        }
    }

    func removeSearchKeyboard() {
        stopWatchingActivation()
        if let tap = searchKeyTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = searchKeyTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
            searchKeyTap = nil
            searchKeyTapSource = nil
        }
    }

    /// 输入法是否正在组合候选词。组合中不能抢 Esc / 回车 / 方向键，
    /// 否则候选无法选字、拼音被打断——交给真输入框自己处理。
    private var imeComposing: Bool {
        (searchInput.currentEditor() as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// 返回 true 表示这个键已被搜索态消费（吃掉、不传给输入框）。
    private func handleSearchKey(_ event: NSEvent) -> Bool {
        // 中文等输入法组合中：一律放行给真输入框，让候选正常选字上屏。
        // 上屏后 NSTextField 的 delegate 会回传完整文本触发过滤。
        if imeComposing { return false }

        // Esc：退出搜索，恢复原盘面。不在这里排收起倒计时——面板留着，
        // 交给 poll 按指针是否离开面板来收（离开即收，跟普通态一致）。
        if event.keyCode == 53 { exitSearchMode(rescheduleHide: false); return true }
        // 回车 / 小键盘回车：启动当前选中的结果（app 启动 / 文件用默认程序打开）。
        if event.keyCode == 36 || event.keyCode == 76 {
            guard let controller else { return true }
            // 光标停在搜索药丸上时，回车落到第一条结果；不会「回车启动搜索框」。
            let idx = max(Int(controller.wheel.cur.rounded()), Int(searchChipIndex) + 1)
            if controller.pageItems.indices.contains(idx) {
                let kind = controller.pageItems[idx].kind
                if kind == .app || kind == .file {
                    controller.launch(controller.pageItems[idx])
                }
            }
            return true
        }
        // 方向键左右 / 上下：复用滚动逻辑翻结果。
        if event.keyCode == 123 || event.keyCode == 125 { nudgeSearch(1); return true }
        if event.keyCode == 126 || event.keyCode == 124 { nudgeSearch(-1); return true }
        // 字符 / 退格 / 中文候选 / ⌘V 粘贴：全部放行给真输入框。
        // 输入结果由 SearchInputDelegate.controlTextDidChange 回传后过滤。
        return false
    }

    private func nudgeSearch(_ delta: CGFloat) {
        guard let controller else { return }
        // 不让选中态退回搜索药丸：它是输入框，不是待启动的条目。
        let floor = searchChipIndex + 1
        let d = controller.wheel.target + delta < floor ? floor - controller.wheel.target : delta
        controller.wheel.nudge(d, precise: false)
    }
}
