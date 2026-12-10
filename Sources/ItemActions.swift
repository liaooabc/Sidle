import AppKit
import SwiftUI

/// 文件夹页右键菜单的窗口。必须继承 NativeGlassPanel —— 普通 NSPanel 拿不到
/// active appearance，SwiftUI 的 .glassEffect 会降级成一块厚白磨砂。
private final class FolderMenuPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}



extension RingController {
    /// 右键药丸弹菜单。三类可响应：
    /// - 文件夹页顶层 .folder → 在访达显示 / 移出收纳盘
    /// - 混合页顶层 .file    → 在访达显示 / 移出收藏
    /// - app 药丸（自定义页）→ 在访达显示 / 从本页移除；自动页只给「在访达显示」
    /// 其它项（虚拟按钮、子目录里的文件、搜索入口）都不响应，免得误删。
    func handleRightClick(at viewPoint: CGPoint) {
        guard panel != nil,
              panels.panels.indices.contains(pageIndex) else { return }
        let current = panels.panels[pageIndex]
        let isFolderTop = current.isFolder && folderBrowseRoot == nil
        // 混合页钻进子目录后也是磁盘内容，右键不再弹「移出收藏」。
        let mixedTop = current.isFilePage && folderBrowseRoot == nil
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        guard let idx = dropIndex(at: viewPoint, layout: layout),
              pageItems.indices.contains(idx) else { return }
        let item = pageItems[idx]

        // 认出这一颗是什么、能不能移除。app 用 bundle id 认身份（跟加入时一致），
        // 文件/文件夹用磁盘路径。
        enum RightTarget { case folder, file, app(removable: Bool) }
        let target: RightTarget?
        if isFolderTop && item.kind == .folder {
            target = .folder
        } else if mixedTop && item.kind == .file {
            target = .file
        } else if item.kind == .app {
            // 自动页（全部/最近/常用）的 app 是系统收录的，移不掉，只给查看。
            target = .app(removable: !current.automatic)
        } else {
            target = nil
        }
        guard let target else { return }

        let path = item.url.standardizedFileURL.path
        let panelID = current.id
        let appID = item.id
        // 自动页的 app 没有「移除」项，菜单少一行、高度也跟着收。
        let showsRemove: Bool
        switch target {
        case .folder, .file: showsRemove = true
        case .app(let removable): showsRemove = removable
        }

        guard let host = panel else { return }
        dismissActionMenu(rescheduleHide: false)

        // 锚在被右键那颗药丸本身，不是鼠标——指针落在两颗之间时菜单会悬在半空，
        // 看不出对应谁（小夭反馈"不知道我右键哪个本体"）。用 dropChipCenter 算中心，
        // 它跟 dropIndex 命中判定同一套坐标，保证取到的就是被点中那颗。
        // 视图坐标(y 向下)换成屏幕坐标。
        let chipCenter = dropChipCenter(idx, layout: layout)
        let anchor = NSPoint(x: host.frame.minX + chipCenter.x,
                             y: host.frame.maxY - chipCenter.y)
        let visible = host.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? host.frame
        // 内容 130×(60 或 30) + 22 的阴影余量；少一行时收成一行的高度。
        let menuSize = CGSize(width: 152, height: showsRemove ? 72 : 48)
        let gap: CGFloat = 8
        let origin: NSPoint
        switch layout.edge {
        case .left:
            // 贴左：菜单在药丸右侧（往屏幕内）弹，垂直中心对齐药丸。
            let preferred = anchor.x + gap
            let x = preferred + menuSize.width <= visible.maxX - 8
                ? preferred : anchor.x - gap - menuSize.width
            origin = NSPoint(x: min(max(x, visible.minX + 8), visible.maxX - menuSize.width - 8),
                             y: min(max(anchor.y - menuSize.height / 2, visible.minY + 8),
                                    visible.maxY - menuSize.height - 8))
        case .right:
            // 贴右：菜单在药丸左侧弹。
            let preferred = anchor.x - gap - menuSize.width
            let x = preferred >= visible.minX + 8
                ? preferred : anchor.x + gap
            origin = NSPoint(x: min(max(x, visible.minX + 8), visible.maxX - menuSize.width - 8),
                             y: min(max(anchor.y - menuSize.height / 2, visible.minY + 8),
                                    visible.maxY - menuSize.height - 8))
        case .top, .bottom:
            // 贴上下时药丸竖排，水平对齐药丸中心，往屏幕内那侧弹。
            let below = anchor.y - menuSize.height - gap
            let above = anchor.y + gap
            let y = layout.edge == .top
                ? (above + menuSize.height <= visible.maxY - 8 ? above : below)
                : (below >= visible.minY + 8 ? below : above)
            origin = NSPoint(x: min(max(anchor.x - menuSize.width / 2, visible.minX + 8),
                                    visible.maxX - menuSize.width - 8),
                             y: min(max(y, visible.minY + 8), visible.maxY - menuSize.height - 8))
        }

        let menu = FolderMenuPanel(contentRect: NSRect(origin: origin, size: menuSize),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        menu.isOpaque = false
        menu.backgroundColor = .clear
        menu.hasShadow = false
        menu.level = .popUpMenu
        menu.ignoresMouseEvents = false
        menu.hidesOnDeactivate = false
        menu.becomesKeyOnlyIfNeeded = true
        menu.animationBehavior = .none
        menu.isMovable = false
        menu.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let actionMenuView = FolderActionMenu(
            onShowInFinder: { [weak self] in
                guard let self else { return }
                self.dismissActionMenu()
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                self.hide()
            },
            onRemove: { [weak self] in
                guard let self else { return }
                self.dismissActionMenu()
                switch target {
                case .folder: self.panels.removeFolder(from: panelID, path: path)
                case .file:   self.panels.removeFile(from: panelID, path: path)
                case .app:    self.panels.remove(appID, from: panelID)
                }
                self.cancelHide()
                self.refreshPage()
            },
            glassOpacity: dialAppearance.glassOpacity
        )
        var configured = actionMenuView
        switch target {
        case .folder:
            configured.removeTitle = L("移出收纳盘"); configured.removeIcon = "folder.badge.minus"
        case .file:
            configured.removeTitle = L("移出收藏"); configured.removeIcon = "bookmark.slash"
        case .app(let removable):
            // 原 app.badge.minus 在本机 SF Symbols 里不存在，渲染成空白——图标位空着
            // 却还占宽，文字被顶偏。换成确实存在的 rectangle.badge.xmark。
            configured.removeTitle = L("从本页移除"); configured.removeIcon = "rectangle.badge.xmark"
            configured.showsRemove = removable
        }
        menu.contentView = NSHostingView(rootView: configured.frame(width: menuSize.width, height: menuSize.height))
        menu.orderFrontRegardless()
        actionMenu = menu
        cancelHide()

        // 下一帧再装监视器，免得「打开菜单」那次右键立刻被判成点外面。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.actionMenu === menu else { return }
            self.actionMenuMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                guard let self, let open = self.actionMenu else { return }
                if !open.frame.contains(NSEvent.mouseLocation) { self.dismissActionMenu() }
            }
        }
    }

    /// 关掉右键菜单并恢复拨盘正常的收起计时。hide() 里传 false，免得收起过程又排一次。
    func dismissActionMenu(rescheduleHide: Bool = true) {
        if let monitor = actionMenuMonitor {
            NSEvent.removeMonitor(monitor)
            actionMenuMonitor = nil
        }
        guard let menu = actionMenu else { return }
        actionMenu = nil
        menu.orderOut(nil)
        menu.contentView = nil
        if rescheduleHide {
            cancelHide()
            scheduleHide()
        }
    }

    /// 虚拟入口（添加 / 新建 / 返回）没有显示名，不响应改名。
    func handleDoubleClick(at viewPoint: CGPoint) {
        pendingLaunch?.cancel()
        pendingLaunch = nil
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        guard let idx = dropIndex(at: viewPoint, layout: layout),
              pageItems.indices.contains(idx) else { return }
        let item = pageItems[idx]
        guard item.kind == .app || item.kind == .file || item.kind == .folder else { return }
        renamePill(item)
    }

    /// 独立命名窗口改拨盘显示名。留空 = 恢复系统原名。
    /// catalog 是 RingRoot 的 @ObservedObject，改完自动重绘，不用手动刷新拨盘。
    private func renamePill(_ item: RingItem) {
        let alert = NSAlert()
        // 显示被改名条目自己的图标，别用默认的应用图标——否则拖动/改名时容易认错对象。
        if let icon = item.icon { alert.icon = icon }
        alert.messageText = L("改名")
        alert.informativeText = L("只改拨盘里显示的名字，不会改动磁盘上的文件。")
        alert.addButton(withTitle: L("改名"))
        alert.addButton(withTitle: L("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = catalog.customNames[item.id] ?? item.name
        field.placeholderString = item.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        catalog.setCustomName(field.stringValue, for: item.id)
    }

}
