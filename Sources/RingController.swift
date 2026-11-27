import AppKit
import SwiftUI
import QuartzCore

/// 搜索输入框的代理：本地 keyDown 监视器拿不到输入法候选上屏后的字，
/// 必须让一个真正的 NSTextField 当 first responder 走完整的 IME 流程，
/// 再把上屏后的文本回传给控制器做过滤。
private final class SearchInputDelegate: NSObject, NSTextFieldDelegate {
    var onTextChanged: ((String) -> Void)?
    func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        onTextChanged?(field.stringValue)
    }
}

/// 承载拨盘的窗口：无边框、半透明、点它不激活 App。
final class RingPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 文件夹页右键菜单的窗口。必须继承 NativeGlassPanel —— 普通 NSPanel 拿不到
/// active appearance，SwiftUI 的 .glassEffect 会降级成一块厚白磨砂。
private final class FolderMenuPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 拖 .app 进来后的选页窗口。必须继承 NativeGlassPanel，理由同 FolderMenuPanel。
private final class AppPickerPanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - 靠边把手（Atd 风格：固定大 canvas + 可动画玻璃 Shape + 双轴弹簧）
//
// 借鉴开源 Atd 的 Mini Panel：窗口是一块固定尺寸的透明 canvas，永远不 resize；
// 收起的细胶囊和展开的页码牌是**同一枚 Shape 在两端插值**，全程同一块玻璃，
// 不做「把手淡出 / 面板页码牌淡入」的接力 —— 那正是旧版跳帧、变方的根源。
// 形变走 SwiftUI value animation（渲染树内插值，不触发布局 / 窗口 resize），
// 厚度和长度各跑一条独立 spring，于是有 Dynamic Island 那种跟手回弹。

/// 把手形变传播的几何值：x/y/width/height/corner 打包成一个向量，
/// Shape 的 animatableData 直接读写它，玻璃与圆点内容共用同一条插值时间线。
private struct HandleRect: VectorArithmetic {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var width: CGFloat = 0
    var height: CGFloat = 0
    var corner: CGFloat = 0

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    static var zero: HandleRect { HandleRect() }

    static func + (a: HandleRect, b: HandleRect) -> HandleRect {
        HandleRect(x: a.x + b.x, y: a.y + b.y, width: a.width + b.width,
                   height: a.height + b.height, corner: a.corner + b.corner)
    }
    static func - (a: HandleRect, b: HandleRect) -> HandleRect {
        HandleRect(x: a.x - b.x, y: a.y - b.y, width: a.width - b.width,
                   height: a.height - b.height, corner: a.corner - b.corner)
    }
    static func += (a: inout HandleRect, b: HandleRect) { a = a + b }
    static func -= (a: inout HandleRect, b: HandleRect) { a = a - b }
    var magnitudeSquared: Double {
        Double(x * x + y * y + width * width + height * height + corner * corner)
    }
    mutating func scale(by rhs: Double) {
        let s = CGFloat(rhs)
        x *= s; y *= s; width *= s; height *= s; corner *= s
    }
}

/// 一条 spring = SwiftUI 的 duration + bounce（Atd 的编码方式）。
private struct HandleSpring: Hashable {
    var duration: Double
    var bounce: Double
    var spring: Spring { Spring(duration: duration, bounce: bounce) }
}

/// 一次形变的双轴参数：thickness 走垂直屏幕边方向、length 走沿边方向，
/// 各自带 delay（收起时厚度晚 50ms、长度晚 20ms，制造先后错落）。
private struct HandleShapeMotion: Hashable {
    var thickness: HandleSpring
    var length: HandleSpring
    var thicknessDelay: Double = 0
    var lengthDelay: Double = 0
    var vertical = true

    /// 贴左右：x/width/corner 归 thickness，y/height 归 length；
    /// 贴上下：x/width 归 length，y/height/corner 归 thickness。
    func shares(across: Double, along: Double) -> HandleRect {
        if vertical {
            return HandleRect(x: across, y: along, width: across,
                              height: along, corner: across)
        } else {
            return HandleRect(x: along, y: across, width: along,
                              height: across, corner: across)
        }
    }
    func extent(of r: HandleRect) -> (across: Double, along: Double) {
        vertical
            ? (max(abs(r.x), abs(r.width)), max(abs(r.y), abs(r.height)))
            : (max(abs(r.y), abs(r.height)), max(abs(r.x), abs(r.width)))
    }
}

/// 把 HandleRect 的变化拆成两条独立 spring 的 CustomAnimation（Atd MiniPanelAxisAnimation 同款）。
/// 一个向量一条动画，玻璃、裁切和圆点全部跟着同一组轴进度逐帧走，不会各跑各的。
private struct HandleAxisAnimation: CustomAnimation, Hashable {
    static let restTolerance = 0.25

    let motion: HandleShapeMotion

    func animate<V: VectorArithmetic>(
        value: V, time: TimeInterval, context: inout AnimationContext<V>
    ) -> V? {
        guard let r = value as? HandleRect else {
            let p = Self.progress(motion.length.spring, after: motion.lengthDelay, at: time)
            return p >= 1 ? nil : value.scaled(by: p)
        }
        let across = Self.progress(motion.thickness.spring, after: motion.thicknessDelay, at: time)
        let along = Self.progress(motion.length.spring, after: motion.lengthDelay, at: time)
        let e = motion.extent(of: r)
        guard !Self.rests(motion, across: e.across, along: e.along, at: time) else { return nil }
        let s = motion.shares(across: across, along: along)
        let moved = HandleRect(x: r.x * s.x, y: r.y * s.y, width: r.width * s.width,
                               height: r.height * s.height, corner: r.corner * s.corner)
        return moved as? V
    }

    private static func progress(_ s: Spring, after delay: Double, at time: Double) -> Double {
        time <= delay ? 0 : s.value(target: 1.0, time: time - delay)
    }
    private static func rests(
        _ m: HandleShapeMotion, across: Double, along: Double, at time: Double
    ) -> Bool {
        rest(m.thickness.spring, after: m.thicknessDelay, change: across, at: time)
            && rest(m.length.spring, after: m.lengthDelay, change: along, at: time)
    }
    private static func rest(_ s: Spring, after delay: Double, change: Double, at time: Double) -> Bool {
        guard change > restTolerance, time > delay else { return change <= restTolerance }
        let t = time - delay
        let left = 1.0 - s.value(target: 1.0, time: t)
        let speed = s.velocity(target: 1.0, time: t) / (2 * .pi / s.duration)
        return (left * left + speed * speed).squareRoot() * change <= restTolerance
    }
}

/// 把手窗口 = 一块固定尺寸的透明 canvas。窗口 frame 一次设定后不再随形变改变。
/// 点击穿透学 Atd：不设 ignoresMouseEvents，透明像素的点击交给下层窗口；
/// 只有落在当前可见胶囊 / 页码牌矩形内的点击才由 onPress 处理。
private final class EdgeHandlePanel: NativeGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// 返回点击是否落在可见玻璃上；nil/false 的事件原样下传。
    var hitTestShape: ((NSPoint) -> Bool)?
    var onPress: ((NSPoint) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            // event.locationInWindow 已是窗口内容坐标（左下原点），SwiftUI Shape 是左上原点；
            // 命中判定统一转成像 SwiftUI 那样的左上原点坐标。
            let win = event.locationInWindow
            let local = NSPoint(x: win.x, y: contentLayoutRect.height - win.y)
            guard hitTestShape?(local) == true else {
                super.sendEvent(event)   // 透明区：穿到下层（面板 / 桌面）
                return
            }
            onPress?(local)
        default:
            super.sendEvent(event)
        }
    }
}

/// 把手 ↔ 页码牌共用的形变状态（值层）。`shape` 是可动画的几何，
/// `expanded` 只控制圆点内容淡入淡出，跟 shape 走同一条动画事务。
private final class HandleMorphState: ObservableObject {
    @Published var shape = HandleRect()
    @Published var expanded = false
    @Published var vertical = true
    @Published var pageCount = 1
    @Published var pageIndex = 0
    /// 当前要用的双轴动画（每次形变前由控制器写入）。
    var motion = HandleShapeMotion(
        thickness: HandleSpring(duration: 0.34, bounce: 0.36),
        length: HandleSpring(duration: 0.42, bounce: 0.32))
}

/// 玻璃胶囊本体。Shape 的 animatableData 就是 HandleRect，
/// `.glassEffect(in:)` 会逐帧拿插值后的 path 重算材质 —— 形变全程不 resize 窗口。
private struct HandleGlassShape: Shape {
    var value: HandleRect
    var animatableData: HandleRect {
        get { value }
        set { value = newValue }
    }
    func path(in bounds: CGRect) -> Path {
        guard value.width > 0, value.height > 0 else { return Path() }
        let radius = max(0, min(value.corner, min(value.width, value.height) / 2))
        return Path(roundedRect: value.rect, cornerRadius: radius, style: .continuous)
    }
}

/// 关键：把 Shape 包进一个 Animatable 的 ViewModifier，让 handleRect 的向量在
/// 这里被 SwiftUI 逐帧插值；插值后的具体 shape 再交给 glassEffect。若直接在
/// `.glassEffect(in:)` 上做动画，类型擦除会把向量降级成 scalar，动画瞬移（实测）。
private struct HandleGlassOutline: ViewModifier, Animatable {
    var outline: HandleGlassShape
    var animatableData: HandleGlassShape.AnimatableData {
        get { outline.animatableData }
        set { outline.animatableData = newValue }
    }
    func body(content: Content) -> some View {
        content
            .modifier(HandleGlassFace(outline: outline))
            .transaction { $0.animation = nil }
    }
}

/// 再把已经插值好的 shape 画成玻璃 + 内容。这层不再做动画。
private struct HandleGlassFace: ViewModifier {
    let outline: HandleGlassShape
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = AnyShape(outline)
        Group {
            if #available(macOS 26.0, *) {
                content
                    .clipShape(shape)
                    .glassEffect(.regular
                                    .tint(scheme == .dark ? Color.black.opacity(0.32)
                                                          : Color.white.opacity(0.20))
                                    .interactive(false),
                                 in: shape)
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
            } else {
                content
                    .clipShape(shape)
                    .background {
                        shape.fill(scheme == .dark ? Color.black.opacity(0.55)
                                                   : Color.white.opacity(0.62))
                    }
                    .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.6))
            }
        }
    }
}

/// canvas 里的内容：一枚玻璃胶囊 + 展开后浮出的页码圆点。
private struct EdgeHandleView: View {
    @ObservedObject var morph: HandleMorphState
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? .white : .black }

    private var animation: Animation {
        Animation(HandleAxisAnimation(motion: morph.motion))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 玻璃底：animation 直接挂在这个 Animatable modifier 上（Atd 做法），
            // 让 handleRect 的向量在这里被逐帧插值；不能只挂在 ZStack 的 value 上，
            // 否则 @Published 的几何变化不会走 animatableData，直接瞬移。
            Color.clear
                .animation(animation) {
                    $0.modifier(HandleGlassOutline(outline: HandleGlassShape(value: morph.shape)))
                }

            // 圆点内容：跟着同一条轴动画淡入。
            if morph.pageCount > 1 {
                handleDots
                    .frame(width: morph.shape.width, height: morph.shape.height)
                    .offset(x: morph.shape.x, y: morph.shape.y)
                    .animation(animation) { $0.opacity(morph.expanded ? 1 : 0) }
            }
        }
    }

    /// 跟面板 PageDotsView 排布一致的圆点，但玻璃底已经由上面的 Shape 提供，
    /// 这里只画点本身，避免两层玻璃叠在一起。
    @ViewBuilder
    private var handleDots: some View {
        if morph.pageCount <= 5 {
            let stack = morph.vertical ? AnyLayout(VStackLayout(spacing: 0))
                                       : AnyLayout(HStackLayout(spacing: 0))
            stack {
                ForEach(0..<morph.pageCount, id: \.self) { i in
                    Circle()
                        .fill(ink.opacity(i == morph.pageIndex ? 0.9 : 0.42))
                        .frame(width: 7, height: 7)
                        .scaleEffect(i == morph.pageIndex ? 1.14 : 1)
                        .frame(width: morph.vertical ? 10 : 15,
                               height: morph.vertical ? 15 : 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("\(min(morph.pageIndex + 1, morph.pageCount))/\(morph.pageCount)")
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(ink.opacity(0.72))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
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
private func sidleDragURLs(from pb: NSPasteboard) -> [URL] {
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
        // 第二击：交给控制器改名，不再走 super，免得 SwiftUI Button 再触发一次单击启动。
        if event.clickCount >= 2 {
            panStart = nil
            dragOutStart = nil
            dragOutFile = nil
            skipNextMouseUp = true
            onDoubleClick?(viewPoint)
            return
        }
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
        // 换边 / 拖出过就不把 mouseUp 交给 SwiftUI，否则松手会误触发药丸的点击启动。
        if !wasPanning && !wasDraggingOut && !wasAppDragging { super.mouseUp(with: event) }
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

/// 拨盘的全部生命周期：指针监听 → 触发展开 → 旋转 → 启动 → 收起。
final class RingController {

    var anchor: Anchor = .leftCenter {
        didSet {
            guard anchor != oldValue else { return }
            hide()
            // 吸附边变了：让 AppDelegate 把菜单栏图标换成对应朝向（左原样/右镜像/上下旋转）。
            onAnchorChanged?(anchor)
            // 把手跟着换边重摆；hide() 里已 sync 过一次，这里用新 anchor 再摆一次。
            syncEdgeHandle()
        }
    }
    var metrics: RingMetrics = .medium
    var dwell: TimeInterval = 0.14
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
    private let page = PageState()
    /// 当前页真正在滚的那串 app。
    private var pageItems: [RingItem] = []
    private var pageIndex = 0
    /// 文件夹页当前浏览的子目录（相对根路径）；切页 / 重新展开时清成根目录。
    private var folderSubPath = ""
    /// 收纳盘当前打开的是哪个根文件夹（绝对路径）。nil = 停在收纳盘顶层（列文件夹）。
    private var folderBrowseRoot: String?
    /// 正在从桌面/访达拖动文件：poll 里靠 dragPboard 判定，用来让面板自动弹出。
    private var fileDragActive = false
    /// 拖进来的是纯 .app：不切到文件收藏页，盘上摆出「各页」药丸当落点。
    private var draggingAppOnly = false
    /// 盘面正处于「app 拖入选页落点」状态（pageItems 是页药丸）。
    private var appPageDropMode = false
    private var appPageDropSavedItems: [RingItem] = []
    private var appPageDropSavedCursor: CGFloat = 0
    /// 拖 app 悬停时最后高亮的那颗药丸序号。松手时优先认它，保证「看着哪颗就进哪页」；
    /// 只有它失效（盘面变了 / 从没悬停过）才退回按落点坐标重算。
    private var dragHoverTargetIndex: Int?
    /// 盘面正处于「文件拖入落点」状态（pageItems 是一颗「添加文件」药丸）。
    /// 跟 app 落点对称：拖进来时显示，松手/取消后恢复原盘面。
    private var fileDropMode = false
    private var fileDropSavedItems: [RingItem] = []
    private var fileDropSavedCursor: CGFloat = 0
    /// 拨盘内搜索态：从最近使用页第一颗「搜索」药丸进入，盘上摆全app过滤结果。
    private var searchActive = false
    private var searchSavedItems: [RingItem] = []
    private var searchSavedCursor: CGFloat = 0
    private var searchText = ""
    private var searchKeyboardMonitor: Any?
    private var searchClickMonitor: Any?
    /// 隐藏的输入框：中文等输入法要靠它完成候选组合，本地 keyDown 拿不到组合后的字。
    private lazy var searchInput: NSTextField = {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        field.isBezeled = false
        field.drawsBackground = false
        field.isEditable = true
        field.isSelectable = false
        field.font = .systemFont(ofSize: 1)
        field.textColor = .clear
        field.stringValue = ""
        field.delegate = self.searchInputDelegate
        return field
    }()
    private let searchInputDelegate = SearchInputDelegate()
    private static let searchChipID = "__search_entry__"
    /// 下一次 show 时强制切到文件夹页（拖文件靠近屏幕边时置位）。
    private var revealFolderOnShow = false
    /// 拖文件但面板还没展开时，先钉一块「页码圆点条」当落点指示，
    /// 让用户一眼看到要拖去哪儿；指针进到面板范围再展开完整拨盘。
    private var dropGuide: NSPanel?
    /// guide 的位置/页数签名，没变就不重建窗口。
    private var dropGuideKey = ""
    /// 文件夹页右键的自绘小菜单：跟拨盘同一套玻璃材质，贴着药丸弹、不遮挡。
    private var actionMenu: NSPanel?
    /// 点菜单外面就收起；菜单一关就摘掉监视器。
    private var actionMenuMonitor: Any?

    /// 拖 .app 进来后的选页窗口：跟右键菜单同一套玻璃，点页加入、点外面取消。
    private var appPicker: NSPanel?
    private var appPickerMonitor: Any?
    /// 当前等待选页的 app（bundle id + 显示名）。
    private var pendingApp: (id: String, name: String)?

    /// 上次展开的位置：记页 id + 页内序号。用 id 不用序号——设置里能增删/重排页，
    /// 序号会错位；id 才认得出是哪一页。只存起来，读写靠 UserDefaults。
    private enum LastSpot {
        static let panelID = "orbit.lastPanelID"
        static let cursor = "orbit.lastCursor"
    }

    private let wheel = Wheel()
    private var panel: RingPanel?

    // MARK: 靠边把手（常驻小胶囊）
    /// 开关：默认开。设置面板 / 配置导入 / 偏好恢复都写这里。
    var edgeHandleEnabled = true {
        didSet { guard edgeHandleEnabled != oldValue else { return }; syncEdgeHandle() }
    }
    private var edgeHandle: EdgeHandlePanel?
    /// 把手跟随的屏幕：一般就是主屏；多屏时取鼠标所在屏，跟着走。
    private var edgeHandleScreen: NSScreen?
    /// 把手 ↔ 页码牌共用的形变状态（可动画几何 + 圆点内容）。
    private let handleMorph = HandleMorphState()
    /// canvas 窗口内容坐标到屏幕坐标的偏移：Shape 用的是 canvas 局部坐标，
    /// 命中判定要把它换算回来。窗口 frame 固定，只有换边 / 换屏才变。
    private var handleCanvasOrigin: CGPoint = .zero

    private var pollTimer: Timer?
    private var frameTimer: Timer?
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
    /// 滚动音效开关与音量，由设置面板写入；默认开、音量 0.5。
    var soundEnabled = true
    var soundVolume: Float = 0.5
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
    private var pendingLaunch: DispatchWorkItem?
    private let doubleClickDelay: TimeInterval = 0.26
    /// 系统音效，复用一个实例；播前 stop 才能连续触发。
    private lazy var tickSound: NSSound? = {
        NSSound(contentsOfFile: "/System/Library/Sounds/Pop.aiff", byReference: true)
    }()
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
        syncEdgeHandle()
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
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        else { return }
        // 把手跟着鼠标跨屏移动（拨盘展开时把手已隐藏，这里只处理可见状态）。
        if edgeHandle != nil, panel == nil, screen !== edgeHandleScreen {
            syncEdgeHandle()
        }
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
            if searchActive || menuBarPin || isPanning || isDraggingOut || previewUntil != nil
                || actionMenu != nil || appPicker != nil || inPanel {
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
            // 普通文件/文件夹：还是进文件收藏页，松手收成药丸。
            // 纯 app：停在当前页就好，松手弹「加入哪一页」窗口，绝不跳到文件页。
            revealFolderOnShow = !draggingAppOnly
            show(on: screen)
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

    /// 左键按下瞬间的屏幕位置和 drag 剪贴板版本号。
    /// 用来把「真的在拖文件」跟「剪贴板残留 fileURL + 只是按了一下鼠标」区分开。
    private var dragPressPoint: NSPoint?
    private var dragPasteboardAtPress = -1

    /// 读拖动剪贴板判断「用户正在拖文件」。
    ///
    /// 不能只看 `types 有 fileURL && 左键按住`：dragPboard 里的类型会残留，
    /// 之前拖过文件后，随手按住鼠标（点药丸、拖页码条换边）都会被误判成拖文件，
    /// 彩虹条和面板就跟着弹出来。真正的拖动有三个特征：
    /// 1. 左键按住；2. 按住后鼠标真的移动过；3. 系统往 dragPboard 重新写入了内容
    /// （changeCount 变化）。三个同时满足才算。
    private func updateFileDragState() {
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
    private func applyDragClassification(_ appOnly: Bool) {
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
    private func enterAppPageDropMode() {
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
    private func exitAppPageDropMode() {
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
    private func appPageDropChips() -> [RingItem] {
        let pages = panels.panels.filter { $0.appIDs != nil }
        return pages.enumerated().map { i, p in
            RingItem(id: Self.appPageChipPrefix + p.id,
                     name: p.name,
                     url: URL(fileURLWithPath: "/"),
                     hue: Double(i) / Double(max(pages.count, 1)),
                     icon: nil,
                     kind: .appPage)
        }
    }
    private static let appPageChipPrefix = "__apppage_drop__"

    // MARK: 文件拖入落点（跟 app 落点对称）

    /// 拖普通文件/文件夹进来时，盘上临时摆的那一颗「添加文件」药丸。
    /// 复用 .addFile 的渲染（蓝底加号），只是 id 带前缀，launch 时不弹选择器。
    private func fileDropChips() -> [RingItem] {
        [RingItem(id: Self.fileDropChipID, name: "添加文件",
                  url: URL(fileURLWithPath: NSHomeDirectory()),
                  hue: 0.55, icon: nil, kind: .addFile)]
    }
    private static let fileDropChipID = "__file_drop__"

    /// 面板已展开时才把盘面换成落点药丸；面板收起时留给 show() 处理。
    private func enterFileDropMode() {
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

    private func exitFileDropMode() {
        guard fileDropMode else { return }
        fileDropMode = false
        pageItems = fileDropSavedItems
        page.items = pageItems
        page.dropTargetIndex = nil
        wheel.reset(count: pageItems.count)
        wheel.seed(fileDropSavedCursor)
        resyncTick()
    }

    // MARK: 拨盘内全局搜索

    /// 从「最近使用」页的搜索药丸进入：盘面临时换成全app过滤结果，
    /// 面板夺键盘焦点，打字实时筛，回车启动、Esc 退出。
    private func enterSearchMode() {
        guard panel != nil, !searchActive else { return }
        searchSavedItems = pageItems
        searchSavedCursor = wheel.cur
        searchActive = true
        searchText = ""
        page.searchActive = true
        page.searchText = ""
        cancelHide()
        becomeSearchKey()
        installSearchInput()
        applySearchFilter()
        installSearchKeyboard()
    }

    /// 把隐藏输入框挂到面板上当 first responder，中文输入法才能工作。
    /// 组合中的字不走 keyDown 监视器，等输入法上屏后由 delegate 回传文本。
    private func installSearchInput() {
        guard let panel else { return }
        searchInput.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        if searchInput.superview == nil { panel.contentView?.addSubview(searchInput) }
        searchInput.stringValue = ""
        searchInputDelegate.onTextChanged = { [weak self] text in
            guard let self, self.searchActive else { return }
            self.searchText = text
            self.page.searchText = text
            self.applySearchFilter()
        }
        panel.makeFirstResponder(searchInput)
    }

    private func removeSearchInput() {
        searchInputDelegate.onTextChanged = nil
        searchInput.stringValue = ""
        searchInput.removeFromSuperview()
    }

    private func exitSearchMode(rescheduleHide: Bool = true) {
        guard searchActive else { return }
        searchActive = false
        removeSearchKeyboard()
        removeSearchInput()
        // Esc / 点外面退出也要归还 key 行为，不能只在 hide() 里恢复：
        // 否则面板会一直当强制 key window，把后续按键吞掉，除非用户手动点回原 app。
        restorePanelKeyBehavior()
        page.searchActive = false
        page.searchText = ""
        pageItems = searchSavedItems
        page.items = pageItems
        page.dropTargetIndex = nil
        wheel.reset(count: pageItems.count)
        wheel.seed(searchSavedCursor)
        resyncTick()
        if rescheduleHide { scheduleHide() }
    }

    /// 按 searchText 过滤「所有面板里的 app」：自定义页 appIDs + 自动页(全部/最近/常用)
    /// + 文件页里的 app 都算，按 bundle id 去重。结果摆上盘面。
    private func applySearchFilter() {
        guard searchActive else { return }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [RingItem]
        if query.isEmpty {
            // 空词：显示所有 app（按名字排），让用户有得选。
            result = catalog.all
        } else {
            result = catalog.all.filter { item in
                // 拨盘上看到的是显示名（可能被改名），真名也要能搜到——
                // 否则把 Safari 改成「浏览器」后，搜新名字反而没结果。
                catalog.displayName(for: item).localizedCaseInsensitiveContains(query)
                    || item.name.localizedCaseInsensitiveContains(query)
                    || item.id.localizedCaseInsensitiveContains(query)
            }
        }
        pageItems = result
        page.items = result
        page.dropTargetIndex = nil
        wheel.reset(count: result.count)
        if !result.isEmpty { wheel.seed(0) }
        resyncTick()
    }

    /// 让面板临时成为 key window 才能收到键盘事件。
    private func becomeSearchKey() {
        guard let panel else { return }
        // LSUIElement 后台 app 的 key window 收不到 keyDown：先把 app 激活，
        // 再让面板成为 key。搜索态理应抢前台——用户正要打字。
        NSApp.activate(ignoringOtherApps: true)
        panel.becomesKeyOnlyIfNeeded = false
        panel.makeKeyAndOrderFront(nil)
    }

    private func restorePanelKeyBehavior() {
        guard let panel else { return }
        panel.becomesKeyOnlyIfNeeded = true
    }

    /// 本地键盘监视：捕获字符输入 / 退格 / 回车 / Esc。用监视器而不是 NSTextField，
    /// 是因为拨盘的 key window 是 nonactivating，TextField 拿不到稳定的 first responder。
    private func installSearchKeyboard() {
        guard searchKeyboardMonitor == nil else { return }
        searchKeyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.searchActive else { return event }
            if self.handleSearchKey(event) { return nil }  // 吃掉已处理的键
            return event
        }
        // 点面板外面就退出搜索（跟右键菜单/选页窗一致）。延迟一帧装，
        // 免得进入搜索那一下的点击被当成「点外面」立刻退出。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.searchActive else { return }
            self.searchClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                guard let self, self.searchActive, let panel = self.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.exitSearchMode()
                }
            }
        }
    }

    private func removeSearchKeyboard() {
        if let m = searchKeyboardMonitor {
            NSEvent.removeMonitor(m)
            searchKeyboardMonitor = nil
        }
        if let m = searchClickMonitor {
            NSEvent.removeMonitor(m)
            searchClickMonitor = nil
        }
    }

    /// 输入法是否正在组合候选词。组合中不能抢 Esc / 回车 / 方向键，
    /// 否则候选无法选字、拼音被打断——这是中文搜索原来不可用的根因。
    private var imeComposing: Bool {
        (searchInput.currentEditor() as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    /// 返回 true 表示这个键已被搜索态消费（吃掉、不传给输入框）。
    private func handleSearchKey(_ event: NSEvent) -> Bool {
        // 中文等输入法组合中：一律放行给隐藏输入框，让候选正常选字上屏。
        // 上屏后 NSTextField 的 delegate 会回传完整文本触发过滤。
        if imeComposing { return false }

        // Esc：退出搜索，恢复原盘面。
        if event.keyCode == 53 { exitSearchMode(); return true }
        // 回车 / 小键盘回车：启动当前选中的结果。
        if event.keyCode == 36 || event.keyCode == 76 {
            let idx = Int(wheel.cur.rounded())
            if pageItems.indices.contains(idx), pageItems[idx].kind == .app {
                launch(pageItems[idx])
            }
            return true
        }
        // 退格：交给输入框自己删（中文要按组合字符删，不能简单 removeLast）。
        // 方向键左右 / 上下：复用滚动逻辑翻结果。
        if event.keyCode == 123 || event.keyCode == 125 { nudgeSearch(1); return true }
        if event.keyCode == 126 || event.keyCode == 124 { nudgeSearch(-1); return true }
        // 普通字符（含退格）不在这里追加——交给输入框，由 delegate 统一回传，
        // 否则英文会输入两遍、中文候选会被逐字母塞进查询。
        _ = event
        return false
    }

    private func nudgeSearch(_ delta: CGFloat) {
        wheel.nudge(delta, precise: false)
    }

    // MARK: 拖文件时的落点指示

    /// 只画一块页码圆点条的小窗口，钉在当前吸附边、跟面板里页码条同一个位置。
    /// 用户一开始拖东西就能看见「拖到哪儿」，进到面板展开范围后由 show() 撤掉它。
    /// 拖 app 也用同一条圆点（用户要的：提示条保持小圆点，彩色页药丸只在拨盘展开后出现）。
    private func showDropGuide() {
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
                                                        breatheGuideDot: true)
            .frame(width: size.width, height: size.height))
        guide.contentView = host
        guide.orderFrontRegardless()
        dropGuide = guide
        dropGuideKey = key
    }

    private func hideDropGuide() {
        guard let guide = dropGuide else { return }
        guide.orderOut(nil)
        guide.contentView = nil
        dropGuide = nil
        dropGuideKey = ""
    }

    /// 页码条中心，视图坐标 y 向下。跟 RingView.dotsAnchor 一一对应。
    private static func dotsCenter(layout: BandLayout, metrics: RingMetrics) -> CGPoint {
        let inset = metrics.cardInset + 8
        switch layout.edge {
        case .left:   return CGPoint(x: inset, y: layout.size.height / 2)
        case .right:  return CGPoint(x: layout.size.width - inset, y: layout.size.height / 2)
        case .bottom: return CGPoint(x: layout.size.width / 2, y: layout.size.height - inset)
        case .top:    return CGPoint(x: layout.size.width / 2, y: inset)
        }
    }

    /// 页码条本体尺寸（含内边距），跟 PageDotsView 的排版一致。
    private static func pageDotsSize(pageCount: Int, vertical: Bool) -> CGSize {
        if pageCount <= 5 {
            return vertical
                ? CGSize(width: 10 + 12, height: CGFloat(pageCount) * 15 + 8)
                : CGSize(width: CGFloat(pageCount) * 10 + 8, height: 15 + 12)
        }
        return vertical ? CGSize(width: 22 + 12, height: 34 + 8)
                        : CGSize(width: 34 + 8, height: 22 + 12)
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

    private func show(on screen: NSScreen) {
        reloadApps()
        // 一个 app 都扫不到也要弹：视图层有空页提示（「这页还没有 app」/「去设置里添加」），
        // 否则用户只看到鼠标贴边毫无反应，根本不知道去哪加东西。
        // 面板展开后，页码条由面板自己画；撤掉提前显示的落点指示。
        hideDropGuide()
        // 拨盘展开：把手 canvas 保持原位，等面板就位后由 morphHandleToDots
        // 把同一枚玻璃 Shape 弹簧形变到页码牌位置。此刻 panel 还没赋值，
        // 不能调 syncEdgeHandle（会被误判成该显示把手）。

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
            } else if let id = panels.addFilePage(paths: [], name: "文件收藏") {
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
        wheel.appeared = false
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
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = hosting
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        self.panel = panel
        Debug.log("show \(anchor.rawValue) frame=\(frame) size=\(layout.size) center=\(layout.center)")

        // 把手 → 页码牌：面板已经就位，现在把长条收成面板边那条带圆点的牌子。
        morphHandleToDots(layout: layout, panelFrame: frame, screen: screen)

        startFrameTimer()
        // 滚动事件再补一条本地监听：宿主视图偶尔会因为鼠标停在透明区域、
        // 或者指针恰好压在药丸上而被 SwiftUI 的命中测试吃掉，事件就断了。
        // 监听拿到的是同一批事件，用事件对象本身去重，不会算两次。
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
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

        DispatchQueue.main.async { [weak self] in
            self?.wheel.appeared = true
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
    private static func pageGripRect(layout: BandLayout, metrics: RingMetrics,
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

    // MARK: 靠边把手（Atd 风格：固定 canvas + 同一枚 Shape 形变）

    /// 收起态细胶囊在屏幕上的 frame（AppKit 坐标）。竖边 8×46、横边 46×8。
    private func handlePillScreenFrame(on screen: NSScreen) -> CGRect {
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let full = layout.frame(on: screen.frame, anchor: anchor)
        let vertical = anchor.edge == .left || anchor.edge == .right
        let w: CGFloat = vertical ? 8 : 46
        let h: CGFloat = vertical ? 46 : 8
        let along = vertical ? full.midY : full.midX
        let inset: CGFloat = 3
        var origin = CGPoint.zero
        switch anchor.edge {
        case .left:   origin = CGPoint(x: screen.frame.minX + inset, y: along - h / 2)
        case .right:  origin = CGPoint(x: screen.frame.maxX - w - inset, y: along - h / 2)
        case .bottom: origin = CGPoint(x: along - w / 2, y: screen.frame.minY + inset)
        case .top:    origin = CGPoint(x: along - w / 2, y: screen.frame.maxY - h - inset)
        }
        return CGRect(origin: origin, size: CGSize(width: w, height: h))
    }

    /// 面板里页码牌在屏幕上的 frame（AppKit 坐标，原点左下）。
    private func pageDotsScreenFrame(layout: BandLayout, panelFrame: CGRect, pageCount: Int) -> CGRect {
        let vertical = layout.edge == .left || layout.edge == .right
        // dotsCenter 是视图坐标（y 向下），翻成屏幕坐标要用窗口顶部减。
        let center = Self.dotsCenter(layout: layout, metrics: metrics)
        let size = Self.pageDotsSize(pageCount: pageCount, vertical: vertical)
        return CGRect(x: panelFrame.origin.x + center.x - size.width / 2,
                      y: panelFrame.maxY - center.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// 固定 canvas：覆盖「贴边细胶囊」到「展开页码牌」的矩形并集，四周留余量给
    /// 玻璃 / 阴影 / 弹簧过冲。窗口 frame 一次设定，形变全程不再动它 —— 这是
    /// Atd 手感的关键：不 resize 就没有逐帧布局重排、没有跳帧、没有非等比拉伸。
    private func handleCanvasFrame(on screen: NSScreen) -> CGRect {
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        let full = layout.frame(on: screen.frame, anchor: anchor)
        let pill = handlePillScreenFrame(on: screen)
        let count = max(panels.panels.count, 2)
        let dots = pageDotsScreenFrame(layout: layout, panelFrame: full, pageCount: count)
        let pad: CGFloat = 24
        let union = pill.union(dots).insetBy(dx: -pad, dy: -pad)
        return union.intersection(screen.frame)
    }

    /// 把屏幕坐标的矩形换成 canvas 内容坐标（SwiftUI，y 向下）。
    private func handleLocalRect(_ screenRect: CGRect, canvas: CGRect) -> HandleRect {
        HandleRect(x: screenRect.minX - canvas.minX,
                   y: canvas.maxY - screenRect.maxY,
                   width: screenRect.width,
                   height: screenRect.height,
                   corner: min(screenRect.width, screenRect.height) / 2)
    }

    /// 当前该把把手挂在哪块屏：鼠标所在屏优先，其次主屏。
    private func edgeHandleTargetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    }

    /// 收起态的几何：canvas 里那枚贴边细胶囊。
    private func setHandleRestShape(on screen: NSScreen) {
        let canvas = handleCanvasFrame(on: screen)
        let pill = handlePillScreenFrame(on: screen)
        handleMorph.shape = handleLocalRect(pill, canvas: canvas)
        handleMorph.expanded = false
    }

    /// 按当前开关 / 面板状态显示或隐藏把手 canvas。展开态（panel != nil）时
    /// canvas 由 morphHandleToDots 接管当页码牌，这里不插手。
    private func syncEdgeHandle() {
        let shouldShow = edgeHandleEnabled && panel == nil && !previewMode
        if shouldShow {
            guard let screen = edgeHandleTargetScreen() else { return }
            let canvas = handleCanvasFrame(on: screen)
            if let handle = edgeHandle {
                if edgeHandleScreen !== screen || handle.frame != canvas {
                    handle.setFrame(canvas, display: false)
                    handleCanvasOrigin = canvas.origin
                    edgeHandleScreen = screen
                    setHandleRestShape(on: screen)
                }
                handle.animator().alphaValue = 1
                handle.orderFrontRegardless()
            } else {
                let handle = EdgeHandlePanel(contentRect: canvas,
                                             styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false)
                handle.isOpaque = false
                handle.backgroundColor = .clear
                handle.hasShadow = false
                handle.level = .floating
                handle.hidesOnDeactivate = false
                handle.becomesKeyOnlyIfNeeded = true
                handle.animationBehavior = .none
                handle.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                             .stationary, .ignoresCycle]
                handle.alphaValue = 0
                handle.onPress = { [weak self] _ in self?.revealFromHandle() }
                handle.hitTestShape = { [weak self] point in
                    guard let self else { return false }
                    return self.handleMorph.shape.rect.contains(point)
                }
                handleMorph.vertical = anchor.edge == .left || anchor.edge == .right
                handleCanvasOrigin = canvas.origin
                let host = NSHostingView(rootView: EdgeHandleView(morph: handleMorph))
                host.frame = NSRect(origin: .zero, size: canvas.size)
                handle.contentView = host
                handle.orderFrontRegardless()
                setHandleRestShape(on: screen)
                handle.animator().alphaValue = 1
                edgeHandle = handle
                edgeHandleScreen = screen
            }
        } else if let handle = edgeHandle, panel == nil || previewMode {
            // 面板展开时 canvas 正作为页码牌显示，不在这里淡出。
            handle.animator().alphaValue = 0
        }
    }

    /// 展开：面板页码牌藏起来，把手 canvas 里同一枚玻璃 Shape 弹簧形变过去，圆点淡入。
    /// 全程一个窗口、一块玻璃、一条动画时间线 —— 没有交棒，自然不会跳。
    private func morphHandleToDots(layout: BandLayout, panelFrame: CGRect, screen: NSScreen) {
        let count = panels.panels.count
        guard edgeHandleEnabled, !previewMode, !drag.dragging, !isPanning,
              count > 1, let handle = edgeHandle else {
            page.dotsHidden = false
            edgeHandle?.animator().alphaValue = 0
            return
        }
        let canvas = handleCanvasFrame(on: screen)
        if handle.frame != canvas {
            handle.setFrame(canvas, display: false)
            handleCanvasOrigin = canvas.origin
        }
        let target = pageDotsScreenFrame(layout: layout, panelFrame: panelFrame, pageCount: count)
        page.dotsHidden = true
        handleMorph.pageCount = count
        handleMorph.pageIndex = pageIndex
        handleMorph.vertical = layout.edge == .left || layout.edge == .right
        // 展开：厚度 0.34/回弹0.36、长度 0.42/0.32（Atd 的 expand 参数）。
        handleMorph.motion = HandleShapeMotion(
            thickness: HandleSpring(duration: 0.34, bounce: 0.36),
            length: HandleSpring(duration: 0.42, bounce: 0.32),
            vertical: handleMorph.vertical)
        handle.level = .popUpMenu
        handle.alphaValue = 1
        handle.orderFrontRegardless()
        withAnimation(Animation(HandleAxisAnimation(motion: handleMorph.motion))) {
            handleMorph.shape = handleLocalRect(target, canvas: canvas)
            handleMorph.expanded = true
        }
    }

    /// 收起：面板页码牌继续藏着，把手 canvas 里同一枚玻璃弹回贴边细胶囊、圆点淡出。
    private func morphHandleFromDots(panelFrame: CGRect, screen: NSScreen) {
        let count = panels.panels.count
        guard edgeHandleEnabled, !previewMode, !drag.dragging, !isPanning,
              count > 1, let handle = edgeHandle else {
            syncEdgeHandle()
            return
        }
        let canvas = handleCanvasFrame(on: screen)
        if handle.frame != canvas {
            handle.setFrame(canvas, display: false)
            handleCanvasOrigin = canvas.origin
        }
        edgeHandleScreen = screen
        page.dotsHidden = true
        handleMorph.pageCount = count
        handleMorph.pageIndex = pageIndex
        handleMorph.vertical = BandLayout(edge: anchor.edge, metrics: metrics).edge == .left
            || BandLayout(edge: anchor.edge, metrics: metrics).edge == .right
        // 收起：厚度 0.30/0.24 晚 50ms，长度 0.36/0.26 晚 20ms（Atd 的 collapse）。
        handleMorph.motion = HandleShapeMotion(
            thickness: HandleSpring(duration: 0.30, bounce: 0.24),
            length: HandleSpring(duration: 0.36, bounce: 0.26),
            thicknessDelay: 0.05, lengthDelay: 0.02,
            vertical: handleMorph.vertical)
        handle.level = .popUpMenu
        handle.alphaValue = 1
        handle.orderFrontRegardless()
        // 下一拍再形变：让面板先开始淡出，两块不会同时消失留出空洞。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(Animation(HandleAxisAnimation(motion: self.handleMorph.motion))) {
                self.setHandleRestShape(on: screen)
            }
        }
        // 动画结束后把手降回普通浮动层，面板的页码牌恢复（下次 show 要用）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self else { return }
            handle.level = .floating
            handle.orderFrontRegardless()
            self.page.dotsHidden = false
        }
    }

    /// 点把手：幂等呼出拨盘（跟热键 / URL scheme 一致），并钉住等指针移过去。
    private func revealFromHandle() {
        guard panel == nil else { return }
        guard let screen = edgeHandleScreen ?? NSScreen.main else { return }
        menuBarPin = true
        show(on: screen)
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
        dismissActionMenu(rescheduleHide: false)
        hideWork?.cancel()
        hideWork = nil
        guard let panel else { return }
        self.panel = nil
        armed = false
        cancelHide()
        stopFrameTimer()
        removeScrollMonitor()
        rememberSpot()
        // 收起时若还在 app / 文件落点模式，把标志清掉；下次 show 会重建正常盘面。
        appPageDropMode = false
        fileDropMode = false
        // 搜索态收起：摘键盘监视、恢复面板的非激活式 key 行为。
        if searchActive { exitSearchMode(rescheduleHide: false) }
        restorePanelKeyBehavior()
        page.dropHovering = false
        wheel.appeared = false
        wheel.barVisible = false
        lastAppScroll = .distantPast

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) {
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
        // 拨盘收起：页码牌 → 把手，同一枚玻璃牌子缩回贴边。
        // 记录面板收起前的 frame，形变要拿它算起点；随后才让窗口 fading 掉。
        let screen = NSScreen.screens.first(where: { $0.frame.contains(panel.frame) })
            ?? edgeHandleScreen ?? NSScreen.main
        if let screen {
            morphHandleFromDots(panelFrame: panel.frame, screen: screen)
        } else {
            syncEdgeHandle()
        }
    }

    private func scheduleHide() {
        guard hideWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hideWork = nil
            self?.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    private func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    /// 文件拖放离开面板后，恢复正常的自动收起计时。
    private func armHideAfterDragLeave() {
        scheduleHide()
    }

    /// Finder 拖进来的文件夹：每个建一页文件夹页，并切到第一个。
    /// 文件夹真移动到该页专属目录，药丸指向新位置——跟 addFilePages 对文件一模一样。
    private func addFolderPages(_ urls: [URL]) {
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
    private func addFilePages(_ urls: [URL]) {
        var targetID: String?
        var targetIndex: Int?
        var targetPanel: OrbitPanel?
        if let at = panels.panels.firstIndex(where: { $0.isFilePage }) {
            targetIndex = at
            targetID = panels.panels[at].id
            targetPanel = panels.panels[at]
        } else if let id = panels.addFilePage(paths: [], name: "文件收藏") {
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

    // MARK: 右键文件夹药丸 → 移除 / 访达显示

    /// 右键落在文件夹页顶层的某颗「已收录文件夹」上时弹菜单。
    /// 文件夹页顶层认 .folder（移出收纳盘），文件收藏页认 .file（移出收藏）。
    /// 其它项（虚拟按钮、子目录里的文件）都不响应，免得误删。
    private func handleRightClick(at viewPoint: CGPoint) {
        guard panel != nil,
              panels.panels.indices.contains(pageIndex) else { return }
        let current = panels.panels[pageIndex]
        let isFolderTop = current.isFolder && folderBrowseRoot == nil
        // 混合页钻进子目录后也是磁盘内容，右键不再弹「移出收藏」。
        let mixedTop = current.isFilePage && folderBrowseRoot == nil
        guard isFolderTop || mixedTop else { return }
        let layout = BandLayout(edge: anchor.edge, metrics: metrics)
        guard let idx = dropIndex(at: viewPoint, layout: layout),
              pageItems.indices.contains(idx) else { return }
        let item = pageItems[idx]
        guard item.kind == .folder || (mixedTop && item.kind == .file) else { return }
        let isFile = item.kind == .file
        let path = item.url.standardizedFileURL.path
        let panelID = current.id

        guard let host = panel else { return }
        dismissActionMenu(rescheduleHide: false)

        // 贴着鼠标右键点弹，距离固定、所有药丸一致——不用药丸宽度算，
        // 否则名字越长药丸越宽、菜单就被推得越远（小夭反馈"有的离太远"）。
        // viewPoint 是视图坐标(y 向下)，换成屏幕坐标。
        let anchor = NSPoint(x: host.frame.minX + viewPoint.x,
                             y: host.frame.maxY - viewPoint.y)
        let visible = host.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? host.frame
        let menuSize = CGSize(width: 170, height: 92)   // 内容 148×68 + 12 的阴影余量
        let gap: CGFloat = 8
        var x = anchor.x + gap
        if x + menuSize.width > visible.maxX - 8 { x = anchor.x - gap - menuSize.width }
        x = min(max(x, visible.minX + 8), visible.maxX - menuSize.width - 8)
        let y = min(max(anchor.y - menuSize.height / 2, visible.minY + 8),
                    visible.maxY - menuSize.height - 8)
        let origin = NSPoint(x: x, y: y)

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
                if isFile {
                    self.panels.removeFile(from: panelID, path: path)
                } else {
                    self.panels.removeFolder(from: panelID, path: path)
                }
                self.cancelHide()
                self.refreshPage()
            }
        )
        var configured = actionMenuView
        configured.removeTitle = isFile ? "移出收藏" : "移出收纳盘"
        configured.removeIcon = isFile ? "bookmark.slash" : "folder.badge.minus"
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

    // MARK: 拖 .app 进来 → 选页加入

    /// 从拖进来的 .app 里解析出可加入的 app（bundle id + 显示名），跳过自身/无效的。
    private func appInfo(from urls: [URL]) -> [(id: String, name: String)] {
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
    private func addAppsToDroppedPage(_ urls: [URL], at viewPoint: CGPoint) {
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
    private func addAppsQuietly(_ urls: [URL], at viewPoint: CGPoint) {
        let appInfos = appInfo(from: urls)
        guard !appInfos.isEmpty else { return }
        var target = panels.panels.first(where: { $0.appIDs != nil })
        if target == nil, let id = panels.addPanel(named: "应用") {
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
    private func offerAppPages(_ urls: [URL], at viewPoint: CGPoint) {
        let apps = appInfo(from: urls)
        guard !apps.isEmpty, let host = panel else { return }
        // 可编辑的 app 页：appIDs != nil（自动页为 nil，文件页/文件夹页也排除）。
        var editable = panels.panels.filter { $0.appIDs != nil }
        // 一个可编辑 app 页都没有：先建一个，别让拖进来的 app 无处可去、窗口弹不出来。
        if editable.isEmpty, let id = panels.addPanel(named: "应用") {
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
                                 onCancel: { [weak self] in self?.dismissAppPicker() })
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
    private func dismissAppPicker(rescheduleHide: Bool = true) {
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

    /// 关掉右键菜单并恢复拨盘正常的收起计时。hide() 里传 false，免得收起过程又排一次。
    private func dismissActionMenu(rescheduleHide: Bool = true) {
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

    // MARK: 文件拖放 → 存进文件夹

    /// 当前聚焦位置（跟 RingView.focusPosition 同一套公式），用于把落点换算成药丸序号。
    private var dropFocus: CGFloat {
        let last = CGFloat(pageItems.count - 1)
        guard last > metrics.edgePad * 2 else { return wheel.cur + wheel.rubber }
        return min(max(wheel.cur, metrics.edgePad), last - metrics.edgePad) + wheel.rubber
    }

    /// 某颗药丸中心的视图坐标（跟 RingView.chip 的定位同一套几何）。
    private func dropChipCenter(_ idx: Int, layout: BandLayout) -> CGPoint {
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
    private func chipWidthForDisplay(_ name: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        let textW = (name as NSString).size(withAttributes: [.font: font]).width
        return min(max(textW + 3.5 + metrics.chipHeight - 7 + 10 + 10 + 12 + 2,
                       metrics.chipMinWidth), metrics.chipWidth)
    }

    /// 落点视图坐标 → 最近药丸序号；超出可点范围返回 nil。
    private func dropIndex(at viewPoint: CGPoint, layout: BandLayout) -> Int? {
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
    private func nearestAppPageIndex(at viewPoint: CGPoint, layout: BandLayout) -> Int? {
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
    private func hoverDrop(at viewPoint: CGPoint?) {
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
    private func dropFiles(_ urls: [URL], at viewPoint: CGPoint, move: Bool) {
        guard panels.panels.indices.contains(pageIndex) else { return }
        // 落地后一定退出落点状态，让内容药丸恢复显示。
        page.dropHovering = false
        // 文件落点药丸模式：先记下标志、立刻退出恢复原盘面，再做收录。
        // 不能等收录完再退——collectFiles 里 refreshPage 已写入含新文件的盘面，
        // 那时再退出会把旧盘面盖回去，新加的文件就不显示了。
        let wasFileDrop = fileDropMode
        if fileDropMode { exitFileDropMode() }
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
    private func shelfDirectory(for panel: OrbitPanel) -> URL {
        sidleShelfDirectory(for: panel.id)
    }

    /// 把文件真移动到专属目录，再把新路径收进这一页。
    private func collectFiles(_ urls: [URL], into panel: OrbitPanel) {
        let dir = shelfDirectory(for: panel)
        let landed = importFiles(urls, into: dir, move: true)
        guard !landed.isEmpty else { return }
        _ = panels.addFiles(to: panel.id, paths: landed.map { $0.standardizedFileURL.path })
        refreshPage()
    }

    /// 把文件夹真移动到专属目录，再把新路径收进这一页——跟 collectFiles 一模一样。
    /// 面板是中转站：从哪拖进来都先落进 ~/Sidle 收藏/<页>，拖出去时从这个位置移走。
    private func collectFolders(_ urls: [URL], into panel: OrbitPanel) {
        let dir = shelfDirectory(for: panel)
        let landed = importFiles(urls, into: dir, move: true)
        guard !landed.isEmpty else { return }
        for url in landed {
            _ = panels.addFolder(to: panel.id, path: url.standardizedFileURL.path)
        }
        refreshPage()
    }

    /// 往文件夹页（收纳盘）收录若干文件夹：同样真移动进中转目录，跟文件一致。
    private func addFoldersTo(panelID: String, urls: [URL]) {
        guard let panel = panels.panels.first(where: { $0.id == panelID }) else { return }
        collectFolders(urls, into: panel)
    }

    private func urlIsDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 把文件复制/移动进目标目录，同名自动加序号，不覆盖已有文件。
    /// 返回实际落地的 URL（同名加过序号），调用方据此记录新路径。
    @discardableResult
    private func importFiles(_ urls: [URL], into dir: URL, move: Bool) -> [URL] {
        let landed = sidleImportFiles(urls, into: dir, move: move)
        // 导入后重扫当前目录，让新文件立刻出现在拨盘上。
        refreshPage()
        return landed
    }

    // MARK: 设置面板用的小接口

    /// 已收录的 app 数量（设置面板里显示）。
    var appCount: Int { catalog.all.count }

    /// 一次性改写各项偏好，设置面板和菜单栏共用。
    func apply(anchor: Anchor, sizeName: String, dwell: Double,
               soundEnabled: Bool, soundVolume: Float) {
        self.anchor = anchor
        self.metrics = RingMetrics.preset(sizeName)
        self.dwell = dwell
        self.soundEnabled = soundEnabled
        self.soundVolume = soundVolume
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
        if !event.momentumPhase.isEmpty {
            wheel.gestureActive = false
            return
        }
        let phase = event.phase
        if phase.isEmpty {
            wheel.gestureActive = false
        } else if phase == .ended || phase == .cancelled {
            wheel.gestureActive = false
        } else {
            wheel.gestureActive = true
        }
    }

    private func deliverScroll(_ event: NSEvent) {
        syncScrollGesture(event)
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
        wheel.pullHint = "松开翻页"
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
    private func resyncTick() {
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
    private func playDropSound() {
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
        if searchActive { exitSearchMode(rescheduleHide: false) }
        guard panels.panels.indices.contains(index), index != pageIndex else { return }
        // 切页：文件夹页回到收纳盘顶层。
        folderSubPath = ""
        folderBrowseRoot = nil
        transition(to: pageItemsFor(index, subPath: ""), index: index,
                   direction: index > pageIndex ? 1 : -1)
    }

    private func flip(by delta: Int, fromEdge: Bool = false) {
        // 搜索态下滚轮只在结果列表里滚，不触发切页（结果可能跨所有面板）。
        if searchActive { return }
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

    /// 换页：内容立刻替换，视觉上用「压暗 → 回亮 + 小幅回弹」表现切换。
    ///
    /// 原来是「淡出 0.10s → 异步换内容 → 从另一侧滑入」。连续翻页时那段
    /// asyncAfter 会让两次翻页的回调抢着改 pageIndex，页数就乱跳；而且
    /// 每个手势只翻一页加上两段动画，滑起来发木、不跟手。
    ///
    /// 改成同步换内容 + 一段动画：任意连续触发都只是覆盖上一次的状态，
    /// 不会错位。位移只有 12pt，窗口边缘裁不到。
    private func transition(to items: [RingItem], index: Int, direction: Int, fromEdge: Bool = false) {
        guard panel != nil else { return }

        // 切页后位置变了：橡皮筋/提示一律清零，避免跨页残留。
        // reset() 已经把 rubber/pullHeld 清了，这里再补掉提示文案。
        clearPullHint()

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

        // 不做位移。整盘沿屏幕边弹 12pt 再回来，就是刚才那种「跳」。
        // 只留一次很浅的提亮，用来交代「内容换过了」。
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            page.shift = 0
            page.opacity = 0.82
        }
        withAnimation(.easeOut(duration: 0.14)) {
            page.opacity = 1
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
            guard let root = folderBrowseRoot else {
                if panel.isFilePage {
                    // 混合页顶层：文件夹在上、两颗入口在中、文件在下。
                    return catalog.folderTopItems(paths: panel.effectivePaths,
                                                  browsing: false,
                                                  filePaths: panel.filePaths ?? [])
                }
                // 收纳盘顶层：列各根文件夹 + 两颗入口。
                return catalog.folderTopItems(paths: panel.effectivePaths, browsing: false)
            }
            // 已进入某根文件夹：列它的直接子项。
            var items = catalog.folderItems(root: root, subPath: subPath)
            // 在该文件夹的根（没有 goUp）时补一颗「返回」，否则只能滚出去回头。
            if subPath.isEmpty {
                items.insert(RingItem(id: "__folder_back_to_top__",
                                      name: panel.isFilePage ? "返回收藏页" : "返回文件夹列表",
                                      url: URL(fileURLWithPath: root), hue: 0.6,
                                      icon: nil, kind: .goUp), at: 0)
            }
            return items
        }
        return catalog.items(for: panel,
                             recentIDs: recents.orderedIDs,
                             frequentIDs: recents.frequentIDs)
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

    /// 面板开着的这段时间常驻的帧定时器：每帧把 `wheel.cur` 朝 target 推进一次。
    ///
    /// 以前是「滚动进来就开一个 60Hz 定时器，追上了就关掉」。那条路有两个坑：
    /// 一是触控板一秒能发上百个事件，每个事件都直接改 `cur`，一帧里重绘十几次液态玻璃，
    /// 渲染排队越积越多，看起来就是滚着滚着不动了；二是定时器的开/关靠
    /// 「这一帧有没有追上」来判断，中途出现边界钳制、隐藏面板之类的交错时容易漏掉一次收尾，
    /// 定时器停在了「还有一截没追完」的状态。常驻定时器两条都解决：
    /// 重绘被压到每帧最多一次，且只要面板还在，推进一定不会停。
    private func startFrameTimer() {
        guard frameTimer == nil else { return }
        // 帧率跟随主屏刷新率（本机的 ProMotion 是 120Hz）。旧的固定 60Hz
        // 在 120Hz 屏上每两个 vsync 才更新一次，而且 Timer 相位跟 vsync 不锁定，
        // 滚动时就是一顿一顿的。提到屏幕刷新率后每帧都有新位置，配合 Wheel 里
        // 按 dt 归一化的平滑系数，手感（跟手速度、回弹时长）与 60Hz 完全一致。
        let hz = Self.displayRefreshRate()
        let interval = 1.0 / hz
        // 用上一次触发的真实时刻算 dt：帧偶尔被事件挤掉时，dt 变大，
        // advance/ease 会自动补上步长，不会因丢帧而变慢。
        var lastTick = Date()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            let dt = now.timeIntervalSince(lastTick)
            lastTick = now
            self.wheel.advance(dt: dt)
            self.tickIfCrossed()
            // 停手 0.8 秒后把位置条淡出（淡出动画由视图层的 .animation 负责）。
            // 挂在帧定时器上而不是另起 Timer：面板收起时帧定时器一起停，
            // 不会留个计时器在后台把状态改来改去。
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
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    /// 主屏当前刷新率。ProMotion 屏返回 120，普通屏 60；读不到就退回 60。
    /// 上限压到 120，避免个别高刷模式（240Hz）让 SwiftUI 每帧重建过密反而更卡。
    private static func displayRefreshRate() -> Double {
        var hz: Double = 60
        if let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) {
            let raw = mode.refreshRate
            if raw > 30 { hz = raw }
        }
        return min(max(hz, 30), 120)
    }

    private func stopFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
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

    // MARK: 启动应用

    private func launch(_ item: RingItem) {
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
            enterSearchMode()
        }
    }

    // MARK: 双击改名

    /// 双击药丸：先取消排队中的单击启动，再按落点命中的药丸弹改名窗口。
    /// app / 文件 / 文件夹统一走 customNames（拨盘显示名），不碰磁盘；
    /// 虚拟入口（添加 / 新建 / 返回）没有显示名，不响应改名。
    private func handleDoubleClick(at viewPoint: CGPoint) {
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
        alert.messageText = "改名"
        alert.informativeText = "只改拨盘里显示的名字，不会改动磁盘上的文件。"
        alert.addButton(withTitle: "改名")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = catalog.customNames[item.id] ?? item.name
        field.placeholderString = item.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        catalog.setCustomName(field.stringValue, for: item.id)
    }

    /// 通用「换一屏内容」：收起面板时只做一次浅提亮，交代内容换过了。
    /// `anchorSlot` 是被点药丸原来在弧上相对弧顶的槽位（负=在弧顶上方）。
    /// 传了就把新列表的第一颗钉在同一槽位——子目录从用户点的地方原地展开，
    /// 不传则照旧从弧顶开始。
    private func showFolderItems(_ items: [RingItem], anchorSlot: CGFloat? = nil) {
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
        open.prompt = "加入文件夹"
        open.title = "选择要加入的文件夹"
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
        alert.messageText = "新建文件夹"
        alert.informativeText = atTop ? "建立在这个收纳盘的专属目录里（~/Sidle 收藏）" : "建立在 \(parent.lastPathComponent)"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "未命名文件夹"
        field.placeholderString = "文件夹名称"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        // 文件名不许带斜杠；空名退回默认值。
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let base = raw.isEmpty ? "未命名文件夹" : raw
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
            fail.messageText = "新建失败"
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
        open.prompt = "加入"
        open.title = "选择要加入的文件或文件夹"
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
        alert.messageText = "新建文件"
        alert.informativeText = "建立在这个收纳盘的专属目录里（~/Sidle 收藏）"
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "未命名"
        field.placeholderString = "文件名称"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard panels.createEmptyFile(in: panelID, named: field.stringValue) != nil else { return }
        refreshPage()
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
    let metrics: RingMetrics
    let layout: BandLayout
    let onLaunch: (RingItem) -> Void
    let onPickPage: (Int) -> Void
    let onOpenSettings: () -> Void
    let onAddFiles: () -> Void

    var body: some View {
        RingView(dialAppearance: dialAppearance,
                 drag: drag,
                 items: page.items,
                 customNames: catalog.customNames,
                 metrics: metrics,
                 layout: layout,
                 cur: wheel.cur,
                 rubber: wheel.rubber,
                 pullHint: wheel.pullHint,
                 appeared: wheel.appeared,
                 barVisible: wheel.barVisible,
                 contentOpacity: page.opacity,
                 pageDotsHidden: page.dotsHidden,
                 shift: page.shift,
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
                 searchText: page.searchText,
                 onOpenSettings: onOpenSettings,
                 onAddFiles: onAddFiles)
    }
}
