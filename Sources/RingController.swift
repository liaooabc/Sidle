import AppKit
import SwiftUI
import QuartzCore

/// CADisplayLink 需要一个 NSObject 当 target。RingController 不是 NSObject，
/// 用这个轻量代理转发每帧回调，不必把控制器改成 NSObject 牵动全局。
private final class FrameTickProxy: NSObject {
    var onTick: ((CADisplayLink) -> Void)?
    @objc fileprivate func tick(_ link: CADisplayLink) { onTick?(link) }
}


/// 拖 .app 进来后的选页窗口。必须继承 NativeGlassPanel，理由同 FolderMenuPanel。
final class AppPickerPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}


/// 拨盘的全部生命周期：指针监听 → 触发展开 → 旋转 → 启动 → 收起。
final class RingController {
    // 注：右键菜单 / 双击改名已拆到 ItemActions.swift 的 extension。
    // Swift 的 private 只在声明文件内可见，故这些被 extension 访问的状态放宽为 internal。
    // 本 App 是单 module，无外部消费者，internal 与 private 的实际隔离效果相同。

    /// 拨盘内搜索协调器：状态与键盘捕获都在里面，控制器经 search.xxx 访问。
    lazy var search: SearchCoordinator = {
        let coordinator = SearchCoordinator()
        coordinator.controller = self
        return coordinator
    }()

    /// 按住空格的文件预览状态。键监听在控制器这边（要读面板 / 焦点 / 搜索态），
    /// 状态本身交给 RingView 显示——分开设，预览分支之外零开销。
    let filePreview = FilePreviewState()
    /// 空格监听用 listenOnly 的 CGEventTap：只看不吞，不影响别的 App 打字、
    /// 也不跟搜索那条 keyDown tap 抢事件。面板展开时装、收起时摘。
    private var previewKeyTap: CFMachPort?
    private var previewKeyTapSource: CFRunLoopSource?

    var anchor: Anchor = .leftCenter {
        didSet {
            guard anchor != oldValue else { return }
            hide()
            // 吸附边变了：让 AppDelegate 把菜单栏图标换成对应朝向（左原样/右镜像/上下旋转）。
            onAnchorChanged?(anchor)
        }
    }
    var metrics: RingMetrics = .medium
    var dwell: TimeInterval = 0.14
    /// 常驻显示开关（像 Dock 一样一直挂在屏幕上）。缺省=关。
    /// 开启：启动即显示、指针离开不自动收、点面板外不关、贴边不再触发弹出/收起；
    /// 只有热键 / 菜单栏 / 关掉开关才收起。关闭：回到贴边停留弹出、离开自动收起。
    var persistent: Bool = false {
        didSet {
            guard persistent != oldValue else { return }
            cancelHide()                // 切模式时别让旧定时器还生效
            if persistent {
                if let panel { applyPanelBehavior(panel) }  // 已在屏幕上：立刻切全屏行为
                if panel == nil, let screen = NSScreen.main { show(on: screen) }
            } else {
                hide()                  // 关掉常驻：收起，回到贴边自动弹收
            }
        }
    }
    /// 空状态提示里「去设置添加」用；由 AppDelegate 注入，避免在控制器里抓 AppKit 全局。
    var onOpenSettings: (() -> Void)?
    /// 吸附边变化回调（拖动换边、设置里改吸附位置都走 anchor 的 didSet）。
    var onAnchorChanged: ((Anchor) -> Void)?

    /// 扫描结果（「全部」页就是它）。
    let catalog = AppCatalog()
    /// 用户排的页。
    let panels = PanelStore()
    /// 「最近使用」页的数据源：监听 app 激活，记录时间和次数。
    let recents = RecentStore()
    /// 当前页 + 切页过渡量，喂给 RingView。
    let page = PageState()
    /// 当前页真正在滚的那串 app。
    var pageItems: [RingItem] = []
    var pageIndex = 0
    /// 文件夹页当前浏览的子目录（相对根路径）；切页 / 重新展开时清成根目录。
    var folderSubPath = ""
    /// 收纳盘当前打开的是哪个根文件夹（绝对路径）。nil = 停在收纳盘顶层（列文件夹）。
    var folderBrowseRoot: String?
    // MARK: 拖拽状态（真身住 DropCoordinator，这里只转发，调用点不动）

    // 落点药丸的 id 前缀：DropCoordinator.swift 的 extension 里要用，放宽 internal。
    static let appPageChipPrefix = "__apppage_drop__"
    static let fileDropChipID = "__file_drop__"


    /// Tier 2④：拖拽落点的 17 个瞬时状态全部搬到 DropCoordinator。
    /// 计算属性转发让 poll/show/hide/hosting 回调保持原样；internal 供新文件里的 extension 访问。
    private let drop = DropCoordinator()
    var fileDragActive: Bool {
        get { drop.fileDragActive }
        set { drop.fileDragActive = newValue }
    }
    var draggingAppOnly: Bool {
        get { drop.draggingAppOnly }
        set { drop.draggingAppOnly = newValue }
    }
    var appPageDropMode: Bool {
        get { drop.appPageDropMode }
        set { drop.appPageDropMode = newValue }
    }
    var appPageDropSavedItems: [RingItem] {
        get { drop.appPageDropSavedItems }
        set { drop.appPageDropSavedItems = newValue }
    }
    var appPageDropSavedCursor: CGFloat {
        get { drop.appPageDropSavedCursor }
        set { drop.appPageDropSavedCursor = newValue }
    }
    var dragHoverTargetIndex: Int? {
        get { drop.dragHoverTargetIndex }
        set { drop.dragHoverTargetIndex = newValue }
    }
    var fileDropMode: Bool {
        get { drop.fileDropMode }
        set { drop.fileDropMode = newValue }
    }
    var fileDropSavedItems: [RingItem] {
        get { drop.fileDropSavedItems }
        set { drop.fileDropSavedItems = newValue }
    }
    var fileDropSavedCursor: CGFloat {
        get { drop.fileDropSavedCursor }
        set { drop.fileDropSavedCursor = newValue }
    }
    var revealFolderOnShow: Bool {
        get { drop.revealFolderOnShow }
        set { drop.revealFolderOnShow = newValue }
    }
    var dropGuide: NSPanel? {
        get { drop.dropGuide }
        set { drop.dropGuide = newValue }
    }
    var dropGuideKey: String {
        get { drop.dropGuideKey }
        set { drop.dropGuideKey = newValue }
    }
    var appPicker: NSPanel? {
        get { drop.appPicker }
        set { drop.appPicker = newValue }
    }
    var appPickerMonitor: Any? {
        get { drop.appPickerMonitor }
        set { drop.appPickerMonitor = newValue }
    }
    var pendingApp: (id: String, name: String)? {
        get { drop.pendingApp }
        set { drop.pendingApp = newValue }
    }
    var dragPressPoint: NSPoint? {
        get { drop.dragPressPoint }
        set { drop.dragPressPoint = newValue }
    }
    var dragPasteboardAtPress: Int {
        get { drop.dragPasteboardAtPress }
        set { drop.dragPasteboardAtPress = newValue }
    }

    /// 文件夹页右键的自绘小菜单：跟拨盘同一套玻璃材质，贴着药丸弹、不遮挡。
    var actionMenu: NSPanel?
    /// 点菜单外面就收起；菜单一关就摘掉监视器。
    var actionMenuMonitor: Any?

    /// 上次展开的位置：记页 id + 页内序号。用 id 不用序号——设置里能增删/重排页，
    /// 序号会错位；id 才认得出是哪一页。只存起来，读写靠 UserDefaults。
    enum LastSpot {
        static let panelID = "orbit.lastPanelID"
        static let cursor = "orbit.lastCursor"
    }

    let wheel = Wheel()
    var panel: RingPanel?
    private var pollTimer: Timer?
    /// 帧推进改由 CADisplayLink 驱动：回调与屏幕 vsync 硬件锁相，每帧精确落在刷新点上，
    /// 不再是 Timer 那种「相位随机 + 4ms 容差」的软时钟。这是滚动跟手的关键。
    private var displayLink: CADisplayLink?
    private let frameProxy = FrameTickProxy()
    private var scrollMonitor: Any?
    /// 全局滚轮兜底：本地监听只能拿到「发给本 App」的事件。鼠标压在刻度条那侧时，
    /// 窗口偶尔判不命中，事件被系统派给桌面/别的 App，本地监听收不到 → 滚不动。
    /// 全局监听拿得到所有 App 的滚轮，用屏幕坐标过滤到面板窗口内即可补齐。
    /// 两者互斥（发给本 App 的不会进全局监听），不会重复计数。
    private var globalScrollMonitor: Any?
    private var lastMonitored: NSEvent?
    private var candidate: (Anchor, Date)?
    private var armed = true
    /// 菜单栏点出面板后临时钉住，指针移到面板上就解除（见 toggleFromMenuBar / poll）。
    private var menuBarPin = false
    private var hideWork: DispatchWorkItem?
    private var lastScan = Date.distantPast
    /// 最近一次「竖向滚 app」的时刻：滚动条停手 0.8 秒后淡出。
    private var lastAppScroll = Date.distantPast
    /// 调试钩子 ORBIT_BAR=1：滚动条常亮，截图验证用，正式使用不受影响。
    private var barPinned = false

    // 滚动音效：跨过一颗 app 播一次系统自带的 Pop。
    /// 上一次发声时对准的格子；切页/重摆时同步它，避免 cur 被重置时误响一声。
    private var lastTickIndex = 0
    private var lastTickTime = Date.distantPast
    /// 滚动音效开关、音量与音色，由设置面板写入；默认开、音量 0.5、Tink。
    var soundEnabled = true
    var soundVolume: Float = 0.5
    var soundName: String = ScrollSound.tink.rawValue {
        didSet { rebuildTickSound() }
    }
    /// 拨盘外观（玻璃背景开关）。ObservableObject：设置面板直接改它，拨盘即时重绘。
    let dialAppearance = DialAppearance()
    /// 拖动换边的视图状态，跟 RingView 共享同一个实例。
    private let drag = DragState()
    /// 拖动拿起那一刻的窗口原点与鼠标屏幕点，用来把窗口跟着指针挪。
    private var panOrigin: NSPoint = .zero
    private var panMouseStart: NSPoint = .zero
    /// 是否正在拖动换边：poll 据此冻结自动收起。
    private var isPanning = false
    /// 是否正把文件药丸拖出到桌面：同样冻结收起，免得拖到一半面板没了。
    private var isDraggingOut = false
    /// 本次拖出的文件药丸：拖影一拿起就从拨盘上摘掉，落空再放回来。
    private var dragOutItem: RingItem?
    private var dragOutIndex = 0
    /// 拖出的是不是页顶层的收录项（文件收藏页的文件/文件夹，或收纳盘顶层的文件夹）。
    /// 只有顶层收录项落地成功才真正取消收录；钻进文件夹内部拖出来的只是副本。
    private var dragOutFromShelf = false
    /// 一次拖动结束后，紧接着的那次 mouseUp 会被 SwiftUI 误判成点击启动；
    /// 用时间戳压住一小段窗口内的 launch。
    private var suppressLaunchUntil = Date.distantPast
    /// 单击启动要等一个双击判定窗口：双击第二击到来时取消它，改弹改名窗口。
    var pendingLaunch: DispatchWorkItem?
    private let doubleClickDelay: TimeInterval = 0.26
    /// 滚动音：缓存一个实例，避免每次跨格都去读 aiff 文件再 new 一个（那是 IO，
    /// 一秒十几次，甩动时会攒成微卡顿）。播放前先 stop 再 play，同一实例连播也能干净重头。
    /// 是否发声由 soundEnabled 在播放处判断，与缓存无关。
    private lazy var tickSound: NSSound? = ScrollSound.named(self.soundName).makeSound()
    private func rebuildTickSound() {
        tickSound = ScrollSound.named(soundName).makeSound()
    }
    /// 文件落进拨盘的确认音（跟滚动的 Pop 分开，听感上一听就知道存好了）。
    private lazy var dropSound: NSSound? = {
        NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: true)
    }()

    // 横向切页的手势账本。
    /// 翻一页需要的横向位移。26pt 大约是一根手指在触控板上轻扫一下的距离。
    private let pageStep: CGFloat = 26
    /// 当前手势里累积的横向位移，够一个 `pageStep` 就翻一页，翻完清零。
    private var pageAccum: CGFloat = 0
    /// 上一次翻页的时刻。触控板一次横扫能发几十个事件，靠它限速，
    /// 否则高速滑动会 0.1 秒内连跳好几页。
    private var lastFlip = Date.distantPast
    /// 上一次切页滚动的方向与时刻。横扫限速 0.12s 短于滚入动画 0.26s，
    /// 同方向连翻时让上一次滚动接着收尾，别把内容甩回起点反复抖；
    /// 反向翻页才重置到新页该来的一侧。
    private var lastScrollDir = 0
    private var lastScrollAt = Date.distantPast

    /// 翻页滚动：带子上焦点的起点/终点（带子索引坐标）与推进进度。
    /// 用帧循环推进而不是 SwiftUI 动画：每帧的值可读、可打断，连翻时
    /// 能从当前焦点接着滚，不会几次动画抢同一个状态。
    private var stripFrom: CGFloat = 0
    private var stripTo: CGFloat = 0
    private var stripProgress: CGFloat = 1
    /// 当前页在带子里的起始索引。连翻时用它把「带子焦点」换算回「页内焦点」，
    /// 让新带子从上一趟滚到的位置接着走，而不是从头再来。
    private var stripCurrentOffset: CGFloat = 0
    /// 上一趟带子里「当前页」的起点。连翻换算必须用上一次的偏移，
    /// 不能用这次的——反向连翻时两页前后顺序对调，用这次的会把焦点甩出去。
    private var stripPrevOffset: CGFloat = 0
    /// 带子上的两个里程碑焦点：旧页退干净的焦点、新页开始进的焦点。
    /// 焦点走这两点之间的空档时弧上没有药丸——这就是「零重叠」的窗口。
    private var stripFocusA: CGFloat = 0
    private var stripFocusB: CGFloat = 0
    /// 里程碑时间分配：旧页退场 49% / 空档 2% / 新页进场 49%。
    /// 零重叠要求旧页退干净新页才进，中间必须留一点空档；压到 2% 让它
    /// 短到看不出停顿，又不至于两页同框。
    private let stripMarkA: CGFloat = 0.49
    private let stripMarkB: CGFloat = 0.51
    /// 滚动时长：拉伸预滚照旧，行程约 4 格。零重叠的串行交接继续提速到 0.3s，
    /// 三段比例不变，仍看得清旧页退干净、新页才进。
    private let stripDuration: TimeInterval = 0.3

    // 边界「下拉刷新式续翻」：最近一次有位移的滚动输入时刻。
    // 鼠标滚轮没有 phase，靠它判断「停手了」；触控板走 .ended/.cancelled。
    private var lastEdgeInput = Date.distantPast
    /// 最近一次边界拉伸是不是触控板（phase 非空）。帧定时器只对鼠标做停手兜底：
    /// 触控板手指停住还没抬时绝不能翻页，必须等 .ended。
    private var lastEdgeHadPhase = false

    // MARK: 启动

    func start() {
        reloadApps(force: true)
        recents.start()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
        timer.tolerance = 0.008
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func reloadApps(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastScan) > 30 else { return }
        lastScan = Date()
        let scanned = Catalog.scan()
        if !scanned.isEmpty { catalog.update(scanned) }
    }

    // MARK: 指针轮询

    /// 从面板外框裁出「贴屏幕边」的触发区，两个维度独立控制：
    /// - depth：朝屏幕内的进深（贴边多近才算），四条边统一。
    /// - alongLength：沿边方向的长度，取面板中段这么长的一段（面板全长约 500pt）。
    ///
    /// 两个维度都传 nil 时原样返回整块面板外框——拖文件时用，落点提示尽早出现。
    private func triggerZone(from full: CGRect, edge: Edge,
                             depth: CGFloat?, alongLength: CGFloat?) -> CGRect {
        guard let depth else { return full }
        let vertical = edge == .left || edge == .right
        var strip: CGRect
        switch edge {
        case .left:   strip = CGRect(x: full.minX, y: full.minY, width: depth, height: full.height)
        case .right:  strip = CGRect(x: full.maxX - depth, y: full.minY, width: depth, height: full.height)
        case .bottom: strip = CGRect(x: full.minX, y: full.minY, width: full.width, height: depth)
        case .top:    strip = CGRect(x: full.minX, y: full.maxY - depth, width: full.width, height: depth)
        }
        // 沿边只留居中一段：鼠标贴着边上下滑时，必须滑到面板正中那一小段才唤出，
        // 不再一进入整条刻度尺的范围就弹。以面板自身中心为准，贴角锚点也正确。
        if let along = alongLength {
            let span = vertical ? strip.height : strip.width
            if along < span {
                if vertical {
                    strip = CGRect(x: strip.minX, y: strip.midY - along / 2,
                                   width: strip.width, height: along)
                } else {
                    strip = CGRect(x: strip.midX - along / 2, y: strip.minY,
                                   width: along, height: strip.height)
                }
            }
        }
        return strip
    }

    private func poll() {
        if previewMode { return }
        let point = NSEvent.mouseLocation
        // 搜索态：点面板有效交互带以外 = 用户不再需要输入，直接收起。
        // 走 poll（每 1/30 秒）而不是 CGEventTap：accessory app 下 tap 不可靠。
        if search.searchActive, NSEvent.pressedMouseButtons & 1 != 0, !search.pointIsOnDial(point) {
            DispatchQueue.main.async { self.hide() }
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        else { return }
        updateFileDragState()
        // 触发区 = 贴屏幕边 + 沿边居中一段：进深 40pt，沿边只留中段 200pt。
        // 用户说的「上下」指沿边滑动那段长度（不是贴屏幕上下边）：旧版沿边铺满
        // 整块面板 500pt，鼠标贴着边上下一滑、刚进刻度尺范围就弹，太容易了。
        // 现在沿边收成中间一小段，要滑到面板正中才唤出；进深四条边统一 40pt。
        // 注意「不收起」判定用的是整块 panel.frame（下面 +24 那支），跟触发区无关，
        // 所以弹出后鼠标往里走 / 沿边滑到药丸上照样不收、能接着滚。
        // 拖文件时两个维度都传 nil 走完整面板范围，落点提示一进边就出现。
        let fullZone = BandLayout(edge: anchor.edge, metrics: metrics).frame(on: screen.frame, anchor: anchor)
        let zone = triggerZone(from: fullZone, edge: anchor.edge,
                               depth: fileDragActive ? nil : 40,
                               alongLength: fileDragActive ? nil : 200)

        if let panel {
            // 从设置面板点「预览」时，指针本来就是离开面板的，不能让它 0.26s 后收起来。
            // 拖动换边期间也绝不能收——窗口正跟着指针走，任何一帧的滞后都会被误判成「离开了」。
            // 右键菜单 / app 选页窗口开着时指针在弹窗上（不在拨盘矩形里），也不能收。
            // 菜单栏点出的面板先钉住；指针一进面板（含 24pt 容差）就解钉，
            // 之后交给正常判定：停在面板上不收、离开就收。
            let inPanel = panel.frame.insetBy(dx: -24, dy: -24).contains(point)
            if menuBarPin && inPanel { menuBarPin = false }
            // 搜索态也不钉住：打字时手在键盘、鼠标停在面板上不会动，
            // 一旦鼠标离开 panel 就是明确的「不需要了」，直接收。
            if menuBarPin || isPanning || isDraggingOut || previewUntil != nil
                || actionMenu != nil || appPicker != nil || inPanel {
                cancelHide()
            } else if persistent {
                // 常驻：指针离开绝不自动收起，面板一直挂在屏幕上。
                cancelHide()
            } else {
                scheduleHide()
            }
            if !zone.contains(point) { armed = true }
            return
        }

        guard armed else {
            if !zone.contains(point) { armed = true }
            return
        }

        guard zone.contains(point) else {
            candidate = nil
            return
        }

        // 正从桌面拖文件时：免掉停留延时，立刻弹出到文件夹页，
        // 好让用户把文件一路拖进来松手。没有文件夹页就临时建一个空的收纳盘。
        if fileDragActive {
            candidate = nil
            // 主动拖东西到边缘是明确意图，不算「贴边误触」——总开关关掉也照样弹落点。
            // 普通文件/文件夹：还是进文件收藏页，松手收成药丸。
            // 纯 app：停在当前页就好，松手弹「加入哪一页」窗口，绝不跳到文件页。
            revealFolderOnShow = !draggingAppOnly
            show(on: screen)
            return
        }

        // 常驻模式下面板本就一直显示；万一被手动收起（热键/菜单栏），
        // 也不要因为贴边停留又自动弹——常驻只靠手动呼出。清掉候选免得拿旧时间戳立刻弹。
        guard !persistent else {
            candidate = nil
            return
        }

        if let current = candidate, current.0 == anchor {
            if Date().timeIntervalSince(current.1) >= dwell {
                candidate = nil
                show(on: screen)
            }
        } else {
            candidate = (anchor, Date())
        }
    }

    /// 调试用：直接展开，不需要指针进热区，也不自动收起。
    private var previewMode = false
    /// 非 nil 时面板强制常开（设置面板里点「预览」后的几秒）。
    private var previewUntil: Date?

    func presentForPreview() {
        previewMode = true
        guard let screen = NSScreen.main else { return }
        show(on: screen)
    }

    // MARK: 展开 / 收起

    /// 贴边方向的小位移：出场从屏幕外这点距离滑进来，退场滑回去。
    /// 只动 10pt——Apple 的弹出层主要靠透明度讲故事，位移只是给一个方向暗示，
    /// 大了反而显得拖沓。屏幕坐标 AppKit 原点在左下。
    private static func entryOffset(edge: Edge, distance: CGFloat) -> (dx: CGFloat, dy: CGFloat) {
        switch edge {
        case .left:  return (-distance, 0)
        case .right: return ( distance, 0)
        case .bottom: return (0, -distance)
        case .top:   return (0,  distance)
        }
    }

    /// 以「贴着屏幕的那条边」为轴的水平缩放，再叠加贴边方向的位移。
    ///
    /// 缩放锚点必须钉在贴边侧：默认以中心缩放时，面板是「从中间鼓出来」，
    /// 看着像弹窗；锚在边上才是「从屏幕边里长出来」。这里不用改 anchorPoint
    /// （改它要同步补偿 position，容易跳），而是用矩阵把原点搬到锚点再搬回来：
    ///   T = Translate(anchor) · Scale · Translate(-anchor)
    /// 位移放在最外层，不受缩放倍率影响。
    /// 注意 NSHostingView 是 flipped，AppKit 的 dy 要取反。
    private static func entryTransform(edge: Edge, size: CGSize,
                                       offset: (dx: CGFloat, dy: CGFloat),
                                       scaleX: CGFloat) -> CATransform3D {
        let anchor: CGPoint
        switch edge {
        case .left:   anchor = CGPoint(x: 0, y: size.height / 2)
        case .right:  anchor = CGPoint(x: size.width, y: size.height / 2)
        case .bottom: anchor = CGPoint(x: size.width / 2, y: 0)
        case .top:    anchor = CGPoint(x: size.width / 2, y: size.height)
        }
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, anchor.x, anchor.y, 0)
        t = CATransform3DScale(t, scaleX, 1, 1)
        t = CATransform3DTranslate(t, -anchor.x, -anchor.y, 0)
        return CATransform3DTranslate(t, offset.dx, -offset.dy, 0)
    }

    /// 面板进出场动画。两条属性分开走各自最省的通道，都不触发 SwiftUI 重新 layout：
    /// - alpha 走窗口层（AppKit 隐式动画，GPU 合成，不重绘内容）；
    /// - 位移走 backing layer 的 transform（纯渲染变换，窗口 frame 纹丝不动）。
    /// 上一版把位移做在 `setFrame` 上，frame 每帧变 → hosting 跟着 resize →
    /// 整棵 SwiftUI 树每帧重排（玻璃/阴影/渐变全在内），那才是「卡」的根因。
    /// 可打断：新动画对同一属性赋值会直接替换在途那条，从当前值接上。
    private func animatePanel(_ panel: RingPanel,
                              alpha: CGFloat,
                              entry: CATransform3D,
                              entering: Bool,
                              duration: TimeInterval,
                              curve: CAMediaTimingFunctionName,
                              useSpring: Bool,
                              completion: (() -> Void)? = nil) {
        guard let layer = panel.contentView?.layer else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: curve)
                ctx.allowsImplicitAnimation = true
                panel.animator().alphaValue = alpha
            }, completionHandler: completion)
            return
        }
        let endModel = entering ? CATransform3DIdentity : entry
        // 打断在途动画（进出快速反复）：把 model 拉到 presentation 当前值再起新动画，
        // 视觉上从眼前这一帧接上，不会跳回起点。alpha 走 animator() 本身取当前值，
        // 这里只需处理 transform。
        if !entering, let pres = layer.presentation() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = pres.transform
            CATransaction.commit()
        }
        layer.removeAnimation(forKey: "panelEntry")
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: curve)
            ctx.allowsImplicitAnimation = true
            panel.animator().alphaValue = alpha
        }, completionHandler: {
            // CA 动画只改 presentation；收尾时把 model 同步到终点，防止回落跳变。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = endModel
            CATransaction.commit()
            completion?()
        })

        let anim: CAAnimation
        if useSpring {
            // 出场用真弹簧：轻微过冲让面板「啪」地落位，而不是匀速滑到位。
            // ζ = damping / (2·√(mass·stiffness)) = 22 / (2·√220) ≈ 0.74，
            // 过冲约 0.4%，肉眼看是一下子吸住，不会弹两下。
            let spring = CASpringAnimation(keyPath: "transform")
            spring.mass = 1
            spring.stiffness = 220
            spring.damping = 22
            spring.initialVelocity = 0
            spring.fromValue = NSValue(caTransform3D: entering ? entry : CATransform3DIdentity)
            spring.toValue = NSValue(caTransform3D: endModel)
            // settlingDuration 由参数算出来（约 0.3s），比手填时长可靠。
            spring.duration = spring.settlingDuration
            spring.fillMode = .forwards
            spring.isRemovedOnCompletion = false
            anim = spring
        } else {
            let basic = CABasicAnimation(keyPath: "transform")
            basic.fromValue = NSValue(caTransform3D: entering ? entry : CATransform3DIdentity)
            basic.toValue = NSValue(caTransform3D: endModel)
            basic.duration = duration
            basic.timingFunction = CAMediaTimingFunction(name: curve)
            basic.fillMode = .forwards
            basic.isRemovedOnCompletion = false
            anim = basic
        }
        layer.add(anim, forKey: "panelEntry")
    }

    private func show(on screen: NSScreen) {
        reloadApps()
        // 一个 app 都扫不到也要弹：视图层有空页提示（「这页还没有 app」/「去设置里添加」），
        // 否则用户只看到鼠标贴边毫无反应，根本不知道去哪加东西。
        // 面板展开后，页码条由面板自己画；撤掉提前显示的落点指示。
        hideDropGuide()

        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let frame = layout.frame(on: screen.frame, anchor: anchor)

        // 回到上次那页、那颗：翻到哪就记到哪，下次展开接着用。
        // 页被删了就退回第一页；页内序号超范围（设里改过 app）就夹回末尾。
        let defaults = UserDefaults.standard
        let savedID = defaults.string(forKey: LastSpot.panelID)
        let savedCursor = defaults.integer(forKey: LastSpot.cursor)
        let savedIndex = savedID.flatMap { id in panels.panels.firstIndex(where: { $0.id == id }) }
        pageIndex = min(max(savedIndex ?? 0, 0), max(panels.panels.count - 1, 0))
        // 拖文件靠近屏幕边：默认进「文件收藏页」，松手就把文件收成一颗药丸。
        // 有收藏页就进最近那页；一个都没有就临时建一个空的文件收藏页。
        // 要存进文件夹：先自己切到文件夹页，再拖文件进去（dropFiles 认当前页）。
        var openingForFileDrop = false
        if revealFolderOnShow {
            revealFolderOnShow = false
            if let at = panels.panels.lastIndex(where: { $0.isFilePage }) {
                pageIndex = at
            } else if let id = panels.addFilePage(paths: [], name: L("文件收藏")) {
                pageIndex = panels.panels.firstIndex(where: { $0.id == id }) ?? pageIndex
            }
            // 拖着文件弹出来的：盘上换成「添加文件」药丸当落点（不再用玻璃提示卡）。
            openingForFileDrop = true
        }
        // 玻璃提示卡彻底不用了：文件/app 落点都走各自的药丸。
        page.dropHovering = false
        // 每次展开文件夹页都回到收纳盘顶层，不记住上次进了哪个文件夹。
        folderSubPath = ""
        folderBrowseRoot = nil
        let normalItems = pageItemsFor(pageIndex)
        if draggingAppOnly {
            let chips = appPageDropChips()
            if !chips.isEmpty {
                // 存好原盘面：松手没命中页时恢复得回去。焦点摆第一页药丸。
                appPageDropSavedItems = normalItems
                appPageDropSavedCursor = CGFloat(min(max(savedCursor, 0), max(normalItems.count - 1, 0)))
                appPageDropMode = true
                pageItems = chips
            } else {
                pageItems = normalItems
            }
        } else if openingForFileDrop {
            // 普通文件拖进来：盘上只留一颗「添加文件」药丸当落点。
            fileDropSavedItems = normalItems
            fileDropSavedCursor = CGFloat(min(max(savedCursor, 0), max(normalItems.count - 1, 0)))
            fileDropMode = true
            pageItems = fileDropChips()
        } else {
            pageItems = normalItems
        }
        wheel.reset(count: pageItems.count)
        if !pageItems.isEmpty {
            let onDropChip = (draggingAppOnly && appPageDropMode) || openingForFileDrop
            let seed = onDropChip ? 0 : min(max(savedCursor, 0), pageItems.count - 1)
            wheel.seed(CGFloat(seed))
        }
        // 调试钩子：ORBIT_AT=0 直接摆到第一个、=999 摆到最后，截图验版面用。
        if let raw = ProcessInfo.processInfo.environment["ORBIT_AT"], let value = Double(raw) {
            wheel.seed(CGFloat(value))
        }
        resyncTick()
        // 每次展开都是「没在滚」的状态：位置条先藏着，滚一下才淡入。
        wheel.barVisible = false
        lastAppScroll = .distantPast
        lastEdgeInput = .distantPast
        lastEdgeHadPhase = false
        wheel.releasePull()
        clearPullHint()
        barPinned = ProcessInfo.processInfo.environment["ORBIT_BAR"] == "1"
        if barPinned { wheel.barVisible = true }

        page.items = pageItems
        page.index = pageIndex
        page.total = panels.panels.count
        syncPageKind(pageIndex)
        page.opacity = 1
        page.shift = 0
        Debug.log("show pages=\(panels.panels.map { $0.name }) index=\(pageIndex) "
                  + "items=\(pageItems.count) first=\(pageItems.first?.name ?? "-")")

        drag.dragging = false
        let hosting = RingHostingView(rootView: RingRoot(wheel: wheel,
                                                         page: page,
                                                         catalog: catalog,
                                                         dialAppearance: dialAppearance,
                                                         drag: drag,
                                                         filePreview: filePreview,
                                                         metrics: metrics,
                                                         layout: layout,
                                                         onLaunch: { [weak self] item in
                                                             guard let self else { return }
                                                             // 刚拖动换边落下时的那次误触发点击要吞掉，
                                                             // 但正常的药丸点击照常启动。
                                                             guard Date() > self.suppressLaunchUntil else { return }
                                                             // 延迟一个双击判定窗口：若紧接着来第二击就取消启动改改名。
                                                             self.pendingLaunch?.cancel()
                                                             let work = DispatchWorkItem { [weak self] in
                                                                 guard let self else { return }
                                                                 self.pendingLaunch = nil
                                                                 guard Date() > self.suppressLaunchUntil else { return }
                                                                 self.launch(item)
                                                             }
                                                             self.pendingLaunch = work
                                                             DispatchQueue.main.asyncAfter(
                                                                 deadline: .now() + self.doubleClickDelay,
                                                                 execute: work)
                                                         },
                                                         onPickPage: { [weak self] index in
                                                             self?.pickPage(index)
                                                         },
                                                         onOpenSettings: { [weak self] in
                                                             self?.onOpenSettings?()
                                                         },
                                                         onAddFiles: { [weak self] in
                                                             self?.addFilesViaPicker()
                                                         },
                                                         search: search,
                                                         searchField: search.searchInput,
                                                         onOpenAccessibility: { [weak self] in
                                                             self?.openAccessibilitySettings()
                                                         }))
        // 只有按在「页面按钮」（页码圆点条）上才允许拖动换边；别处按下照旧是滚动/点击。
        // 命中矩形按版面几何算，跟 RingView.dotsAnchor 一一对应（见 pageGripRect）。
        hosting.panGripRect = Self.pageGripRect(layout: layout, metrics: metrics,
                                                pageCount: panels.panels.count)
        // 从 Finder / 桌面拖文件到拨盘上：存进目标文件夹。
        hosting.registerFolderDrop()
        hosting.onDropFiles = { [weak self] urls, viewPoint, optionHeld in
            self?.dropFiles(urls, at: viewPoint, move: optionHeld)
        }
        hosting.onDropHover = { [weak self] point in
            self?.hoverDrop(at: point)
        }
        hosting.onDragEnter = { [weak self] in
            guard let self else { return }
            self.cancelHide()                  // 拖着东西进来别让面板收掉
        }
        // 拖进面板窗口时用可靠的 draggingPasteboard 二次判定 app：
        // poll() 里读 .drag 剪贴板常在那帧读不到 URL，会把 app 误判成普通文件并切到文件页。
        hosting.onDragClassify = { [weak self] appOnly in
            self?.applyDragClassification(appOnly)
        }
        hosting.onDragExit = { [weak self] in
            self?.armHideAfterDragLeave()
        }
        hosting.onRightClick = { [weak self] point in
            self?.handleRightClick(at: point)
        }
        // 双击药丸：取消排队中的单击启动，弹独立窗口改拨盘显示名。
        hosting.onDoubleClick = { [weak self] point in
            self?.handleDoubleClick(at: point)
        }
        // 按住 app 药丸拖出移除：只对可编辑 app 页（appIDs != nil）生效。
        // 自动页（全部/最近/常用）是扫描生成的，移除后下次扫描还会回来，不给拖。
        // 落点药丸（.appPage）和虚拟入口也不响应。
        hosting.dragOutAppAt = { [weak self] point in
            guard let self,
                  self.panels.panels.indices.contains(self.pageIndex),
                  self.panels.panels[self.pageIndex].appIDs != nil else { return nil }
            let layout = BandLayout(edge: self.anchor.edge, metrics: self.metrics)
            guard let idx = self.dropIndex(at: point, layout: layout),
                  self.pageItems.indices.contains(idx) else { return nil }
            let item = self.pageItems[idx]
            guard item.kind == .app else { return nil }
            // 记下这颗 app：onDragOutBegin 会像文件那样把它从盘面摘掉（拿起即消失），
            // 落空时 onAppDragOutEnd 再放回来，成功移除则刷新盘面。
            self.dragOutItem = item
            self.dragOutIndex = idx
            return (id: item.id, icon: item.icon)
        }
        // 按住文件 / 文件夹药丸拖出到桌面：命中真实存在的项目才给 URL，app / 虚拟入口不拖出。
        hosting.dragOutURLAt = { [weak self] point in
            guard let self else { return nil }
            let layout = BandLayout(edge: self.anchor.edge, metrics: self.metrics)
            guard let idx = self.dropIndex(at: point, layout: layout),
                  self.pageItems.indices.contains(idx) else { return nil }
            let item = self.pageItems[idx]
            guard item.kind == .file || item.kind == .folder else { return nil }
            let url = item.url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            self.dragOutItem = item
            self.dragOutIndex = idx
            // 页顶层的两项才是「收录」：混合页的文件/文件夹，或收纳盘顶层的文件夹。
            // 钻进某个文件夹后看到的子项只是磁盘内容，拖出去是副本，不该取消收录。
            if self.panels.panels.indices.contains(self.pageIndex) {
                let panel = self.panels.panels[self.pageIndex]
                // 钻进文件夹后看到的是磁盘内容，拖出来只是副本，不算取消收录。
                self.dragOutFromShelf = (panel.isFilePage || panel.isFolder)
                    && self.folderBrowseRoot == nil
            } else {
                self.dragOutFromShelf = false
            }
            return url
        }
        hosting.onDragOutBegin = { [weak self] in
            guard let self else { return }
            self.isDraggingOut = true
            self.cancelHide()
            // 拖出结束的 mouseUp 会被当成点击启动文件，压一小段窗口吞掉。
            self.suppressLaunchUntil = Date().addingTimeInterval(0.4)
            // 拖影一拿起，拨盘里这颗药丸就消失；落空了再在 onDragOutEnd 放回来。
            guard let item = self.dragOutItem,
                  let idx = self.pageItems.firstIndex(where: { $0.id == item.id }) else { return }
            self.dragOutIndex = idx
            let rest = self.pageItems.filter { $0.id != item.id }
            withAnimation(.easeOut(duration: 0.12)) {
                self.pageItems = rest
                self.page.items = rest
            }
            let keep = min(max(Int(self.wheel.cur.rounded()), 0), max(rest.count - 1, 0))
            self.wheel.reset(count: rest.count)
            self.wheel.seed(CGFloat(keep))
        }
        hosting.onDragOutEnd = { [weak self] operation in
            guard let self else { return }
            self.isDraggingOut = false
            defer { self.armHideAfterDragLeave() }
            let item = self.dragOutItem
            self.dragOutItem = nil
            guard let item else { return }
            let succeeded = operation != []
            if succeeded && self.dragOutFromShelf,
               self.panels.panels.indices.contains(self.pageIndex) {
                let panelID = self.panels.panels[self.pageIndex].id
                let url = item.url.standardizedFileURL
                // 文件和文件夹一视同仁：取消收录 + 真移动磁盘原件。
                // 系统按 .move 处理时原件已被挪到落点，下面的 fileExists 自然跳过；
                // 落点只接受 .copy 时原件还在，这里补删，完成「移动」而不是「复制」。
                if item.kind == .folder {
                    self.panels.removeFolder(from: panelID, path: url.path)
                } else {
                    self.panels.removeFile(from: panelID, path: url.path)
                }
                // 兜底：只在原件仍留在「本页中转目录」里时才补删（说明落点只接受了复制，
                // 系统没帮我们移走）。已被系统 move 走、或路径不在中转目录的，一律不碰。
                // 两边都先解析符号链接再比边界：收藏目录里若有指向外部的软链，
                // 不解析的话 hasPrefix 会误判「还在中转目录」，补删就伤到目录外的文件。
                let shelf = sidleShelfDirectory(for: panelID).resolvingSymlinksInPath().standardizedFileURL.path
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                let stillInShelf = resolved.hasPrefix(shelf + "/")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if stillInShelf, FileManager.default.fileExists(atPath: url.path) {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                self.refreshPage()
            } else {
                // 拖到一半取消 / 拖空（或钻进文件夹后只是复制出去）：药丸回到原位。
                let items = self.pageItemsFor(self.pageIndex)
                self.pageItems = items
                self.page.items = items
                self.wheel.reset(count: items.count)
                self.wheel.seed(CGFloat(min(self.dragOutIndex, max(items.count - 1, 0))))
            }
            self.dragOutFromShelf = false
        }
        // app 拖出移除：松手在面板外 = 从本页取消收录（app 本体不动）；
        // 面板内 / 面板已不在 = 落空，药丸放回原位（拿起时已被 onDragOutBegin 摘掉）。
        // 用屏幕坐标判定，给面板矩形留 12pt 容差，免得贴着边松手就误移除。
        hosting.onAppDragOutEnd = { [weak self] appID, screenPoint in
            guard let self else { return }
            self.isDraggingOut = false
            self.dragOutItem = nil
            defer { self.armHideAfterDragLeave() }
            // 只有真正从这页移除才不还原；其余情况都把摘掉的药丸放回来，跟文件落空一致。
            let restore = {
                let items = self.pageItemsFor(self.pageIndex)
                withAnimation(.easeOut(duration: 0.12)) {
                    self.pageItems = items
                    self.page.items = items
                }
                self.wheel.reset(count: items.count)
                self.wheel.seed(CGFloat(min(self.dragOutIndex, max(items.count - 1, 0))))
            }
            if let frame = self.panel?.frame,
               frame.insetBy(dx: -12, dy: -12).contains(screenPoint) {
                restore()
                return
            }
            guard self.panels.panels.indices.contains(self.pageIndex),
                  self.panels.panels[self.pageIndex].appIDs != nil else { restore(); return }
            let panelID = self.panels.panels[self.pageIndex].id
            // 再确认一次：这几帧里页可能已经变了，app 得还在这页上才移除。
            guard self.panels.contains(appID, in: panelID) else { restore(); return }
            self.panels.remove(appID, from: panelID)
            // 播 Dock 移除 app 同款「poof」音效（烟雾动画已撤掉）。
            let dockPoof = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif"
            if FileManager.default.fileExists(atPath: dockPoof),
               let sound = NSSound(contentsOfFile: dockPoof, byReference: false) {
                sound.play()
            } else {
                NSSound(named: .init("Pop"))?.play()
            }
            self.refreshPage()
        }
        // 兜底命中区对齐「整片面板背景」：半径从「刻度内侧」一直铺到「药丸末端」
        // （和 RingView.panelBackdrop 同范围），角度在可见扇区内。
        // 小夭要的是「刻度条往屏幕内到 app 那一整片都能滚」，不能只有药丸那一条
        // 细底衬能滚——看得到玻璃背景的地方就该能滚。药丸自身仍走 super 命中。
        let bandIn = metrics.tickRadius - 60
        let bandOut = metrics.arcRadius + metrics.chipWidth + metrics.cardPadding
        let bandHalfAngle = metrics.tickSpan + 0.03
        hosting.fallbackHitTest = { [layout] point in
            let dx = point.x - layout.center.x
            let dy = point.y - layout.center.y
            let radius = sqrt(dx * dx + dy * dy)
            guard radius >= bandIn, radius <= bandOut else { return false }
            var delta = atan2(dy, dx) - layout.angle
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            return abs(delta) <= bandHalfAngle
        }
        // 滚动按 Apple 的列表来：手指走「一颗药丸的弧长」（≈46pt）就翻一颗，1:1。
        // 事件只累积 target，真正的推进在帧定时器里做（见 startFrameTimer）。
        hosting.onScroll = { [weak self] event in
            self?.applyScroll(event)
        }
        hosting.onDrag = { [weak self] delta in
            guard let self else { return }
            self.wheel.nudge(-delta / self.metrics.chipPitch, precise: true)
            self.markAppScroll()
        }
        // 按住药丸拖动换边：拿起 → 窗口跟指针走 → 松手吸附到最近的边。
        hosting.onPanBegin = { [weak self] mouse in
            guard let self, let panel = self.panel else { return }
            self.panOrigin = panel.frame.origin
            self.panMouseStart = mouse
            self.isPanning = true
            self.cancelHide()                 // 拖到一半别被自动收起
            withAnimation(.easeOut(duration: 0.12)) { self.drag.dragging = true }
            Debug.log("pan begin mouse=\(mouse)")
        }
        hosting.onPanMove = { [weak self] mouse in
            guard let self, let panel = self.panel else { return }
            var f = panel.frame
            f.origin = NSPoint(x: self.panOrigin.x + (mouse.x - self.panMouseStart.x),
                               y: self.panOrigin.y + (mouse.y - self.panMouseStart.y))
            panel.setFrame(f, display: true)
        }
        hosting.onPanEnd = { [weak self] mouse in
            self?.finishPan(at: mouse)
        }

        let panel = RingPanel(contentRect: frame,
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered,
                              defer: false)
        panel.isOpaque = false
        // 窗口自身不铺底色：矩形底色在浅色壁纸/白窗口上会比周围暗 1%，
        // 一整块方块看得见。改由 SwiftUI 沿弧线画一层同样 0.008 的药丸带
        // （见 RingView.hitBand / chip 的底衬）—— 肉眼看不见，但像素存在，
        // 滚轮事件仍然进得来；弧线以外的区域彻底透明，点击直接穿到桌面。
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 跟随系统深浅色。调试时可用 ORBIT_APPEARANCE=light / dark 钉死一种，
        // 方便不动系统设置就验证两套配色（原生玻璃的明暗也吃这个 appearance）。
        switch ProcessInfo.processInfo.environment["ORBIT_APPEARANCE"] {
        case "light": panel.appearance = NSAppearance(named: .aqua)
        case "dark": panel.appearance = NSAppearance(named: .darkAqua)
        default: panel.appearance = nil
        }
        // 台前调度（Stage Manager）开启时，屏幕左侧会多出一条 app 缩略图带，
        // 它的窗口层级比 .floating 高，会把拨盘压在下面（药丸左端、刻度、指针
        // 全被遮住一半）。提到 .popUpMenu（101，与 Dock 右键菜单同级）后，
        // 缩略图带、Dock、普通窗口都在拨盘下面。
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.isMovable = false
        applyPanelBehavior(panel)
        // 搜索输入框现在是药丸内部的 SwiftUI 子视图，不需要额外容器层；
        // hosting 直接当 contentView，整棵视图树由 SwiftUI 自己管。
        hosting.frame = panel.contentLayoutRect
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
        Debug.log("show \(anchor.rawValue) frame=\(frame) size=\(layout.size) center=\(layout.center)")

        // ── 出场动画：窗口自己「从贴边的那一侧长出来」。
        // 起点是贴边 10pt 外、水平压到 94%、全透明；缩放锚点钉在贴边侧，
        // 所以看起来是从屏幕边缘展开，而不是从中间鼓起。
        // 窗口 frame 一次到位、动画期间纹丝不动；缩放和位移都交给 layer transform，
        // 这样 hosting 不会每帧 resize，SwiftUI 那棵树不用重排。
        let entry = Self.entryTransform(edge: anchor.edge,
                                        size: panel.contentView?.bounds.size ?? layout.size,
                                        offset: Self.entryOffset(edge: anchor.edge, distance: 10),
                                        scaleX: 0.94)
        panel.setFrame(frame, display: false)
        panel.alphaValue = 0
        // 先把 backing layer 摆到起点，保证 orderFront 的第一帧就在屏幕外，
        // 不会先闪一下目标位置。
        panel.contentView?.layer?.transform = entry
        panel.orderFrontRegardless()
        animatePanel(panel, alpha: 1, entry: entry, entering: true,
                     duration: 0.18, curve: .easeOut, useSpring: true)

        startFrameTimer()
        installPreviewKeys()
        // 常驻模式点面板外不收起；自动模式靠 poll 的指针离开判定收起，都不需要点外面监视器。
        // 滚动事件再补一条本地监听：宿主视图偶尔会因为鼠标停在透明区域、
        // 或者指针恰好压在药丸上而被 SwiftUI 的命中测试吃掉，事件就断了。
        // 监听拿到的是同一批事件，用事件对象本身去重，不会算两次。
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let panel = self.panel else { return event }
                // 右键菜单开着时，任何滚动都收掉它。菜单是独立 NSPanel，
                // 鼠标压在菜单上滚时 windowNumber 不等于拨盘，走不到 deliverScroll，
                // 所以要在窗口过滤之前先关。
                if self.actionMenu != nil { self.dismissActionMenu(rescheduleHide: false) }
                // 本地监听能收到本 App 所有窗口的滚轮事件（含设置面板）。
                // 只认拨盘窗口自己的，其余原样放行，别把设置面板的滚动喂给拨盘。
                guard event.windowNumber == panel.windowNumber else { return event }
                Debug.log("mon dx=\(event.scrollingDeltaX) dy=\(event.scrollingDeltaY) "
                          + "ph=\(event.phase.rawValue) win=\(event.windowNumber)")
                self.lastMonitored = event
                self.deliverScroll(event)
                return event
            }
        }
        // 全局兜底：拿所有 App 的滚轮，只处理鼠标确实落在面板窗口里的那些。
        // 发给本 App 的事件不会进全局监听，所以和上面的本地监听互斥、不重复。
        if globalScrollMonitor == nil {
            globalScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let panel = self.panel else { return }
                let mouse = NSEvent.mouseLocation
                guard panel.frame.contains(mouse) else { return }
                self.deliverScroll(event)
            }
        }

        // 调试钩子：ORBIT_PAGE=1 展开后直接切到第 2 页，截图验页点 / 换页用。
        if let raw = ProcessInfo.processInfo.environment["ORBIT_PAGE"], let value = Int(raw), value > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.pickPage(value)
            }
        }
    }

    // MARK: 拖动换边

    /// 页面按钮（页码圆点条）的命中矩形，视图坐标 y 向下。几何必须与 RingView.dotsAnchor
    /// 一致：贴左右时圆心在 `inset` 那条窄缝、沿边居中；贴上下时同理但横排。
    /// 外扩 6pt 容错，鼠标不必压得分毫不差。单页时页码条不显示 → 返回 nil → 不许拖动。
    static func pageGripRect(layout: BandLayout, metrics: RingMetrics,
                                     pageCount: Int) -> CGRect? {
        guard pageCount > 1 else { return nil }
        let vertical = layout.edge == .left || layout.edge == .right
        // 圆心照抄 RingView.dotsAnchor，尺寸照抄 PageDotsView。
        let center = dotsCenter(layout: layout, metrics: metrics)
        let dotSize = pageDotsSize(pageCount: pageCount, vertical: vertical)
        let pad: CGFloat = 6
        return CGRect(x: center.x - dotSize.width / 2 - pad,
                      y: center.y - dotSize.height / 2 - pad,
                      width: dotSize.width + pad * 2,
                      height: dotSize.height + pad * 2)
    }

    /// 松手落位：按指针离哪条屏幕边最近，算出新的吸附点，写回偏好并原地重摆。
    /// 用最近的边 + 沿边位置（三档）拼出 Anchor，跟设置里的点选一一对应。
    private func finishPan(at mouse: NSPoint) {
        defer {
            // 落下后短暂压住点击：这次 mouseUp 的残影不该启动任何 app。
            suppressLaunchUntil = Date().addingTimeInterval(0.25)
        }
        isPanning = false
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let screen else {
            drag.dragging = false
            return
        }
        let f = screen.frame
        // 只吸附左右两条边（上下不做）：按鼠标在屏幕左半 / 右半决定贴哪边。
        // 沿边仍分三档：下 1/3、中 1/3、上 1/3。
        let goLeft = mouse.x < f.midX
        let frac = (mouse.y - f.minY) / f.height
        let newAnchor: Anchor = goLeft
            ? (frac < 1/3 ? .leftBottom : frac > 2/3 ? .leftTop : .leftCenter)
            : (frac < 1/3 ? .rightBottom : frac > 2/3 ? .rightTop : .rightCenter)

        Debug.log("pan end mouse=\(mouse) → \(newAnchor.rawValue) (was \(anchor.rawValue))")
        // 注意：这里不要提前把 drag.dragging 设回 false。松手后窗口仍停在旧 layout
        // （旧朝向）上，若此刻解除拖动，视图会用旧朝向画出完整圆弧，跟着 hide 的淡出
        // 一起闪一帧「原来的弧」，0.16s 后 show 换成新朝向才变——就是那一下闪现。
        // 保持 dragging=true 期间视图只有页码条、没有圆弧；等下面 show() 用新 layout
        // 重建窗口时，show 内部的 drag.dragging=false 与新朝向淡入同时生效，不再闪。

        let changed = newAnchor != anchor
        anchor = newAnchor
        if changed {
            // 写回偏好 + 通知设置面板同步吸附点显示（下次启动也认新位置）。
            UserDefaults.standard.set(newAnchor.rawValue, forKey: PrefKey.anchor)
            NotificationCenter.default.post(name: .sidleAnchorChanged, object: newAnchor)
        }
        armed = false                      // 指针还在新边上，别立刻又触发一次展开抖动
        // 无论换没换边都收起重摆：窗口被拖到了指针处，必须归位到吸附点。
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
            // 用松手时那块屏幕重摆，多屏时也不会跑回主屏。
            self.show(on: screen)
        }
    }

    /// 菜单栏左键专用：面板开着就收，没开就弹。
    /// 从菜单栏点出时指针还停在屏幕顶上、离面板很远，正常轮询 0.26s 就会收掉；
    /// 所以先把面板钉住，等指针走到面板上再交还常规判定（指针一进面板就解钉）。
    func toggleFromMenuBar() {
        if panel != nil {
            hide()
        } else {
            guard let screen = NSScreen.main else { return }
            menuBarPin = true
            show(on: screen)
        }
    }

    // MARK: 外部入口（全局热键 / URL scheme）

    /// 幂等呼出：已经开着就保持，不 toggle 掉。给 URL scheme 和快捷键用——
    /// 外部动作期望「呼出」，连按两次不该把盘收回去。
    func revealFromExternal() {
        guard panel == nil else { return }
        guard let screen = NSScreen.main else { return }
        menuBarPin = true
        show(on: screen)
    }

    /// 按页 id 或页名打开指定页。找不到就只呼出当前页，不报错打断用户。
    func openPage(fromExternal query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let idx = panels.panels.firstIndex {
            $0.id.lowercased() == q || $0.name.lowercased() == q
        }
        revealFromExternal()
        guard let idx else { return }
        // show() 会按上次停留位置恢复，异步切到目标页，避免和 show 的转场抢时序。
        DispatchQueue.main.async { [weak self] in self?.pickPage(idx) }
    }

    /// 按 bundle id / 系统真名 / 自定义显示名启动 App 并收起拨盘。
    /// 大小写与空白不敏感；找不到就什么都不做（URL scheme 不该弹错误框打扰）。
    func launchApp(fromExternal query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return }
        reloadApps(force: true)
        guard let item = catalog.all.first(where: { app in
            app.kind == .app &&
            (app.id.lowercased() == q
             || app.name.lowercased() == q
             || catalog.displayName(for: app).lowercased() == q)
        }) else { return }
        launch(item)
    }

    func hide() {
        menuBarPin = false
        previewMode = false
        previewUntil = nil
        dismissActionMenu(rescheduleHide: false)
        hideWork?.cancel()
        hideWork = nil
        guard let panel else { return }
        self.panel = nil
        armed = false
        cancelHide()
        stopFrameTimer()
        removeScrollMonitor()
        removePreviewKeys()
        filePreview.hide()
        rememberSpot()
        // 收起时若还在 app / 文件落点模式，把标志清掉；下次 show 会重建正常盘面。
        appPageDropMode = false
        fileDropMode = false
        // 搜索态收起：摘键盘监视、恢复面板的非激活式 key 行为。
        if search.searchActive { search.exitSearchMode(rescheduleHide: false) }
        search.restorePanelKeyBehavior()
        page.dropHovering = false
        wheel.barVisible = false
        lastAppScroll = .distantPast
        // 帧循环已停，半截滚动带子不会自己收尾；清掉，下次展开从干净盘面开始。
        if page.stripItems != nil {
            page.stripItems = nil
            page.stripGapRange = nil
            page.stripFocus = 0
            stripProgress = 1
        }

        // 退场动画：往贴边里缩回去 + 淡出。缩放比出场稍浅（96%），
        // 离开比出现更干脆，不拖尾巴。动画结束才拔窗口，
        // 用 group 的 completionHandler 而不是裸 asyncAfter——后者不与动画同步，
        // 快速反复呼出/收起时会把「上一次的收尾」落到新窗口上。
        let exit = Self.entryTransform(edge: anchor.edge,
                                       size: panel.contentView?.bounds.size ?? panel.frame.size,
                                       offset: Self.entryOffset(edge: anchor.edge, distance: 10),
                                       scaleX: 0.96)
        animatePanel(panel, alpha: 0,
                     entry: exit, entering: false,
                     duration: 0.14, curve: .easeIn, useSpring: false) {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        // 文件还在拖、只是指针离开了面板：淡出后把落点指示挂回去，
        // 用户不会瞬间失去目标。
        if fileDragActive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self, self.fileDragActive else { return }
                self.showDropGuide()
            }
        }
    }

    func scheduleHide() {
        // 常驻模式下，任何路径的自动收起都禁掉（鼠标离开、拖动离开、换页、菜单关闭等），
        // 面板只由手动动作关闭。显式 hide() 不受影响（启动 app、Esc、菜单栏 toggle）。
        guard !persistent else { return }
        guard hideWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hideWork = nil
            self?.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    /// 文件拖放离开面板后，恢复正常的自动收起计时。
    private func armHideAfterDragLeave() {
        scheduleHide()
    }


    // MARK: 设置面板用的小接口

    /// 已收录的 app 数量（设置面板里显示）。
    var appCount: Int { catalog.all.count }

    /// 一次性改写各项偏好，设置面板和菜单栏共用。
    func apply(anchor: Anchor, sizeName: String, dwell: Double,
               soundEnabled: Bool, soundVolume: Float, soundName: String, persistent: Bool) {
        self.anchor = anchor
        self.metrics = RingMetrics.preset(sizeName)
        self.dwell = dwell
        self.soundEnabled = soundEnabled
        self.soundVolume = soundVolume
        self.soundName = soundName
        self.persistent = persistent
    }

    /// 全屏行为：常驻时去掉 .fullScreenAuxiliary，进全屏 App 后面板留在普通桌面、
    /// 被全屏窗口盖住（像 Dock 那样），不强行浮到全屏之上。关掉常驻恢复原行为。
    private func applyPanelBehavior(_ panel: NSPanel) {
        panel.collectionBehavior = persistent
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    /// 从设置面板点「预览」：先把盘摆出来，几秒后自己收掉，
    /// 期间不因为指针不在面板上而立刻收起。
    func flashPreview(seconds: TimeInterval = 4.5) {
        previewUntil = Date().addingTimeInterval(seconds)
        if panel == nil, let screen = NSScreen.main {
            show(on: screen)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.previewUntil = nil
            self?.hide()
        }
    }

    /// 设置面板右上角「预览拨盘」：开关式。点开后一直挂着（previewMode 让 poll 不自动收），
    /// 再点一次关掉。跟「预览一次」的几秒自动收是两回事。
    func togglePreview() {
        if panel != nil {
            hide()   // hide 里会清掉 previewMode / previewUntil
        } else {
            previewUntil = nil
            presentForPreview()
        }
    }

    // MARK: 滚动

    /// 滚动事件统一入口：本地监听先到，宿主视图随后还会收到同一个事件对象，别算两次。
    private func applyScroll(_ event: NSEvent) {
        if event === lastMonitored { return }
        deliverScroll(event)
    }

    /// 记下「手指还在不在触控板上」。触控板手指停住不动时系统不再发事件，
    /// 只靠时间戳会把这次手势误判成已经松手，于是刚滚到的位置被吸附/橡皮筋
    /// 带回上一格。phase=.ended/.cancelled 才是真松手；惯性事件也说明手已离开。
    /// 鼠标滚轮没有 phase，保持 false，沿用原来的停手超时逻辑。
    private func syncScrollGesture(_ event: NSEvent) {
        // 系统 momentum 事件：不再喂给 Wheel（我们自己算惯性），交给 deliverScroll 吞掉。
        if !event.momentumPhase.isEmpty {
            wheel.gestureActive = false
            return
        }
        let phase = event.phase
        if phase.isEmpty {
            // 鼠标滚轮没有 phase。照旧按超时判松手（见 poll 里的 gestureActive 维护）。
            wheel.gestureActive = false
        } else if phase == .ended || phase == .cancelled {
            // 真松手：冻结当前速度作为惯性初速度，开始自己算的滑行。
            wheel.releaseToCoast()
            wheel.gestureActive = false
        } else {
            wheel.gestureActive = true
        }
    }

    private func deliverScroll(_ event: NSEvent) {
        // 右键菜单只认「点外面」收起——滚动是另一条链，之前菜单会一直挂在不相干的
        // 药丸旁边。任何一次真实滚动（含系统惯性尾巴）都先把菜单收掉，再照常滚。
        // rescheduleHide:false —— 滚动自己会 markAppScroll 续隐藏计时，别在这重排。
        if actionMenu != nil { dismissActionMenu(rescheduleHide: false) }
        syncScrollGesture(event)
        // 系统的惯性尾巴由 Wheel 自己算的指数衰减接管（见 Wheel.advance）。
        // 这里整条吞掉：再喂进去会和自算惯性叠加，滑行距离翻倍、还抖。
        // 横扫切页的 momentum 也在这里被吞——正好顺带解决「一甩连翻几页」。
        if !event.momentumPhase.isEmpty { return }
        // 先看是不是「切页」手势。触控板横扫、⌥+滚轮都走这条，
        // 认出来就整条吃掉，不再交给竖向的 list 滚动。
        if handlePageScroll(event) { return }

        // 触控板的 delta 是精确像素；鼠标滚轮的单位是「行」，1 行 ≈ 16pt。
        let precise = event.hasPreciseScrollingDeltas
        let points = precise ? event.scrollingDeltaY : event.scrollingDeltaY * 16
        let delta = -points / metrics.chipPitch   // 正=往列表后面滚

        // 下拉刷新式边界：拉伸、到位提示、松手翻页统一在 consumeEdgeScroll 里处理。
        // 被它接管的事件不再喂给 app 列表；单页只回弹、不翻页。
        if consumeEdgeScroll(delta: delta, points: points, event: event) { return }

        wheel.nudge(delta, precise: precise)
        // 惯性收尾时系统会补一串 delta≈0 的事件。那不是「在滚」，不能拿去
        // 刷新计时，否则位置条被这些零位移事件一直点亮，永远淡不出去。
        if abs(points) > 1 { markAppScroll() }
    }

    /// 竖滚撞到本页末尾/开头后的「下拉刷新式续翻」。
    ///
    /// 规则（小夭要的"下拉刷新"手感）：到边界先停住，继续朝外拉 → 整盘被拉出、
    /// 边缘浮出文字提示；拉过 `pullThreshold`（约 1.7 格）提示变「松开翻页」并冻结；
    /// 这一步手势松手时就翻到相邻页。没拉到位就松手 → 弹簧回弹，不翻。
    /// 往回滚（朝列表内）→ 撤销拉伸与提示。惯性尾巴吞掉，不拉伸也不翻。
    /// 多页才翻；单页只保留橡皮筋回弹。返回 true 表示事件已被接管。
    private func consumeEdgeScroll(delta: CGFloat, points: CGFloat, event: NSEvent) -> Bool {
        // 空页（count == 0）也要能续翻：没有列表可滚，任何方向的滚动都按
        // 「在边界外拉」处理，往尾拉翻下一页、往头拉翻上一页。
        let emptyPage = wheel.count == 0

        let now = Date()
        let momentum = !event.momentumPhase.isEmpty
        let phase = event.phase
        let atTailPos = emptyPage || wheel.target >= CGFloat(wheel.count - 1) - 0.02
        let atHeadPos = emptyPage || wheel.target <= 0.02

        // 是否正在一次「拉伸」里（正在拉，或拉到位停住等松手）。
        let pulling = wheel.pullHeld || abs(wheel.rubber) > 0.001

        // 惯性尾巴：吞掉、不拉伸、不改提示——它就是上一次手势的收尾。
        if momentum {
            return pulling || (phase.isEmpty && (atTailPos || atHeadPos))
        }

        if abs(points) > 0.5 { lastEdgeInput = now }

        // 松手信号：触控板手势真的结束，或鼠标滚轮停手超时。
        let released = (phase == .ended || phase == .cancelled)
                    || (phase.isEmpty && now.timeIntervalSince(lastEdgeInput) > 0.18)

        if released && pulling {
            finishPull()
            return true
        }

        // 朝哪侧边界外拉：tail=+1、head=-1、朝内或没动=0。
        let edge: Int
        if atTailPos && delta > 0 { edge = 1 }
        else if atHeadPos && delta < 0 { edge = -1 }
        else { edge = 0 }

        if edge != 0 {
            // 还在朝外拉：按纯位移阻尼累加拉伸（手感不变），刷新提示。
            // 快慢不在这里衰减——只在「到位」判定处要求拉够时长，挡住快速甩。
            guard abs(points) > 0.5 else { return true }
            lastEdgeHadPhase = !phase.isEmpty
            wheel.stretch(by: delta)
            refreshPullHint()
            return true
        }

        // 朝列表内滚：撤销这次拉伸与提示，放手让 app 列表正常滚。
        if pulling && delta != 0 {
            wheel.releasePull()
            clearPullHint()
        }
        return false
    }

    /// 松手结算：到位就翻页（接着滚动方向，页顺序连贯），没到位交回弹簧回弹。
    /// 触控板的 .ended 与鼠标的停手兜底都走这里，保证只结算一次。
    private func finishPull() {
        let ready = wheel.pullHeld
        let dir = wheel.rubber >= 0 ? 1 : -1
        wheel.releasePull()
        clearPullHint()
        if ready, panels.panels.count > 1 {
            flip(by: dir, fromEdge: true)
        }
    }

    /// 按当前拉伸量刷新下拉提示：只有「稳稳拉到位」才出「松开翻页」四个字并冻结，
    /// 其余时候一律不显示任何文字。拉的过程中不弹字。
    ///
    /// 关键：拉过阈值还不够，必须这次拉伸已持续 `pullMinDuration`（0.35s）。
    /// 到页尾快速甩一下 rubber 也会冲过阈值，但耗时远小于门槛 → 不锁定、不提示，
    /// 松手直接回弹、不翻页。慢拉到位才允许翻。快慢只在判定层区分，手感完全不动。
    private func refreshPullHint() {
        guard panels.panels.count > 1 else { return }
        let dir = wheel.rubber >= 0 ? 1 : -1
        let nextIndex = pageIndex + dir
        // 没到位、或到头/尾那一侧没有下一页了，都不出字。
        guard abs(wheel.rubber) >= Wheel.pullThreshold,
              panels.panels.indices.contains(nextIndex) else {
            clearPullHint()
            return
        }
        // 快速甩冲到位：不入位、不锁定，交回弹簧回弹（finishPull 时 pullHeld=false → 不翻）。
        guard wheel.pullSteady() else {
            clearPullHint()
            return
        }
        wheel.holdPull()
        wheel.pullHint = L("松开翻页")
    }

    private func clearPullHint() {
        if wheel.pullHint != nil { wheel.pullHint = nil }
    }

    /// 竖向滚过 app 列表：位置条亮起，并刷新「停手计时」。
    /// 惯性事件也会走这里，所以一甩到底的整段滑动都算在滚。
    /// 切页手势在 `handlePageScroll` 里就被吞了，不会走到这里 —— 按小夭
    /// 选的方案，横滑切页时位置条保持隐藏。
    private func markAppScroll() {
        lastAppScroll = Date()
        if !wheel.barVisible { wheel.barVisible = true }
    }

    /// 面板刚摆好 / 切页 / 重摆时调用：把「上次发声的格子」对齐到当前 cur，
    /// 防止这些非滚动的位置跳变被误判成「滚过一格」而响一声。
    func resyncTick() {
        lastTickIndex = Int(wheel.cur.rounded())
    }

    /// 跨格发声：只在竖向滚 app 的帧推进里调用。cur 的整数部分变了才算跨过一格。
    /// 节流 60ms——一甩到底时 cur 一帧能跳好几格，逐个播会糊成一片噪音。
    private func tickIfCrossed() {
        let index = Int(wheel.cur.rounded())
        guard index != lastTickIndex else { return }
        let now = Date()
        guard now.timeIntervalSince(lastTickTime) > 0.06 else { return }
        lastTickIndex = index
        lastTickTime = now
        guard soundEnabled, let sound = tickSound else { return }
        sound.volume = soundVolume
        sound.stop()
        sound.play()
    }

    /// 文件落进拨盘（存进文件夹 / 收进混合页 / 新建）后的确认音。
    func playDropSound() {
        guard soundEnabled, let sound = dropSound else { return }
        sound.volume = soundVolume
        sound.stop()
        sound.play()
    }


    // MARK: 切页

    /// 这一条事件是切页还是翻 app？
    ///
    /// 判据：横向位移明显压过纵向。历史上放宽到「横向略占优（1.05 倍）、超过 1pt」，
    /// 结果纵向滚 app 时手指那点横向抖动（dx 常只有 1~3pt）也混进来累积，滚着滚着
    /// 突然翻页。收紧成：横向至少 4pt、且是纵向的 1.5 倍才算切页——明确横扫
    /// （dx 通常 20+pt）照旧灵敏，细碎漂移挡在外面。
    /// ⌥ 按住时整条当切页（鼠标滚轮没有横轴）。
    private func handlePageScroll(_ event: NSEvent) -> Bool {
        guard panels.panels.count > 1 else { return false }

        let precise = event.hasPreciseScrollingDeltas
        let option = event.modifierFlags.contains(.option)
        let axis: CGFloat
        if option {
            // ⌥ + 向上滚 = 上一页，和竖着翻 app 的方向感一致。
            axis = precise ? event.scrollingDeltaY : event.scrollingDeltaY * 16
        } else {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            guard abs(dx) > 4.0, abs(dx) > abs(dy) * 1.5 else { return false }
            axis = dx
        }

        // 横向手势结束后，系统还会补发一串「惯性」（momentum）事件：phase 为空、
        // momentumPhase 非空，dx 从 70 一路衰减到 30 左右。那不是新的滑动，
        // 是上一次的尾巴 —— 吃掉，但不再翻页，否则一甩能连翻三四页。
        //
        // 这条必须在方向判定之后：纵向滚动的惯性 dy 大、dx 小，上面就 return false
        // 交给竖向列表了，不能在这里被一并吃掉。
        if !event.momentumPhase.isEmpty { return true }

        let phase = event.phase
        if phase == .began {
            pageAccum = 0
        } else if phase == .ended || phase == .cancelled {
            // 手势结束：没攒够一页的那点位移丢掉，不留半拉状态。
            pageAccum = 0
            return true
        } else if phase.isEmpty, Date().timeIntervalSince(lastFlip) > 0.35 {
            // 鼠标滚轮没有 began/ended，靠「距上次翻页够久」判断是新的一格。
            pageAccum = 0
        }

        pageAccum += axis
        guard abs(pageAccum) >= pageStep else { return true }
        let direction = pageAccum < 0 ? 1 : -1
        pageAccum = 0
        flip(by: direction)
        return true
    }

    /// 点页点 / 手势共用：跳到指定页。空页也能停：要能看到空页提示、从那里再翻走。
    func pickPage(_ index: Int) {
        // 搜索态下页码点先退出搜索，再正常切页。
        if search.searchActive { search.exitSearchMode(rescheduleHide: false) }
        guard panels.panels.indices.contains(index), index != pageIndex else { return }
        // 切页：文件夹页回到收纳盘顶层。
        folderSubPath = ""
        folderBrowseRoot = nil
        transition(to: pageItemsFor(index, subPath: ""), index: index,
                   direction: index > pageIndex ? 1 : -1)
    }

    private func flip(by delta: Int, fromEdge: Bool = false) {
        // 搜索态下滚轮只在结果列表里滚，不触发切页（结果可能跨所有面板）。
        if search.searchActive { return }
        // 0.12s 限速：一个手势可以连翻（滑多远翻多远），但不会一帧跳三四页。
        // 原来的 0.30s + 「一个手势只许翻一页」会让滑到底也只走一页，手感发木。
        guard Date().timeIntervalSince(lastFlip) > 0.12 else { return }
        let count = panels.panels.count
        guard count > 1 else { return }

        // 循环规则分两种：
        // - 横滑切页（fromEdge=false）：首尾循环，第 0 页往左 → 最后一页，反之亦然。
        //   取模绕回，避开 Swift 负数取模得负。
        // - 竖滚续翻（fromEdge=true）：不循环。到第 0 页的头 / 最后一页的尾就停住，
        //   配合橡皮筋回弹，保住页与页的顺序、层级；越界直接返回，不翻页。
        //
        // 空页不再跳过：页点是位置指示，点/翻到空页也要停住显示空页提示，
        // 否则用户排了一页空页却永远看不到、也改不了。
        let next: Int
        if fromEdge {
            next = pageIndex + delta
            guard panels.panels.indices.contains(next) else { return }
        } else {
            next = (pageIndex + delta + count) % count
        }
        guard next != pageIndex else { return }
        lastFlip = Date()
        folderSubPath = ""
        folderBrowseRoot = nil
        transition(to: pageItemsFor(next, subPath: ""), index: next, direction: delta, fromEdge: fromEdge)
    }

    /// 记住当前所在页 + 页内选中序号，供下次展开恢复。
    /// 页用 id 存（增删/重排页后仍认得出）；序号取 `cur` 四舍五入那一颗。
    private func rememberSpot() {
        guard panels.panels.indices.contains(pageIndex) else { return }
        let defaults = UserDefaults.standard
        defaults.set(panels.panels[pageIndex].id, forKey: LastSpot.panelID)
        defaults.set(Int(wheel.cur.rounded()), forKey: LastSpot.cursor)
    }

    /// 换页：内容立刻替换，只动内容层做方向性滚入 + 提亮。
    ///
    /// 原来是「淡出 0.10s → 异步换内容 → 从另一侧滑入」。连续翻页时那段
    /// asyncAfter 会让两次翻页的回调抢着改 pageIndex，页数就乱跳；而且
    /// 每个手势只翻一页加上两段动画，滑起来发木、不跟手。
    ///
    /// 现在是同步换内容 + 一段动画：任意连续触发都只是覆盖状态，不会错位。
    /// 位移 22pt 只作用于内容层（页码点是独立一层，钉在原地），整盘不动，
    /// 避免旧版「整盘沿边弹一下」那种跳。曾试过药丸错峰显影，没有来向、
    /// 不像翻页，已撤掉。
    private func transition(to items: [RingItem], index: Int, direction: Int, fromEdge: Bool = false) {
        guard panel != nil else { return }

        // 切页后位置变了：橡皮筋/提示一律清零，避免跨页残留。
        // reset() 已经把 rubber/pullHeld 清了，这里再补掉提示文案。
        clearPullHint()

        // 滚动带子的起点必须在换数据前抓：旧页的焦点位置 + 旧页内容。
        // 焦点用带子坐标（旧页在带子里的起点是 0），这样第一帧与翻页前完全重合。
        let oldFocus = metrics.focusPosition(cur: wheel.cur, rubber: wheel.rubber,
                                             count: page.items.count)
        let oldItems = page.items

        pageIndex = index
        pageItems = items
        page.items = items
        page.index = index
        page.total = panels.panels.count
        syncPageKind(index)
        // 横滑切页：只把位置夹进新一页范围、不归零，避免整列药丸瞬间跳一下。
        // 竖滚到边界续滚翻页：让所有页连成一条有序长带子，落点接着滚动方向。
        //   往下翻（在本页尾）→ 落新页第一个，继续朝下顺序往下；
        //   往上翻（在本页头）→ 落新页最后一个，继续朝上顺序往回。
        wheel.reset(count: items.count)
        if fromEdge {
            wheel.seed(direction > 0 ? 0 : CGFloat(max(items.count - 1, 0)))
        }
        resyncTick()
        rememberSpot()
        Debug.log("flip -> \(index) items=\(items.count) first=\(items.first?.name ?? "-")")

        // 真正的连续滚动：把「翻过的页」拼成一条带子，焦点从旧页那一格
        // 连续走到新页那一格。药丸位置只由焦点算，焦点走多远药丸就滚多远，
        // 视觉上是一整条带子沿弧铺过去，没有「换内容」的瞬间。
        //
        // 方向：往下翻（direction>0，新页在旧页之后）焦点增大，内容往上滚，
        // 新页从下方进来；往上翻带子反过来（新页在前），焦点减小，内容往下滚。
        let animated = dialAppearance.motionStyle != .off
        var snap = Transaction()
        snap.disablesAnimations = true
        if animated, !oldItems.isEmpty, !items.isEmpty {
            // 连翻：上一趟还在滚时，焦点已经走到带子中间。把它换算成
            // 「当前页内的焦点」，作为新带子的起点，滚动就接着走不回退。
            let startFocus: CGFloat
            if page.stripItems != nil, stripProgress < 1 {
                startFocus = page.stripFocus - stripPrevOffset
            } else {
                startFocus = oldFocus
            }

            let newFocus = metrics.focusPosition(cur: wheel.cur, rubber: 0,
                                                 count: items.count)
            // 零重叠：两页之间插一段空档。空档要够长——焦点从这里经过时，
            // 旧页最靠边的药丸已经滚出可见弧，新页最靠边的还没露头。
            // 空档长度取一屏可见格数的两倍有余（reach≈6，取 13）。
            let gap = 13
            let blank = Array(repeating: oldItems[0], count: gap)
            if direction > 0 {
                // 往下翻：旧页在前、空档、新页在后。焦点增大，内容往上滚。
                // 里程碑 A = 旧页最后一颗滚出上缘；B = 新页第一颗从下缘露头。
                page.stripItems = oldItems + blank + items
                page.stripGapRange = oldItems.count...(oldItems.count + gap - 1)
                stripCurrentOffset = CGFloat(oldItems.count + gap)
                stripFrom = startFocus
                stripFocusA = CGFloat(oldItems.count) - 1 + 6
                stripFocusB = stripCurrentOffset - 6
                stripTo = stripCurrentOffset + newFocus
                page.stripSelected = Int(stripCurrentOffset) + Int(wheel.cur.rounded())
            } else {
                // 往上翻：新页在前、空档、旧页在后。焦点减小，内容往下滚。
                page.stripItems = items + blank + oldItems
                page.stripGapRange = items.count...(items.count + gap - 1)
                // 当前页（目标页）排在带子最前面，它的起点是 0。
                stripCurrentOffset = 0
                stripFrom = CGFloat(items.count + gap) + startFocus
                stripFocusA = CGFloat(items.count + gap) - 6
                stripFocusB = CGFloat(items.count) - 1 + 6
                stripTo = newFocus
                page.stripSelected = Int(wheel.cur.rounded())
            }
            page.stripFocus = stripFrom
            stripProgress = 0
            stripPrevOffset = stripCurrentOffset
            // 页码点、提示照常同步切换；只有药丸层走带子。
            withTransaction(snap) {
                page.opacity = 1
                page.shift = 0
            }
        } else {
            // 动效关闭（或空页）：退回同步换内容，不留半路带子。
            withTransaction(snap) {
                page.stripItems = nil
                page.stripGapRange = nil
                page.stripFocus = 0
                page.opacity = 1
                page.shift = 0
            }
            stripProgress = 1
        }
    }

    private func pageItemsFor(_ index: Int) -> [RingItem] {
        pageItemsFor(index, subPath: folderSubPath)
    }

    /// subPath 显式传入：切页时传 "" 从根开始，进入子目录时传对应路径。
    private func pageItemsFor(_ index: Int, subPath: String) -> [RingItem] {
        guard panels.panels.indices.contains(index) else { return [] }
        let panel = panels.panels[index]
        // 混合页和文件夹页一样能「点文件夹钻进去」——之前只有文件夹页认 folderBrowseRoot，
        // 混合页点文件夹看似没反应（列表还是顶层），小夭说的「打不开」就是这个。
        if panel.isFilePage || panel.isFolder {
            // 顶层第一颗统一放搜索入口：一次搜全部 app + 收藏文件。
            // 虚拟项，不拖走、不改名、不当作文件启动。
            guard let root = folderBrowseRoot else {
                if panel.isFilePage {
                    // 混合页顶层：文件夹在上、两颗入口在中、文件在下。
                    return [RingItem.searchEntry] + catalog.folderTopItems(
                        paths: panel.effectivePaths, browsing: false,
                        filePaths: panel.filePaths ?? [])
                }
                // 收纳盘顶层：列各根文件夹 + 两颗入口。
                return [RingItem.searchEntry] + catalog.folderTopItems(
                    paths: panel.effectivePaths, browsing: false)
            }
            // 已进入某根文件夹：列它的直接子项。
            var items = catalog.folderItems(root: root, subPath: subPath)
            // 在该文件夹的根（没有 goUp）时补一颗「返回」，否则只能滚出去回头。
            if subPath.isEmpty {
                items.insert(RingItem(id: "__folder_back_to_top__",
                                      name: panel.isFilePage ? L("返回收藏页") : L("返回文件夹列表"),
                                      url: URL(fileURLWithPath: root), hue: 0.6,
                                      icon: nil, kind: .goUp), at: 0)
            }
            // 子目录不放搜索：只有文件页顶层有入口，钻进文件夹后靠「返回」回到顶层再搜。
            return items
        }
        // app 页（最近 / 常用 / 自定义）第一颗统一放搜索入口。
        // 最近页在 catalog.items 里已带一颗，别重复；常用页和自定义页这里补。
        // 设置面板预览仍直接读 catalog.items，不受影响。
        var items = catalog.items(for: panel,
                                  recentIDs: recents.orderedIDs,
                                  frequentIDs: recents.frequentIDs)
        if items.first?.kind != .search {
            items.insert(RingItem.searchEntry, at: 0)
        }
        return items
    }

    /// 把当前页的类型标记（自动/常用/文件夹）同步给视图，供空提示 / 返回药丸用。
    private func syncPageKind(_ index: Int) {
        let p = panels.panels.indices.contains(index) ? panels.panels[index] : nil
        page.isRecent = p?.isRecent ?? false
        page.isFrequent = p?.isFrequent ?? false
        page.isFolder = p?.isFolder ?? false
        page.isFilePage = p?.isFilePage ?? false
        let browsable = page.isFolder || page.isFilePage
        page.folderSubPath = browsable ? folderSubPath : ""
        page.folderAtTop = browsable && folderBrowseRoot == nil
    }

    /// 设置面板里改完页内容后回调：正在展示的那一页如果对不上了就重摆。
    /// 注意：选择器 / 新建窗口是独立的，操作期间拨盘常常已经收起（panel == nil）。
    /// 这时数据也必须同步进 pageItems/page，否则要等下次 show 才读得到——
    /// 表现就是「加了文件夹要关一下面板再开才显示」。所以这里不再因 panel 为 nil 提前返回。
    func refreshPage() {
        pageIndex = min(pageIndex, max(panels.panels.count - 1, 0))
        page.total = panels.panels.count
        syncPageKind(pageIndex)
        let items = pageItemsFor(pageIndex)
        guard items.map({ $0.id }) != pageItems.map({ $0.id }) else { return }
        pageItems = items
        wheel.reset(count: items.count)
        // 混合页顶层不再有常驻「添加文件」药丸（直接拖进来添加），照旧从第一个看起。
        wheel.seed(0)
        resyncTick()
        page.items = items
        page.index = pageIndex
    }

    /// 面板开着的这段时间常驻的帧推进：每帧把 `wheel.cur` 朝 target 推进一次。
    ///
    /// 关键改动：驱动源从 Timer 换成 CADisplayLink。
    /// - Timer 的触发相位跟屏幕 vsync 完全无关，还带 tolerance（系统为省电会挪动触发点），
    ///   于是「状态更新」和「屏幕提交」两套时钟各走各的：某个 vsync 前赶上了立即显示、
    ///   差一点就拖到下一帧，连起来就是一顿一顿、忽快忽慢。
    /// - CADisplayLink 的回调精确落在每个 vsync 上，且带硬件时间戳 `timestamp`。
    ///   状态更新与屏幕提交同一拍，这是 Apple 原生滚动跟手的根本原因。
    /// dt 直接用相邻两帧的 timestamp 差值——它本身就是真实的 vsync 间隔，
    /// 比 `Date()` 墙钟更稳（不受系统时钟校准、定时器容差影响），丢帧时也会自动变大，
    /// 由 Wheel.advance 按 dt 归一化补上步长。
    private func startFrameTimer() {
        guard displayLink == nil else { return }
        var lastTS: CFTimeInterval? = nil
        frameProxy.onTick = { [weak self] link in
            guard let self else { return }
            let ts = link.timestamp
            // 首帧没有参照，用 60Hz 基准；之后取真实 vsync 间隔，极小值兜底防 0/负。
            let dt = lastTS.map { max(ts - $0, 0.0005) } ?? (1.0 / 60.0)
            lastTS = ts
            self.wheel.coastIfMouseIdle()
            self.wheel.advance(dt: dt)
            self.tickIfCrossed()
            // 翻页滚动：焦点沿带子推进。值由帧循环算，连翻时能读到当前进度，
            // 新翻页从这儿接着走；到终点清掉带子，正式页的焦点正好对上。
            if self.stripProgress < 1 {
                self.stripProgress = min(1, self.stripProgress + CGFloat(dt / self.stripDuration))
                let t = self.stripProgress
                // 三段推进：旧页退场 → 空档（弧上没药丸）→ 新页进场。
                // 每段各自 easeInOutSine，段内匀速，药丸一颗颗匀着铺过去；
                // 空档只占 2%，旧页退干净才轮到新页露头，绝不两页并排。
                // 连翻时 t 从当前值续走，不会把已退场的旧页拽回来。
                let ease: (CGFloat) -> CGFloat = { 0.5 - 0.5 * cos(CGFloat.pi * $0) }
                let focus: CGFloat
                if t < self.stripMarkA {
                    let u = t / self.stripMarkA
                    focus = self.stripFrom + (self.stripFocusA - self.stripFrom) * ease(u)
                } else if t < self.stripMarkB {
                    // 空档段用线性匀速掠过，不再 ease：ease 两头慢会让这一小段
                    // 又拖出停顿感，线性才像一口气滚过去。
                    let u = (t - self.stripMarkA) / (self.stripMarkB - self.stripMarkA)
                    focus = self.stripFocusA + (self.stripFocusB - self.stripFocusA) * u
                } else {
                    let u = (t - self.stripMarkB) / (1 - self.stripMarkB)
                    focus = self.stripFocusB + (self.stripTo - self.stripFocusB) * ease(u)
                }
                self.page.stripFocus = focus
                if t >= 1 {
                    self.page.stripItems = nil
                    self.page.stripGapRange = nil
                }
            }
            // 停手 0.8 秒后把位置条淡出（淡出动画由视图层的 .animation 负责）。
            // 挂在帧回调上而不是另起 Timer：面板收起时一起停，不留后台计时器。
            if self.wheel.barVisible, !self.barPinned,
               Date().timeIntervalSince(self.lastAppScroll) > 0.8 {
                self.wheel.barVisible = false
            }
            // 鼠标滚轮没有 phase，到位冻结后不会再来 .ended 事件；停手超时兜底结算。
            // 触控板手指停住还没抬时 lastEdgeHadPhase=true，绝不能在这里翻页。
            if self.wheel.pullHeld, !self.lastEdgeHadPhase,
               Date().timeIntervalSince(self.lastEdgeInput) > 0.18 {
                self.finishPull()
            }
        }
        // macOS 上不能 [CADisplayLink initWithTarget:selector:]（API_UNAVAILABLE），
        // 必须从 NSScreen 取。主屏即拨盘所在屏幕。
        guard let screen = NSScreen.main else { return }
        let link = screen.displayLink(target: frameProxy,
                                      selector: #selector(FrameTickProxy.tick(_:)))
        // 帧率钉死在 120（best-effort：60Hz 屏会自然回落到 60）。
        // 不设成 30~120 的动态区间——那会让系统按其他动画源动态调帧率，
        // 帧间隔一浮动，「跟手」又变成忽快忽慢。恒定节奏是顺滑的前提。
        if #available(macOS 14.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopFrameTimer() {
        displayLink?.invalidate()
        displayLink = nil
        frameProxy.onTick = nil
    }

    private func removeScrollMonitor() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        if let globalScrollMonitor {
            NSEvent.removeMonitor(globalScrollMonitor)
            self.globalScrollMonitor = nil
        }
        lastMonitored = nil
    }

    // MARK: 按住空格预览

    /// 装系统级空格监听。accessory app 平时拿不到键盘焦点，只能靠 CGEventTap。
    /// 用 `.defaultTap`（和搜索那条一致）：Catalina 起 listenOnly 归「输入监控」管，
    /// defaultTap 归「辅助功能」管；本 app 只授予了后者，用 listenOnly 会 tapCreate
    /// 静默失败、按空格毫无反应。defaultTap 只是「具备修改能力」，回调原样放回事件，
    /// 所以既不吞空格、也不影响别处打字，与搜索 tap 各走各的、不冲突。
    private func installPreviewKeys() {
        guard previewKeyTap == nil else { return }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
                              | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: Self.previewKeyCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // 没辅助功能权限就静默不预览——搜索那条 tap 会负责弹提示，这里别重复打扰。
            return
        }
        previewKeyTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        previewKeyTapSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removePreviewKeys() {
        if let tap = previewKeyTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            previewKeyTap = nil
        }
        if let source = previewKeyTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            previewKeyTapSource = nil
        }
    }

    private static let previewKeyCallback: CGEventTapCallBack = { _, type, event, refcon in
        // 原样放回事件：defaultTap 有能力吞/改事件，但我们只观察，
        // 绝不拦截，否则会破坏全系统的空格输入。
        guard let refcon else { return Unmanaged.passRetained(event) }
        let controller = Unmanaged<RingController>.fromOpaque(refcon).takeUnretainedValue()
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let down = type == .keyDown
        // CGEventTap 回调不在主线程；SwiftUI 状态必须回主线程改。
        DispatchQueue.main.async {
            controller.handlePreviewKey(down: down, key: key, flags: flags, isRepeat: isRepeat)
        }
        return Unmanaged.passRetained(event)
    }

    /// 四重门槛：无修饰键空格 + 面板在屏 + 指针落在盘上 + 不在搜索态。
    /// 焦点项还得是可预览的文件 / 文件夹。任一不满足都不弹——
    /// 用户在别的 App 打字按空格时，不该被拨盘的预览打断。
    private func handlePreviewKey(down: Bool, key: Int64, flags: UInt64, isRepeat: Bool) {
        guard FilePreview.isPreviewKey(keyCode: key, modifiers: flags, isRepeat: isRepeat) else { return }
        guard !down || filePreview.isShowing == false else { return }  // 重复的 keyDown 不重开
        guard let panel, panel.isVisible else {
            if !down { filePreview.hide() }
            return
        }
        // 指针不在盘上 = 用户在别的窗口打字，放行。
        guard panel.frame.contains(NSEvent.mouseLocation) else {
            if !down { filePreview.hide() }
            return
        }
        guard !search.searchActive else { return }
        if down {
            guard let item = previewItemAtFocus() else { return }
            filePreview.show(item)
        } else {
            filePreview.hide()
        }
    }

    /// 当前弧顶焦点对应的项。用 wheel.cur 四舍五入，跟启动 / 拖出用的同一套索引。
    private func previewItemAtFocus() -> RingItem? {
        let idx = Int(wheel.cur.rounded())
        guard page.items.indices.contains(idx) else { return nil }
        let item = page.items[idx]
        return FilePreview.isPreviewable(item) ? item : nil
    }

    // MARK: 启动应用

    func launch(_ item: RingItem) {
        // 从搜索结果启动：先把搜索态收干净（键盘捕获 / 鼠标 tap / 恢复盘面），
        // 再走下面的 hide()。hide() 里虽也调 exitSearchMode，但显式放这里
        // 保证「搜索结束 = 不再输入」这件事不依赖 hide 的内部顺序。
        if search.searchActive { search.exitSearchMode(rescheduleHide: false) }
        switch item.kind {
        case .app:
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: item.url, configuration: config, completionHandler: nil)
            hide()
        case .file:
            // 文件：交给系统默认程序打开（跟双击访达里的文件一致）。
            NSWorkspace.shared.open(item.url)
            hide()
        case .folder:
            // 文件夹：顶层时进入这个根文件夹；内部时进入子目录。
            enterFolder(item)
        case .goUp:
            folderGoUp()
        case .addFolder:
            addFolderViaPicker()
        case .newFolder:
            createFolder(item)
        case .addFile:
            // 落点药丸（拖文件进来时临时摆的那颗）不响应点击，免得误弹选择器。
            if item.id == Self.fileDropChipID { break }
            addFilesViaPicker()
        case .newFile:
            createFile(item)
        case .appPage:
            // 只是拖 app 时的落点，不响应点击启动；真要加 app 由 dropFiles 处理。
            break
        case .search:
            // 最近使用页的搜索入口：进拨盘内全局搜索。
            search.enterSearchMode()
        }
    }

    /// 双击药丸：先取消排队中的单击启动，再按落点命中的药丸弹改名窗口。
    /// app / 文件 / 文件夹统一走 customNames（拨盘显示名），不碰磁盘；

    /// 通用「换一屏内容」：收起面板时只做一次浅提亮，交代内容换过了。
    /// `anchorSlot` 是被点药丸原来在弧上相对弧顶的槽位（负=在弧顶上方）。
    /// 传了就把新列表的第一颗钉在同一槽位——子目录从用户点的地方原地展开，
    /// 不传则照旧从弧顶开始。
    private func showFolderItems(_ items: [RingItem], anchorSlot: CGFloat? = nil) {
        // 换内容前先收掉可能未滚完的带子，否则会闪一下上一页的药丸。
        page.stripItems = nil
        page.stripGapRange = nil
        stripProgress = 1
        pageItems = items
        page.items = items
        syncPageKind(pageIndex)
        wheel.reset(count: items.count)
        wheel.seed(anchorSlot.map { -$0 } ?? 0)
        resyncTick()
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) { page.opacity = 0.82 }
        withAnimation(.easeOut(duration: 0.14)) { page.opacity = 1 }
        cancelHide()
        scheduleHide()
    }

    /// 点开文件夹：顶层时设它为当前根；内部时按绝对路径算相对子目录。
    private func enterFolder(_ item: RingItem) {
        guard panels.panels.indices.contains(pageIndex) else { return }
        // 先记下被点药丸在弧上相对弧顶的槽位（负=弧顶上方）。
        // 子目录要从这个位置原地展开，而不是被 seed(0) 拉回弧顶中间。
        let last = CGFloat(pageItems.count - 1)
        let focus: CGFloat
        if last > metrics.edgePad * 2 {
            focus = min(max(wheel.cur, metrics.edgePad), last - metrics.edgePad) + wheel.rubber
        } else {
            focus = wheel.cur + wheel.rubber
        }
        let tapIndex = pageItems.firstIndex { $0.id == item.id }.map { CGFloat($0) } ?? wheel.cur
        let anchorSlot = tapIndex - focus

        let itemPath = item.url.standardizedFileURL.path
        if folderBrowseRoot == nil {
            // 从收纳盘顶层进入某个根文件夹。
            folderBrowseRoot = itemPath
            folderSubPath = ""
        } else if let root = folderBrowseRoot {
            // 内部子文件夹：从绝对路径剥掉根前缀得到相对路径。
            let rel = (itemPath.hasPrefix(root + "/"))
                ? String(itemPath.dropFirst(root.count + 1)) : ""
            folderSubPath = rel
        }
        showFolderItems(pageItemsFor(pageIndex, subPath: folderSubPath), anchorSlot: anchorSlot)
    }

    /// 「返回上级」：子目录退一层；到了文件夹根就回收纳盘顶层。
    func folderGoUp() {
        guard page.isFolder || page.isFilePage else { return }
        if !folderSubPath.isEmpty {
            let parts = folderSubPath.split(separator: "/", omittingEmptySubsequences: true)
            folderSubPath = parts.count <= 1 ? "" : parts.dropLast().joined(separator: "/")
        } else {
            // 已在文件夹根：退回收纳盘，列所有文件夹。
            folderBrowseRoot = nil
        }
        showFolderItems(pageItemsFor(pageIndex, subPath: folderSubPath))
    }

    /// 收纳盘顶层点「添加文件夹」：弹 NSOpenPanel 选目录，加入当前文件夹页。
    private func addFolderViaPicker() {
        guard panels.panels.indices.contains(pageIndex) else { return }
        let panelID = panels.panels[pageIndex].id
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = L("加入文件夹")
        open.title = L("选择要加入的文件夹")
        // 必须是独立窗口，不能用 beginSheetModal 挂在拨盘上：
        // 拨盘是「指针离开就收起」的临时面板，用户跑去选择器里点选时它照常收起，
        // 挂在它上面的 sheet 会跟着宿主一起消失，文件夹就永远选不完。
        // 拨盘收不收无所谓，这个选择器窗口得一直留着直到用户选完。
        open.runModal()
        guard !open.urls.isEmpty,
              let current = panels.panels.first(where: { $0.id == panelID }) else { return }
        // 跟「添加文件」一样：真移动进这一页的专属目录，药丸指向新位置。
        collectFolders(open.urls, into: current)
    }

    /// 文件夹页点「新建文件夹」：弹独立命名窗口，在 item.url 指向的目录里
    /// 真的 mkdir。顶层时建在主目录并收进这一页；目录内时建出一颗子文件夹。
    /// 独立窗口（不是 sheet）跟拨盘解耦，拨盘收起也不影响取名。
    private func createFolder(_ item: RingItem) {
        let atTop = folderBrowseRoot == nil
        // 顶层新建 = 往中转站里放一颗文件夹药丸，落点固定在这一页的专属目录，
        // 跟「新建文件」一模一样；钻进某个文件夹内部时仍建在那个真实目录里。
        let parent: URL
        if atTop, panels.panels.indices.contains(pageIndex) {
            parent = sidleShelfDirectory(for: panels.panels[pageIndex].id)
        } else {
            parent = item.url
        }

        let alert = NSAlert()
        alert.messageText = L("新建文件夹")
        alert.informativeText = atTop ? L("建立在这个收纳盘的专属目录里（~/Sidle 收藏）") : String(format: L("建立在 %@"), parent.lastPathComponent)
        alert.addButton(withTitle: L("创建"))
        alert.addButton(withTitle: L("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = L("未命名文件夹")
        field.placeholderString = L("文件夹名称")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // 文件名不许带斜杠；空名退回默认值。
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let base = raw.isEmpty ? L("未命名文件夹") : raw
        // 同名加序号，绝不覆盖已有内容。
        var target = parent.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
            suffix += 1
        }
        do {
            try FileManager.default.createDirectory(at: target,
                                                    withIntermediateDirectories: true,
                                                    attributes: nil)
        } catch {
            let fail = NSAlert()
            fail.messageText = L("新建失败")
            fail.informativeText = error.localizedDescription
            fail.runModal()
            return
        }
        if atTop, panels.panels.indices.contains(pageIndex) {
            let id = panels.panels[pageIndex].id
            _ = panels.addFolder(to: id, path: target.path)
        }
        refreshPage()
    }

    /// 混合页点「添加文件」：弹独立选择器选文件，真移动到专属目录再收成药丸。
    private func addFilesViaPicker() {
        guard panels.panels.indices.contains(pageIndex) else { return }
        let current = panels.panels[pageIndex]
        let open = NSOpenPanel()
        // 文件和文件夹处理方式一模一样：都能选、都真移动进这页的专属目录。
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = L("加入")
        open.title = L("选择要加入的文件或文件夹")
        open.runModal()
        let picked = open.urls
        guard !picked.isEmpty else { return }
        let folders = picked.filter { urlIsDirectory($0) }
        let files = picked.filter { !urlIsDirectory($0) }
        if !folders.isEmpty { collectFolders(folders, into: current) }
        if !files.isEmpty { collectFiles(files, into: current) }
        playDropSound()
    }

    /// 混合页点「新建文件」：弹独立命名窗口，在专属目录建空文件并收成药丸。
    /// 没写扩展名自动补 .txt；同名加序号，不覆盖。
    private func createFile(_ item: RingItem) {
        guard panels.panels.indices.contains(pageIndex) else { return }
        let panelID = panels.panels[pageIndex].id
        _ = item // 入口项只用来分派，落点固定在这一页的专属目录

        let alert = NSAlert()
        alert.messageText = L("新建文件")
        alert.informativeText = L("建立在这个收纳盘的专属目录里（~/Sidle 收藏）")
        alert.addButton(withTitle: L("创建"))
        alert.addButton(withTitle: L("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = L("未命名")
        field.placeholderString = L("文件名称")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard panels.createEmptyFile(in: panelID, named: field.stringValue) != nil else { return }
        refreshPage()
    }

    /// 搜索键盘钩子装不上（缺辅助功能权限）时，从药丸上的按钮跳到系统设置。
    /// x-apple.systempreferences 是稳定的私有 scheme，macOS 14/26 都能直达隐私面板；
    /// 跳不过去也不影响拨盘本身，只是停在原地。
    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 把轮播状态喂给 RingView。
private struct RingRoot: View {
    @ObservedObject var wheel: Wheel
    @ObservedObject var page: PageState
    /// 观察 catalog 的自定义名：设置面板里改完名，拨盘视图立刻用新名重绘。
    @ObservedObject var catalog: AppCatalog
    /// 观察玻璃背景开关：设置面板里关掉，拨盘立刻变透明。
    @ObservedObject var dialAppearance: DialAppearance
    /// 观察拖动换边状态：拖动时整盘内容换成单个页面提示药丸。
    @ObservedObject var drag: DragState
    /// 按住空格预览：只有按下 / 松开时重建一次，不进滚动每帧路径。
    @ObservedObject var filePreview: FilePreviewState
    let metrics: RingMetrics
    let layout: BandLayout
    let onLaunch: (RingItem) -> Void
    let onPickPage: (Int) -> Void
    let onOpenSettings: () -> Void
    let onAddFiles: () -> Void
    /// 搜索键盘钩子状态：装不上辅助功能权限时置位，药丸改显提示 + 跳转按钮。
    /// 用 @ObservedObject 而非构造时读一次 Bool——keyboardBlocked 是进入搜索后才变化的。
    @ObservedObject var search: SearchCoordinator
    /// 搜索药丸里的真输入框，由控制器持有同一实例。
    let searchField: NSTextField
    /// 键盘钩子装不上时，药丸上的按钮跳系统设置开辅助功能权限。
    let onOpenAccessibility: () -> Void

    var body: some View {
        RingView(dialAppearance: dialAppearance,
                 drag: drag,
                 filePreview: filePreview,
                 items: page.items,
                 customNames: catalog.customNames,
                 metrics: metrics,
                 layout: layout,
                 cur: wheel.cur,
                 rubber: wheel.rubber,
                                 pullHint: wheel.pullHint,
                                 barVisible: wheel.barVisible,
                 contentOpacity: page.opacity,
                 shift: page.shift,
                 stripItems: page.stripItems,
                 stripFocus: page.stripFocus,
                 stripSelected: page.stripSelected,
                 stripGapRange: page.stripGapRange,
                 pageIndex: page.index,
                 pageCount: page.total,
                 onLaunch: onLaunch,
                 onPickPage: onPickPage,
                 isRecentPage: page.isRecent,
                 isFrequentPage: page.isFrequent,
                 isFolderPage: page.isFolder,
                 isFilePage: page.isFilePage,
                 folderAtTop: page.folderAtTop,
                 dropTargetIndex: page.dropTargetIndex,
                 dropHovering: page.dropHovering,
                 searchActive: page.searchActive,
                 searchHint: page.searchHint,
                 searchKeyboardBlocked: search.keyboardBlocked,
                 searchField: searchField,
                 onOpenSettings: onOpenSettings,
                 onAddFiles: onAddFiles,
                 onOpenAccessibility: onOpenAccessibility)
    }
}
