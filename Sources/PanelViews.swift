import AppKit
import SwiftUI

/// 承载拨盘的窗口：无边框、半透明、点它不激活 App。
final class RingPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 拖出源的回调桥。NSHostingView 已遵循 NSDraggingSource 且方法不可覆写，
/// 所以另外用一个轻量对象当 source，拖出结束时回调宿主清状态。
private final class DragOutSource: NSObject, NSDraggingSource {
    /// 拖放结束时把系统判定的操作带回来：[] = 取消/落空，其余 = 成功落地。
    var onEnd: ((NSDragOperation) -> Void)?
    /// app 拖出移除专用：只关心松手的屏幕位置（在面板外 = 取消收录）。
    /// app 的 pasteboard 是自定义类型，Finder 不接受，operation 恒为 []，不能靠它判定。
    var onEndAt: ((NSPoint) -> Void)?
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // 真移动：Finder 收到 .move 会把原件从磁盘上挪到落点（不是留一份副本）。
        // 文件和文件夹一视同仁，系统自己播拖放音效，这里不重复播。
        // app 那条 pasteboard 是自定义类型，Finder 不认，这个 mask 不影响它。
        .move
    }
    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnd?(operation)
        onEndAt?(screenPoint)
    }
}

/// app 药丸拖出移除用的 pasteboard item：只写一个自定义 UTI，
/// 绝不放 .fileURL —— 否则 Finder 会把 /Applications 里的 app 真的移走，破坏系统。
private final class AppRemovePasteboardItem: NSObject, NSPasteboardWriting {
    let appID: String
    init(_ id: String) { appID = id }
    static let type = NSPasteboard.PasteboardType("com.sidle.app-remove")
    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { [Self.type] }
    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.type ? appID : nil
    }
}

/// 从 drag 剪贴板读 URL。早期帧 `readObjects(forClasses:)` 常返回空，
/// 补一条读原始 fileURL 字符串的兜底，尽量在拖起来的第一帧就认出是不是 app，
/// 好让「页药丸」提示条跟着拖拽立刻出现，而不是等拖进面板窗口。
func sidleDragURLs(from pb: NSPasteboard) -> [URL] {
    let objects = (pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
    if !objects.isEmpty { return objects }
    let raw = pb.pasteboardItems?.compactMap { item -> URL? in
        guard let s = item.string(forType: .fileURL) else { return nil }
        return URL(string: s) ?? URL(fileURLWithPath: s)
    } ?? []
    return raw
}

/// 拦截滚轮 / 拖动 / 按键的宿主视图。
/// 按住文件 / 文件夹药丸拖出去时，借 DragOutSource 把它丢到桌面 / Finder。
final class RingHostingView<Content: View>: NSHostingView<Content> {
    var onScroll: ((NSEvent) -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    /// 按住药丸拖到屏幕边换位的三段回调（屏幕坐标，AppKit y 向上）。
    /// 拿起 → 跟随 → 落下。超过阈值才算拿起来，短按仍是点击启动 app。
    var onPanBegin: ((NSPoint) -> Void)?
    var onPanMove: ((NSPoint) -> Void)?
    var onPanEnd: ((NSPoint) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    /// SwiftUI 判空时的兜底命中区域（视图坐标，y 向下）。
    /// 只覆盖刻度带那一段弧；弧线以外的透明区仍然返回 nil，点击穿到桌面。
    var fallbackHitTest: ((CGPoint) -> Bool)?

    /// 页面按钮（页码圆点条）在视图坐标（y 向下）里的命中矩形。
    /// 只有 mouseDown 落在它上面才记录拖动起点；nil 表示当前没有页面按钮（单页），不许拖动换边。
    var panGripRect: CGRect?

    /// 从 Finder / 桌面拖文件到拨盘上时回调（URL 列表 + 落点的视图坐标 + Option 键）。
    /// 控制器据此判断存进哪个文件夹（Option = 移动，否则复制）。
    var onDropFiles: (([URL], CGPoint, Bool) -> Void)?
    /// 拖动悬停时回调落点视图坐标，用于高亮目标药丸。nil = 离开。
    var onDropHover: ((CGPoint?) -> Void)?
    /// 右键药丸回调（视图坐标 y 向下），用于「移出收纳盘 / 在访达显示」菜单。
    var onRightClick: ((CGPoint) -> Void)?
    /// 双击药丸回调（视图坐标 y 向下），用于就地改名。
    var onDoubleClick: ((CGPoint) -> Void)?
    /// 药丸带现在是图层驱动（ChipBandView），药丸不再是 SwiftUI Button，点击启动改由这里判定：
    /// 按下时记住点的是哪颗，松手时还在这颗上、且没变成换边 / 拖出 / 双击，就启动它。
    /// 问「这个视图坐标（y 向下）点在哪颗药丸本体上」；没点在药丸上返回 nil。
    var chipAtPoint: ((CGPoint) -> RingItem?)?
    /// 短按药丸松手 → 启动。
    var onChipLaunch: ((RingItem) -> Void)?
    /// 这次 mouseDown 按在药丸本体上的那一颗；不是药丸则为 nil。
    private var pressedChip: RingItem?
    /// 按下的是「可拖出移除」的 app 药丸（见 dragOutAppAt）。
    private var pressedChipAppDrag = false
    /// 拖放进入/离开时通知控制器冻结自动收起、给视觉反馈。
    var onDragEnter: (() -> Void)?
    var onDragExit: (() -> Void)?
    /// 拖进窗口时把 draggingPasteboard 里的真实 URL 分类结果告诉控制器（true = 纯 .app）。
    /// 这是判定「拖的是 app」最可靠的数据源：poll() 里读 .drag 剪贴板常在那帧读不到。
    var onDragClassify: ((Bool) -> Void)?
    /// 按住某颗药丸拖出去：命中则给出要拖出的文件 / 文件夹 URL，没命中返回 nil。
    /// 只有真实存在的文件或文件夹药丸能拖出，app / 虚拟入口一律不响应。
    var dragOutURLAt: ((CGPoint) -> URL?)?
    /// 按住 app 药丸拖出移除：命中可编辑页的 app 时给出它的 id 和图标（做拖影）。
    /// 自动页 / 虚拟入口不响应。app 本体不动，落地只是从本页取消收录。
    var dragOutAppAt: ((CGPoint) -> (id: String, icon: NSImage?)?)?
    /// 拖出真正开始（超过阈值）时通知控制器冻结收起、抑制接下来的误点击。
    var onDragOutBegin: (() -> Void)?
    /// 拖到桌面松手后通知控制器恢复自动收起；operation 为 [] 表示取消，药丸要回来。
    var onDragOutEnd: ((NSDragOperation) -> Void)?
    /// app 拖出结束：传 app id 和松手的屏幕位置，控制器据此判断在面板外 = 取消收录、面板内 = 放回。
    var onAppDragOutEnd: ((String, NSPoint) -> Void)?
    private var dragHighlight = false
    /// 双击第二击：mouseDown 已交控制器改名，紧随的 mouseUp 不能再发 Button action。
    private var skipNextMouseUp = false

    /// 按住文件 / 文件夹药丸准备拖出的屏幕起点与 URL。nil = 这次按下不是可拖出的项。
    private var dragOutStart: NSPoint?
    private var dragOutFile: URL?
    /// 按住 app 药丸准备拖出移除的屏幕起点与 id / 图标。nil = 这次按下不是可移除的 app。
    private var appDragStart: NSPoint?
    private var appDragID: String?
    private var appDragIcon: NSImage?
    /// 这次按下的是文件夹：点击要能钻进去，拖出阈值比文件高一截，防误触。
    private var dragOutIsFolder = false
    /// 已经进入拖出模式：这次 mouseUp 不能当点击启动文件。
    private(set) var draggingOut = false
    private let dragOutThreshold: CGFloat = 10
    private let folderDragThreshold: CGFloat = 24

    /// 注册文件 URL 拖放。在 show() 里创建 hosting 后调用一次即可。
    func registerFolderDrop() {
        registerForDraggedTypes([.fileURL])
    }

    /// 兜住「空白处收不到事件」的坑。
    ///
    /// SwiftUI 只给真正画了东西的地方做命中测试，纯透明区域（刻度带、药丸之间的缝）
    /// 会返回 nil。窗口拿不到视图，滚轮事件就被直接丢掉 —— 表现就是「有时候滚着
    /// 滚着卡住」。这里在 SwiftUI 判定「没有命中」时，只对弧带范围兜底返回自己；
    /// 面板四角的透明区不再吃点击，仍然能点到桌面上。
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        // hitTest 传入的 point 已经是「self 本地坐标」（Apple API 约定），
        // super.hitTest 也是直接用它。这里绝不能 convert(from: superview)——
        // 那会把同一个点再转一次，flipped 不一致时 y 被翻掉，刻度条那侧整片判定
        // 落空、滚轮穿透到桌面（只有压在药丸按钮上时走 super 才滚得动）。
        guard bounds.contains(point) else { return nil }
        let y = isFlipped ? point.y : bounds.height - point.y
        guard fallbackHitTest?(CGPoint(x: point.x, y: y)) ?? false else { return nil }
        return self
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }

    /// 右键：转成视图坐标（y 向下）交给控制器，让它按药丸几何判断点中了谁。
    /// 不调 super —— SwiftUI 的药丸是 tap 手势，右键本就无动作，别弹系统菜单。
    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let p = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        onRightClick?(p)
    }

    private var lastPoint: NSPoint?
    /// 按住的屏幕起点，用来判断「这是要拖动换边，还是只是滚动 / 点击」。
    private var panStart: NSPoint?
    /// 已经进入拖动换边模式：这次松手不能当成点击启动 app。
    private(set) var panning = false
    /// 位移超过这个距离（pt）才算「拖动换边」，短距离仍按滚动 / 点击处理。
    private let panThreshold: CGFloat = 18

    override func mouseDown(with event: NSEvent) {
        lastPoint = event.locationInWindow
        // 三种起手互斥：页码圆点条 → 换边；文件药丸 → 拖出到桌面；别处 → 滚动 / 点击。
        // locationInWindow 是窗口坐标，转成视图坐标（y 向下）再判命中。
        let local = convert(event.locationInWindow, from: nil)
        let viewPoint = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        // 双击第二击：交给控制器改名，不再走 super，免得 SwiftUI Button 再触发一次单击启动。
        if event.clickCount >= 2 {
            panStart = nil
            dragOutStart = nil
            dragOutFile = nil
            skipNextMouseUp = true
            pressedChip = nil
            onDoubleClick?(viewPoint)
            return
        }
        // 任何药丸（含能拖出的文件 / app）：先记下按下的是哪颗，短按松手仍要启动。
        pressedChip = chipAtPoint?(viewPoint)
        if panGripRect?.contains(viewPoint) == true {
            panStart = NSEvent.mouseLocation
            dragOutStart = nil
            dragOutFile = nil
            appDragStart = nil
            appDragID = nil
            dragOutIsFolder = false
        } else if let url = dragOutURLAt?(viewPoint) {
            dragOutStart = NSEvent.mouseLocation
            dragOutFile = url
            appDragStart = nil
            appDragID = nil
            // 文件夹点一下要钻进去，拖出得是「明确在拖」：阈值比文件大一截。
            var isDir: ObjCBool = false
            dragOutIsFolder = FileManager.default.fileExists(atPath: url.path,
                                                             isDirectory: &isDir) && isDir.boolValue
            panStart = nil
        } else if let app = dragOutAppAt?(viewPoint) {
            // app 药丸：按住拖动是从本页移除（app 本体不动），短按仍是点击启动。
            appDragStart = NSEvent.mouseLocation
            appDragID = app.id
            appDragIcon = app.icon
            panStart = nil
            dragOutStart = nil
            dragOutFile = nil
            dragOutIsFolder = false
        } else {
            panStart = nil
            dragOutStart = nil
            dragOutFile = nil
            appDragStart = nil
            appDragID = nil
            dragOutIsFolder = false
        }
        panning = false
        draggingOut = false
        pressedChipAppDrag = appDragStart != nil
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        // 换边优先：位移过了阈值就进入拿起模式，之后跟随指针、不再滚 app。
        if let start = panStart {
            let now = NSEvent.mouseLocation
            let moved = hypot(now.x - start.x, now.y - start.y)
            if !panning, moved >= panThreshold {
                panning = true
                onPanBegin?(start)
            }
            if panning {
                onPanMove?(now)
                return
            }
        }
        // 文件药丸拖出：过了阈值就启动系统拖拽会话，把这颗文件作为拖拽项。
        // 之后的鼠标事件交给 AppKit 的拖拽会话，不再滚 app。
        if let start = dragOutStart, let file = dragOutFile {
            let now = NSEvent.mouseLocation
            let threshold = dragOutIsFolder ? folderDragThreshold : dragOutThreshold
            if !draggingOut, hypot(now.x - start.x, now.y - start.y) >= threshold {
                draggingOut = true
                onDragOutBegin?()
                let item = NSDraggingItem(pasteboardWriter: file as NSURL)
                // 拖影用鼠标附近一小块；contents=nil 时 AppKit 用文件图标当拖影。
                let local = convert(event.locationInWindow, from: nil)
                item.setDraggingFrame(NSRect(x: local.x - 14, y: local.y - 14,
                                             width: 28, height: 28), contents: nil)
                let source = DragOutSource()
                source.onEnd = { [weak self] operation in
                    guard let self else { return }
                    self.dragOutStart = nil
                    self.dragOutFile = nil
                    self.dragOutIsFolder = false
                    self.draggingOut = false
                    self.onDragOutEnd?(operation)
                }
                beginDraggingSession(with: [item], event: event, source: source)
                return
            }
            if draggingOut { return }
        }
        // app 药丸拖出移除：过了阈值就启动拖拽会话。pasteboard 只写自定义类型，
        // 绝不写 .fileURL——否则 Finder 会把 /Applications 里的 app 真的移走。
        if let start = appDragStart, let appID = appDragID {
            let now = NSEvent.mouseLocation
            if hypot(now.x - start.x, now.y - start.y) >= dragOutThreshold {
                appDragStart = nil
                onDragOutBegin?()
                let item = NSDraggingItem(pasteboardWriter: AppRemovePasteboardItem(appID))
                let local = convert(event.locationInWindow, from: nil)
                // 拖影用 app 自己的图标；取不到图标时给个空白拖影（系统仍会跟手）。
                item.setDraggingFrame(NSRect(x: local.x - 14, y: local.y - 14,
                                             width: 28, height: 28), contents: appDragIcon)
                let source = DragOutSource()
                source.onEndAt = { [weak self] point in
                    guard let self, let id = self.appDragID else { return }
                    self.appDragID = nil
                    self.appDragIcon = nil
                    self.draggingOut = false
                    self.onAppDragOutEnd?(id, point)
                }
                let session = beginDraggingSession(with: [item], event: event, source: source)
                // app 的 pasteboard 是自定义类型，Finder 不接受 → 系统判定拖拽失败，
                // 默认会把拖拽图像动画飞回起点（面板里的药丸位置）。移除本就是成功操作，
                // 不要这个"图标回去"的回弹，让它在松手处直接消失。
                session.animatesToStartingPositionsOnCancelOrFail = false
                return
            }
        }
        guard let last = lastPoint else { return }
        onDrag?(event.locationInWindow.y - last.y)
        lastPoint = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        // 双击第二击的 mouseUp：不交给 SwiftUI，免得补发一次 onLaunch。
        if skipNextMouseUp {
            skipNextMouseUp = false
            lastPoint = nil
            return
        }
        let wasPanning = panning
        let wasDraggingOut = draggingOut
        let wasAppDragging = appDragStart != nil
        if panning {
            onPanEnd?(NSEvent.mouseLocation)
        }
        panStart = nil
        panning = false
        dragOutStart = nil
        dragOutFile = nil
        appDragStart = nil
        appDragID = nil
        appDragIcon = nil
        dragOutIsFolder = false
        draggingOut = false
        lastPoint = nil
        // 图层驱动的药丸：短按启动。换边、拖出过、双击（上面已 return）都不算点击；
        // 松手时鼠标还得在这颗药丸本体上——按住拖动滚走了就不启动，跟原来 Button 的判定一致。
        // app 的拖出候选在按下时记下：mouseUp 时它被清空、而 draggingOut 又没置位，
        // 只能靠「按下时可拖出 + 松手时标志没了」反推出拖出会话已经真正开始过。
        let chip = pressedChip
        let appDragBegan = pressedChipAppDrag && !wasAppDragging
        pressedChip = nil
        pressedChipAppDrag = false
        if let chip, !wasPanning, !wasDraggingOut, !appDragBegan {
            let local = convert(event.locationInWindow, from: nil)
            let upPoint = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
            if chipAtPoint?(upPoint) == chip { onChipLaunch?(chip) }
        }
        // 换边 / 拖出过就不把 mouseUp 交给 SwiftUI，否则松手会误触发点击。
        if !wasPanning && !wasDraggingOut && !wasAppDragging { super.mouseUp(with: event) }
    }

    /// 面板不是 key 窗口时的第一下点击：点在药丸上要直接生效（原来 SwiftUI Button 也是这样），
    /// 其余区域照旧只让窗口成为 key。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if let event {
            let local = convert(event.locationInWindow, from: nil)
            let p = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
            if chipAtPoint?(p) != nil { return true }
        }
        return super.acceptsFirstMouse(for: event)
    }

    // MARK: Finder 文件拖放 —— 把文件夹拖到拨盘上生成一页。
    // NSHostingView 已继承 NSDraggingDestination，这里只覆写方法。
    // 必须写在类主体里：泛型类的 extension 不能放 @objc 成员。
    /// pasteboard 里的文件 / 文件夹 URL（拖什么都是文件 URL）。
    private func draggedURLs(from draggingInfo: NSDraggingInfo) -> [URL] {
        sidleDragURLs(from: draggingInfo.draggingPasteboard)
    }

    /// 把窗口坐标的落点转成视图坐标（y 向下，跟 SwiftUI 布局一致）。
    private func viewPoint(of draggingInfo: NSDraggingInfo) -> CGPoint {
        convert(draggingInfo.draggingLocation, from: nil)
    }

    override func draggingEntered(_ draggingInfo: NSDraggingInfo) -> NSDragOperation {
        let urls = draggedURLs(from: draggingInfo)
        let accept = !urls.isEmpty
        if accept, !dragHighlight {
            dragHighlight = true
            onDragEnter?()
        }
        if accept {
            // 用可靠的 draggingPasteboard 判定纯 app，纠正 poll() 里可能读空的误判。
            onDragClassify?(urls.allSatisfy { $0.pathExtension.lowercased() == "app" })
            onDropHover?(viewPoint(of: draggingInfo))
        }
        return accept ? .copy : []
    }

    override func draggingUpdated(_ draggingInfo: NSDraggingInfo) -> NSDragOperation {
        let urls = draggedURLs(from: draggingInfo)
        let accept = !urls.isEmpty
        if accept {
            onDragClassify?(urls.allSatisfy { $0.pathExtension.lowercased() == "app" })
            onDropHover?(viewPoint(of: draggingInfo))
        }
        return accept ? .copy : []
    }

    override func draggingExited(_ draggingInfo: NSDraggingInfo?) {
        if dragHighlight {
            dragHighlight = false
            onDropHover?(nil)
            onDragExit?()
        }
    }

    override func performDragOperation(_ draggingInfo: NSDraggingInfo) -> Bool {
        let urls = draggedURLs(from: draggingInfo)
        dragHighlight = false
        onDropHover?(nil)
        onDragExit?()
        guard !urls.isEmpty else { return false }
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        onDropFiles?(urls, viewPoint(of: draggingInfo), optionHeld)
        return true
    }
}

/// 药丸带（ChipBandView）把点在药丸上的事件交还给宿主视图，靠这个标记沿视图树找到它。
extension RingHostingView: ChipEventRouting {}
