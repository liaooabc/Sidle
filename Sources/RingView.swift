import AppKit
import SwiftUI

/// 拖动换边时的视图状态：由控制器写入，视图据此把整盘内容换成单个页面按钮。
final class DragState: ObservableObject {
    @Published var dragging = false
}

/// 拨盘状态：`cur` 是指针当前对准的项（浮点，便于平滑滚动）。
///
/// 输入只改 `target`，`cur` 由外部帧定时器每帧推进一次：触控板一次甩动后
/// 系统会连着发 momentum 事件（一秒上百个），若每个事件都直接改 `cur`，
/// SwiftUI 就得在一秒里重建上百次「液态玻璃药丸 + 带阴影的刻度带」，
/// 渲染排队积压时会表现为「滚着滚着卡住」。记账和渲染解耦后，
/// 一秒最多推进 60 次，手感还是 1:1。
final class Wheel: ObservableObject {
    @Published var cur: CGFloat = 0
    @Published var appeared = false
    /// 滚动位置条是否可见：只在竖向滚动时亮起，停手约 0.8 秒后淡出。
    /// 由控制器记账，视图只管按它淡入淡出。
    @Published var barVisible = false

    /// 橡皮筋：滚到头/尾还朝外滚时，整盘沿弧被拉出去的视觉量（单位：格，正=往尾、负=往头）。
    /// 纯视觉偏移——不进 target/cur，不改选中判定、滚动条、音效计数、翻页账本。
    @Published var rubber: CGFloat = 0
    /// 下拉刷新式提示：nil=不显示；拉到边界外由控制器写入文案。
    /// 纯展示状态，不参与任何判定。
    @Published var pullHint: String? = nil
    /// 拉到位后冻结回弹、停在拉伸处等松手（像下拉刷新「松开刷新」那一下）。
    /// 没到位时保持 false，松手后由弹簧自由回弹。
    var pullHeld = false
    /// 到位阈值（格）：rubber 涨到这么多就进入「松开翻页」。
    static let pullThreshold: CGFloat = 1.7
    /// 拉伸阻尼：手指越界位移只有这个比例计入 rubber。越小越"拽"、
    /// 要拉更远才到位——给足下拉阻力感，而不是轻轻一碰就翻页。
    static let pullDamping: CGFloat = 0.5
    /// 稳拉门槛（秒）：一次拉伸要持续这么久才算「稳稳拉到位」、允许翻页。
    /// 到页尾快速甩一下，rubber 也会冲过阈值，但耗时远小于此 → 判为甩动，
    /// 不锁定、不提示，松手直接回弹不翻页。只有慢慢拉到位的才翻。
    /// 放在翻页判定层，完全不动拉伸/回弹手感。
    static let pullMinDuration: TimeInterval = 0.35
    /// 回弹速度（格/帧）。弹簧用：加速度 = -k·位移，拉得越远弹得越快。
    private var rubberVel: CGFloat = 0
    /// 最近一次拉伸输入，用来判断「手松了」再回弹。
    private var lastRubberInput = Date.distantPast
    /// 本次拉伸的起点；rubber 归零后再次拉伸会重记。用来算「拉到位花了多久」。
    private var pullBeganAt: Date? = nil

    private(set) var target: CGFloat = 0
    private(set) var count: Int = 0
    /// 最近一次输入是不是触控板/拖动的精确像素，决定这一帧怎么跟进。
    private(set) var precise = true

    /// 最近一次滚动输入的时间。只有「手停了」才允许吸附，滚动中绝不插手。
    private var lastInput = Date.distantPast
    /// 手指/滚轮手势是否还没结束。触控板 phase=.ended 才算真的松手；
    /// 手指停在板上不动时系统不再发事件，光靠 lastInput 超时会误判成松手，
    /// 于是刚滚到的位置被吸附/回弹带回去。松手前一律不自动改动位置。
    var gestureActive = false
    /// 正在吸附到整数格：这期间 cur 走慢速缓动，不再瞬时贴合 target。
    private var settling = false

    func reset(count: Int) {
        self.count = count
        // 切页/重摆直接落在整数格，免得停手后又缓缓吸一下看着像在跳。
        target = min(max(target, 0), CGFloat(max(count - 1, 0))).rounded()
        cur = target
        settling = false
        lastInput = .distantPast
        gestureActive = false
        rubber = 0
        rubberVel = 0
        pullHeld = false
        pullHint = nil
        lastRubberInput = .distantPast
        pullBeganAt = nil
    }

    /// 调试用：直接把拨盘摆到某一格（验证滚到首/尾时的版面）。
    func seed(_ position: CGFloat) {
        guard position.isFinite else { return }
        target = min(max(position, 0), CGFloat(max(count - 1, 0))).rounded()
        cur = target
        settling = false
        lastInput = .distantPast
    }

    /// 累积目标位置。列表是有限的：滚到第一个 / 最后一个就停住。
    func nudge(_ delta: CGFloat, precise: Bool) {
        guard delta.isFinite else { return }
        self.precise = precise
        target = min(max(target + delta, 0), CGFloat(max(count - 1, 0)))
        guard target.isFinite else { target = 0; return }
        lastInput = Date()
        settling = false
    }

    /// 边界处朝外继续滚：按越界位移累加拉伸（**无上限**，拉多远算多远）。
    /// 只改 `rubber`，不碰 target/cur，所以选中项、滚动条、音效都不受影响。
    /// - Parameter delta: 以「格」为单位的越界位移，正=往尾、负=往头。
    func stretch(by delta: CGFloat) {
        guard delta.isFinite, delta != 0 else { return }
        // 新的一次拉伸（上回已回弹到 0）记下起点，用来算「拉到位花了多久」。
        if abs(rubber) < 0.001 { pullBeganAt = Date() }
        // 真·弹簧不封顶，但按阻尼打折：手指拉 1 格只计入 pullDamping 格，
        // 要拉得更远才到位，手上才有"拽住"的阻力感。清掉回弹速度，这一下"顶"是干净的。
        // 这里不按速率衰减——手感（慢拉省力、回弹幅度）保持原样，快慢只在翻页判定层区分。
        rubber += delta * Self.pullDamping
        rubberVel = 0
        lastRubberInput = Date()
    }

    /// 这次拉伸是否已经拉够了最小时长（稳稳拉，而非快速甩）。
    func pullSteady() -> Bool {
        guard let began = pullBeganAt else { return false }
        return Date().timeIntervalSince(began) >= Self.pullMinDuration
    }

    /// 拉到位：冻结在当前拉伸处，等松手。这样手指停在"到位"处不动时，
    /// 盘不会因 0.08s 输入超时自己弹回去，看着像没拉住。
    func holdPull() {
        pullHeld = true
        rubberVel = 0
        lastRubberInput = .distantPast
    }

    /// 没到位就松手：解冻，交回弹簧自由回弹。
    func releasePull() {
        pullHeld = false
        lastRubberInput = .distantPast
    }

    /// 一帧的基准时长（60Hz）。所有按帧写的系数都换算到这个基准，
    /// 帧率变了手感也不变。定时器实际跑在屏幕刷新率（见 FrameTicker）。
    private static let frame60: TimeInterval = 1.0 / 60.0

    /// 把「每帧系数」按真实 dt 换算成指数收敛系数。
    /// 原写法 `cur += delta * 0.40` 隐含稳定 60Hz：一旦帧率被事件挤到 50fps，
    /// 每帧步长还是 0.40，收敛就忽快忽慢，看着一顿一顿。
    /// 换成 1-(1-f)^(dt/frame60)，dt=1/60 时数值与原来完全相同，帧率波动时
    /// 单位时间内的收敛量恒定。dt 夹在 [0.25, 8] 帧，防后台恢复时一步跳到底。
    private static func ease(_ perFrame: CGFloat, dt: TimeInterval) -> CGFloat {
        let steps = min(max(dt / frame60, 0.25), 8)
        return 1 - pow(1 - perFrame, CGFloat(steps))
    }

    /// 按弹簧物理把橡皮筋弹回 0。手还在往外拉时不弹（靠时间戳判断），松手后才开始。
    /// 胡克定律：加速度 = -k·位移，所以拉得越远、回弹峰值速度越大（正比），弹得越猛越快。
    /// k=0.25 / 阻尼 0.55：接近临界阻尼，几乎不过冲（不抖），约 0.3s 归位。
    /// 步长按 dt 归一化，120Hz 下回弹时长和 60Hz 一致。
    /// rubber 是 @Published，改动会自己触发重绘，无需返回值。
    private func relaxRubber(dt: TimeInterval) {
        guard rubber != 0 || rubberVel != 0 else { return }
        guard !pullHeld else { return }   // 拉到位后停在原处等松手，不回弹
        // 手指还按在触控板上、只是暂时不动：这不是松手，别自己弹回去。
        // 真松手（phase=.ended/.cancelled）由控制器清掉 gestureActive 后才放行。
        guard !gestureActive else { return }
        guard Date().timeIntervalSince(lastRubberInput) > 0.08 else { return }
        let steps = min(max(dt / Self.frame60, 0.25), 8)
        let k: CGFloat = 0.25
        let damping: CGFloat = 0.55
        rubberVel = (rubberVel - k * rubber * CGFloat(steps)) * pow(damping, CGFloat(steps))
        rubber += rubberVel * CGFloat(steps)
        // 收敛阈值：位移和速度都极小才归零，免得尾部一直微微抖。
        if abs(rubber) < 0.002, abs(rubberVel) < 0.01 {
            rubber = 0
            rubberVel = 0
        }
    }

    /// 推进一次。返回 true 表示 `cur` 变了、需要重绘。
    /// - Parameter dt: 距上一次推进的真实秒数，用来把跟手速度从帧率里解耦。
    @discardableResult
    func advance(dt: TimeInterval = frame60) -> Bool {
        settleIfIdle()
        relaxRubber(dt: dt)

        let delta = target - cur
        guard delta.isFinite else {
            cur = target
            settling = false
            return true
        }
        // 吸附：平滑滑到整数格，不是瞬移。选中的药丸回到弧顶正中，
        // 和固定中心刻度、那一格刻度三者精确重合。
        if settling {
            if abs(delta) < 0.002 {
                cur = target
                settling = false
                return true
            }
            cur += delta * Self.ease(0.28, dt: dt)
            return true
        }
        if abs(delta) < 0.0005 {
            guard cur != target else { return false }
            cur = target
            return true
        }
        if precise {
            cur = target          // 触控板 / 拖动：一帧内直接对齐，1:1 跟手
        } else {
            cur += delta * Self.ease(0.40, dt: dt)   // 鼠标滚轮：短过渡，不瞬移
        }
        return true
    }

    /// 松手 0.22 秒、且 cur 已追上 target 时，把落点吸到最近的整数格。
    /// 只要还有滚动输入（含惯性收尾的零位移事件）就绝不插手，不打断手势；
    /// 手势没结束（手指还在触控板上，哪怕暂时不动）时也绝不插手——
    /// 否则刚滚到的非整数位置会被吸回上一格，看着就像「还没松手就往回弹」。
    private func settleIfIdle() {
        guard !settling else { return }
        guard !gestureActive else { return }
        guard Date().timeIntervalSince(lastInput) > 0.22 else { return }
        guard abs(target - cur) < 0.02 else { return }
        let snapped = target.rounded()
        guard abs(target - snapped) > 0.01 else { return }
        target = snapped
        settling = true
    }
}

/// 拨盘的玻璃背景开关。ObservableObject：设置面板改了，拨盘视图立刻重绘，
/// 不必重建整个 NSPanel（命中区、滚轮监听都保持不变）。
final class DialAppearance: ObservableObject {
    @Published var backdrop: Bool {
        didSet { UserDefaults.standard.set(backdrop, forKey: PrefKey.dialBackdrop) }
    }
    /// 刻度弧底下的那块液态玻璃（0.11.4 新加）。默认关：只在用户主动开时才垫，
    /// 避免跟整盘磨砂叠成两层；开了就跟药丸同款材质托住刻度。
    @Published var tickGlass: Bool {
        didSet { UserDefaults.standard.set(tickGlass, forKey: PrefKey.dialTickGlass) }
    }
    /// 页面主题色：图标预选框 / 当前页小点 / 滚动条用当前页主题色。缺省=开，
    /// 关掉全部回到原来的墨色。拨盘视图观察同一对象，关开即时生效。
    @Published var themeColor: Bool {
        didSet { UserDefaults.standard.set(themeColor, forKey: PrefKey.themeColor) }
    }
    /// 动效样式：选中药丸 / 拖放提示条共用。缺省=流光（没存过时按这个来）。
    @Published var motionStyle: MotionStyle {
        didSet { UserDefaults.standard.set(motionStyle.rawValue, forKey: PrefKey.motionStyle) }
    }
    init() {
        let defaults = UserDefaults.standard
        // 没存过 = 默认开；只有显式关掉才写 false。
        let has = defaults.object(forKey: PrefKey.dialBackdrop) != nil
        backdrop = has ? defaults.bool(forKey: PrefKey.dialBackdrop) : true
        // 刻度玻璃底：没存过 = 默认关（新功能，不动老用户的既有观感）。
        let hasTick = defaults.object(forKey: PrefKey.dialTickGlass) != nil
        tickGlass = hasTick ? defaults.bool(forKey: PrefKey.dialTickGlass) : false
        // 主题色：没存过 = 默认开。
        themeColor = defaults.object(forKey: PrefKey.themeColor) != nil
            ? defaults.bool(forKey: PrefKey.themeColor) : true
        // 动效样式：没存过 = 流光。
        motionStyle = MotionStyle(rawValue: defaults.string(forKey: PrefKey.motionStyle) ?? "")
            ?? .flow
    }

    /// 从 UserDefaults 重新载入（导入配置后调用）。直接赋值会触发 didSet 回写，
    /// 但写回的是刚读到的同一份值，无副作用。
    func reloadFromDefaults() {
        let defaults = UserDefaults.standard
        backdrop = defaults.object(forKey: PrefKey.dialBackdrop) != nil
            ? defaults.bool(forKey: PrefKey.dialBackdrop) : true
        tickGlass = defaults.object(forKey: PrefKey.dialTickGlass) != nil
            ? defaults.bool(forKey: PrefKey.dialTickGlass) : false
        themeColor = defaults.object(forKey: PrefKey.themeColor) != nil
            ? defaults.bool(forKey: PrefKey.themeColor) : true
        // 动效样式：没存过 = 流光。
        motionStyle = MotionStyle(rawValue: defaults.string(forKey: PrefKey.motionStyle) ?? "")
            ?? .flow
    }
}

/// 整盘静态背景层：隐形命中底衬 + 整盘液态玻璃。
///
/// 这一层只跟版面（metrics/layout）、外观开关、深浅色走，**完全不随滚动位置变化**。
/// 但它是整块窗口里最大、最贵的一片液态玻璃（还叠了 mask 渐变）。原先内联在
/// `RingView.content` 里，`cur` 每帧变化就会连同这层一起重建、重新提交给
/// WindowServer 合成——主线程采样几乎全空、卡顿全在合成阶段，元凶就是它。
///
/// 封成 `Equatable` 视图并在调用处加 `.equatable()`：滚动时 SwiftUI 比对参数
/// 完全相同，直接跳过本层的 body 求值与图层提交。滚动时只有真正要动的药丸、
/// 刻度、滚动条更新，合成压力骤降。参数像素级照搬原实现，视觉零变化。
private struct DialBackdrop: View, Equatable {
    let metrics: RingMetrics
    let layout: BandLayout
    let showBackdrop: Bool
    let showTickGlass: Bool
    let scheme: ColorScheme

    private var center: CGPoint { layout.center }
    private var angle: CGFloat { layout.angle }

    var body: some View {
        ZStack(alignment: .topLeading) {
            hitBand
            if showBackdrop { panelBackdrop }
            // 刻度带的弧形玻璃底：跟药丸 ChipBackdrop 同款材质，由「刻度玻璃底」
            // 开关控制（默认关）。静态层、两端渐隐，不随滚动重建。
            if showTickGlass { tickGlassBand }
        }
    }

    /// 窗口底色已经从整块矩形改成 `.clear`。但像素不能真没有——全透明像素在
    /// WindowServer 那层不参与命中，滚轮会穿透。所以沿刻度带画一条 alpha 0.008
    /// 的弧形带：看不见，但像素在，滚轮事件进得来。药丸段底衬在 `chip` 里按颗铺。
    private var hitBand: some View {
        let rIn = metrics.tickRadius - 60
        let rOut = metrics.arcRadius + metrics.chipWidth + metrics.cardPadding
        let span = metrics.tickSpan + 0.03
        let steps = 40
        let path = Path { p in
            var outer: [CGPoint] = []
            var inner: [CGPoint] = []
            outer.reserveCapacity(steps + 1)
            inner.reserveCapacity(steps + 1)
            for i in 0...steps {
                let a = angle - span + 2 * span * CGFloat(i) / CGFloat(steps)
                outer.append(CGPoint(x: center.x + cos(a) * rOut, y: center.y + sin(a) * rOut))
                inner.append(CGPoint(x: center.x + cos(a) * rIn, y: center.y + sin(a) * rIn))
            }
            p.addLines(outer + inner.reversed())
            p.closeSubpath()
        }
        return path
            .fill(Color.black.opacity(0.008))
            .allowsHitTesting(false)
    }

    /// 整盘背景：扇环比 hitBand 窄（小夭 11-29 反馈左右太宽），画成液态玻璃（macOS 26+），
    /// 两端按弧角渐隐。内边界贴刻度外侧、外边界贴最长药丸尾端；hitBand 仍保持原宽度，
    /// 不可见，滚轮命中区域不受影响。老系统退回 ultraThinMaterial。钉住活跃态。
    private var panelBackdrop: some View {
        let rIn = metrics.tickRadius - 28
        let rOut = metrics.arcRadius + metrics.chipWidth + 2
        let span = metrics.tickSpan + 0.03
        let band = ArcBandShape(center: center, angle: angle, rIn: rIn, rOut: rOut, span: span)
        let fade = LinearGradient(
            gradient: Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .white, location: 0.30),
                .init(color: .white, location: 0.70),
                .init(color: .clear, location: 1),
            ]),
            startPoint: UnitPoint(x: angle == 0 ? 0.5 : (angle == .pi ? 0.5 : 0),
                                  y: angle == 0 ? 0 : (angle == .pi ? 1 : 0.5)),
            endPoint: UnitPoint(x: angle == 0 ? 0.5 : (angle == .pi ? 0.5 : 1),
                                y: angle == 0 ? 1 : (angle == .pi ? 0 : 0.5))
        )
        return Group {
            if #available(macOS 26.0, *) {
                band.fill(.clear)
                    .glassEffect(.regular
                                    .tint(scheme == .dark ? Color.black.opacity(0.16)
                                                          : Color.white.opacity(0.10))
                                    .interactive(false),
                                 in: band)
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
            } else {
                band.fill(.ultraThinMaterial)
                    .overlay(band.fill(scheme == .dark ? Color.black.opacity(0.06)
                                                       : Color.white.opacity(0.09)))
            }
        }
        .mask(band.fill(fade))
        .allowsHitTesting(false)
    }

    /// 刻度带的弧形液态玻璃底：跟药丸 ChipBackdrop 同款玻璃。
    /// 小夭反馈：原来那条弧从顶贯到底、比药丸组长且太实；加了 blur 后边缘发雾、
    /// 跟边缘清晰的药丸不搭。现在——
    ///   1) 沿边跨度收到跟药丸可见组一致（chipSpan），高度齐平；
    ///   2) tint 压淡，靠玻璃自身的磨砂质感托底，不加 blur（边缘必须跟药丸一样干净）。
    private var tickGlassBand: some View {
        // 中心刻度最长，半宽按它算；+4pt 留边，普通刻度就落在玻璃带正中。
        let rHalf = metrics.tickLength * 1.32 * 1.7 / 2 + 4
        // 跟药丸组同高：药丸可见半角是 chipSpan，玻璃带不再铺满 tickSpan。
        let span = metrics.chipSpan
        let band = ArcBandShape(center: center, angle: angle,
                                rIn: metrics.tickRadius - rHalf,
                                rOut: metrics.tickRadius + rHalf,
                                span: span)
        // 渐变的坐标系是「整个视图」，而弧带收短后只占中间一段（span < tickSpan）。
        // 若还用 0→0.30 的老 stops，弧带端点会停在约 35% 不透明上，看着就是硬切。
        // 按药丸的淡出方式重排：沿边方向中间 60% 全实、外侧 40% 淡到 0，端点真正消失。
        let alongView: CGFloat = abs(cos(angle)) > 0.5 ? layout.size.height : layout.size.width
        let bandAlong = 2 * metrics.tickRadius * sin(span)
        let edge = min(0.35, max(0.005, (alongView - bandAlong) / 2 / alongView))
        let bandFrac = max(0, 1 - 2 * edge)
        let fadeIn = 0.4 * bandFrac
        let fade = LinearGradient(
            gradient: Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: edge),
                .init(color: .white, location: edge + fadeIn),
                .init(color: .white, location: 1 - edge - fadeIn),
                .init(color: .clear, location: 1 - edge),
                .init(color: .clear, location: 1),
            ]),
            startPoint: UnitPoint(x: angle == 0 ? 0.5 : (angle == .pi ? 0.5 : 0),
                                  y: angle == 0 ? 0 : (angle == .pi ? 1 : 0.5)),
            endPoint: UnitPoint(x: angle == 0 ? 0.5 : (angle == .pi ? 0.5 : 1),
                                y: angle == 0 ? 1 : (angle == .pi ? 0 : 0.5))
        )
        return Group {
            if #available(macOS 26.0, *) {
                // tint 压到药丸的一半上下：只托底、不抢眼。
                band.fill(.clear)
                    .glassEffect(.regular
                                    .tint(scheme == .dark ? Color.black.opacity(0.22)
                                                          : Color.white.opacity(0.14))
                                    .interactive(false),
                                 in: band)
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
            } else {
                band.fill(.ultraThinMaterial)
                    .overlay(band.fill(scheme == .dark ? Color.black.opacity(0.20)
                                                       : Color.white.opacity(0.28)))
            }
        }
        .mask(band.fill(fade))
        .allowsHitTesting(false)
    }
}

struct RingView: View {
    /// 玻璃背景开关，由设置面板的「通用」页写入。
    @ObservedObject var dialAppearance: DialAppearance
    /// 拖动换边状态：dragging 时把整盘内容换成单个页面提示药丸。
    @ObservedObject var drag: DragState
    let items: [RingItem]
    /// 用户自定义的拨盘显示名（bundle id → 短名）。只影响拨盘，不动 app 真名。
    let customNames: [String: String]
    let metrics: RingMetrics
    let layout: BandLayout
    let cur: CGFloat
    /// 橡皮筋拉伸量（格）：滚到头/尾还朝外滚时整盘沿弧多滑出去的那一点。
    let rubber: CGFloat
    /// 下拉刷新式提示文案，nil=不显示。拉到边界外由控制器按到位状态写。
    let pullHint: String?
    let appeared: Bool
    /// 滚动位置条是否可见：不滚动时隐藏，滚动时淡入。
    let barVisible: Bool
    /// 切页过渡：整层的不透明度与沿屏幕边方向的位移。
    let contentOpacity: Double
    let shift: CGFloat
    let pageIndex: Int
    let pageCount: Int
    let onLaunch: (RingItem) -> Void
    let onPickPage: (Int) -> Void
    /// 当前页是「最近使用」时，空页提示换成「还没有使用记录」，不给去设置的按钮。
    let isRecentPage: Bool
    /// 当前页是「常用」时同理。
    let isFrequentPage: Bool
    /// 当前页是文件夹页：空提示改成「文件夹是空的」，不给去设置按钮。
    let isFolderPage: Bool
    /// 当前页是文件收藏页：空提示改成「拖文件进来」。
    let isFilePage: Bool
    /// 文件夹页正停在收纳盘顶层（而非某个文件夹内部）。
    let folderAtTop: Bool
    /// 文件拖放悬停时命中的药丸序号，高亮成落点目标；nil = 没有。
    let dropTargetIndex: Int?
    /// 混合页上有东西正拖进来：盘上只显示「添加文件」提示卡。
    let dropHovering: Bool
    /// 拨盘内搜索态：显示搜索框（文字 + 光标），盘上是过滤结果。
    let searchActive: Bool
    let searchText: String
    let searchHint: String
    /// 空状态下点「去设置添加」用——打开设置面板。
    let onOpenSettings: () -> Void
    /// 混合页提示卡片点击：打开文件/文件夹选择器。
    let onAddFiles: () -> Void

    private var center: CGPoint { layout.center }
    private var angle: CGFloat { layout.angle }

    /// 视点的槽位坐标：`cur` 在两端会被夹住，夹住的那一截就是整盘外滑的量。
    ///
    /// 拨盘是有限的，选中项如果永远钉在弧顶，滚到第一个就是「中间一颗、
    /// 下面 4 颗、上面空 4 格」，滚到最后一个反过来。所以到端头时让整盘
    /// （药丸 + 指针一起）往外滑几格，选中那颗就贴到弧的端头上，两头不空。
    private var focusPosition: CGFloat {
        let last = CGFloat(items.count - 1)
        // 药丸比可见槽位还少时居中最匀，硬贴边反而一边死空。
        guard last > metrics.edgePad * 2 else { return cur + rubber }
        // rubber 是纯视觉拉伸：整盘沿弧多滑出去一点，但不改变谁被选中（选中仍看 cur）。
        return min(max(cur, metrics.edgePad), last - metrics.edgePad) + rubber
    }

    @Environment(\.colorScheme) private var scheme

    /// 跟着系统外观走的墨色：深色模式白、浅色模式黑。
    private var ink: Color { scheme == .dark ? .white : .black }

    /// 反色描边：墨色融进背景时（黑刻度压在深色湖水上、白刻度压在浅色雪地上）
    /// 这圈淡边把轮廓勾出来。深浅各取反色，两端都保证看得清。
    private var edge: Color { scheme == .dark ? .black : .white }

    /// 刻度和滚动条共用的一根线的规格，保证两者长度、粗细完全一致。
    /// 刻度自身只有「每 3 根的长刻度」会额外粗到 3.9，那是刻度的强调，不参与对齐。
    private var tickLineLength: CGFloat { metrics.tickLength * 1.32 }
    private var tickLineWeight: CGFloat { 3.1 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if drag.dragging {
                // 拖动换边：刻度、App 药丸、滚动条全部隐藏，只留「页面按钮」本身——
                // 也就是那块页码圆点条。它钉在窗口贴边那一侧的原位（dotsAnchor）；
                // 窗口整体跟着鼠标平移，而鼠标正是按在页码条上拿起的，所以页码条
                // 始终压在鼠标底下、和手在一起，不会像旧版页名药丸那样飘在窗口中心
                // 离手老远。松手落位后切回正常盘面。
                pageDots
            } else {
                // 盘的内容单独一层：切页时整层淡出/位移，页点留在原地不动
                // （它是位置指示，跟着一起滑走会看着像也换页了）。
                content
                    .opacity(contentOpacity)
                    .offset(shiftSize)
                pageDots
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .opacity(appeared ? 1 : 0)
        .scaleEffect(appeared ? 1 : 0.94, anchor: .center)
        .animation(.easeOut(duration: 0.16), value: appeared)
    }

    private var content: some View {
        ZStack(alignment: .topLeading) {
            // 隐形底衬 + 整盘玻璃底：这两层完全不随滚动变化（只跟版面/外观走）。
            // 单独封成 Equatable 视图并用 .equatable() 包装，滚动时 cur 逐帧变化
            // 触发 RingView 重建，SwiftUI 比对后直接跳过这一层——那片最大、最贵的
            // 液态玻璃（带 mask 渐变）不再每帧重新提交给 WindowServer 合成。
            // 这是滚动流畅度的关键：滚动时只有药丸/刻度/滚动条这些真正要动的层更新。
            DialBackdrop(metrics: metrics,
                         layout: layout,
                         showBackdrop: dialAppearance.backdrop,
                         showTickGlass: dialAppearance.tickGlass,
                         scheme: scheme)
                .equatable()
            // 滚动条压在窗口最边上，得先画，否则会盖住药丸。
            scrollBar
            ticks
            // 药丸照常显示；文件拖入时盘上临时摆的「添加文件」落点也是一颗普通药丸。
            chips
            // 搜索态：在弧顶盖一块输入框，显示已输入的文字 + 闪烁光标。
            if searchActive { searchBox }
            // 空页时在药丸该在的位置画一行引导（不再有拖入提示卡）。
            emptyHint
            // 下拉刷新式翻页提示：贴着被拉出的那一端，拉够变「松开翻页」。
            pullHintView
        }
    }

    /// 下拉刷新式提示：到位时在弧上显示「松开翻页」。
    /// 位置往弧中央收，文字调淡、去加粗、轻微模糊。
    @ViewBuilder
    private var pullHintView: some View {
        if let text = pullHint {
            let dir: CGFloat = rubber >= 0 ? 1 : -1
            let a = layout.arcAngle(for: dir * metrics.chipSpan * 0.5)
            let p = arcPoint(a)
            // 往屏幕内挪一点，别压在弧边上。
            let inset: CGFloat = 34
            let cx: CGFloat = layout.edge == .left ? p.x + inset
                            : layout.edge == .right ? p.x - inset : p.x
            let cy: CGFloat = layout.edge == .bottom ? p.y - inset
                            : layout.edge == .top ? p.y + inset : p.y
            Text(text)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(ink.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
                .blur(radius: 0.6)
                .position(x: cx, y: cy)
                .allowsHitTesting(false)
        }
    }

    /// 搜索态输入框：盖在弧顶那颗药丸的位置，放大镜 + 已输入文字 + 闪烁光标。
    /// 跟药丸同款玻璃底、同款贴弧旋转，看着像「把第一颗药丸拉成了输入框」。
    /// 搜索框弧顶中心位置 + 贴弧旋转（贴左右往屏幕内挪半个身位，跟药丸一致）。
    private func searchBoxPlacement() -> (CGPoint, Angle) {
        let p = arcPoint(angle)
        let w = metrics.chipWidth
        let pos: CGPoint
        switch layout.edge {
        case .left:  pos = CGPoint(x: p.x + w / 2, y: p.y)
        case .right: pos = CGPoint(x: p.x - w / 2, y: p.y)
        case .top, .bottom: pos = p
        }
        let rotation: Angle = layout.edge == .top ? .degrees(90)
                            : layout.edge == .bottom ? .degrees(-90) : .zero
        return (pos, rotation)
    }

    @ViewBuilder
    private var searchBox: some View {
        let placement = searchBoxPlacement()
        let pos = placement.0
        let rotation = placement.1
        let w = metrics.chipWidth
        let h = metrics.chipHeight
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink.opacity(0.75))
            if searchText.isEmpty {
                Text(searchHint)
                    .font(.system(size: 14.5))
                    .foregroundStyle(ink.opacity(0.45))
            } else {
                Text(searchText)
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            // 闪烁光标：用 timeline 驱动，只在此视图存活时跑。
            SearchCursor()
                .frame(width: 1.5, height: 16)
                .foregroundStyle(Color.accentColor)
            Spacer(minLength: 0)
        }
        .padding(.leading, chipIconInset + 2)
        .padding(.trailing, 10)
        .frame(width: w, height: h)
        .background { ChipBackdrop(radius: metrics.chipRadius) }
        .overlay {
            RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 2)
        }
        .rotationEffect(rotation)
        .position(pos)
        .allowsHitTesting(false)
    }

    /// 空页提示：始终保底一页，所以当这页没勾任何 app 时，在药丸该在的位置
    /// 画一行字 + 按钮，点一下打开设置的「面板」页去勾选 app。刻度是盘的一部分照常画。
    /// 文字块和 app 药丸用同一套玻璃底（ChipBackdrop），不直接浮在空里。
    @ViewBuilder
    private var emptyHint: some View {
        if items.isEmpty {
            let p = arcPoint(angle)
            // 贴左/右时把提示卡片放到 app 药丸那条中线上（弧点往里半颗药丸宽），
            // 避开外侧的刻度带；贴上下时仍用原来的小幅内移。
            let inset: CGFloat = (layout.edge == .left || layout.edge == .right)
                ? metrics.chipWidth / 2 : 26
            let cx: CGFloat = layout.edge == .left ? p.x + inset
                            : layout.edge == .right ? p.x - inset : p.x
            let cy: CGFloat = layout.edge == .bottom ? p.y - inset
                            : layout.edge == .top ? p.y + inset : p.y
            VStack(spacing: 8) {
                if searchActive {
                    Text("没有匹配的 App")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(0.9))
                } else if isFolderPage {
                    Text(folderAtTop ? "还没有添加文件夹" : "这个文件夹是空的")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(0.9))
                    if folderAtTop {
                        Text("拖文件夹到拨盘上，或点下面的按钮")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(ink.opacity(0.62))
                            .multilineTextAlignment(.center)
                    }
                } else if isFilePage {
                    // 常驻「添加文件」入口已去掉：直接把文件 / 文件夹拖到拨盘上即可收录。
                    Text("还没有文件")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(0.9))
                    Text("把文件或文件夹拖到这里")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(ink.opacity(0.62))
                        .multilineTextAlignment(.center)
                } else if isRecentPage || isFrequentPage {
                    Text("还没有使用记录")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(0.9))
                } else {
                    Text("这页还没有 app")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(0.9))
                    Button { onOpenSettings() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("点击添加 app")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color.blue))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            // 贴左/右时文字横向展开；贴上下时给够宽，别挤成竖排。
            // 和普通空页提示卡同宽，两页视觉一致。
            .frame(width: 170)
            .background { ChipBackdrop(radius: metrics.chipRadius) }
            .overlay {
                RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                    .strokeBorder(ink.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.14), radius: 12, y: 4)
            .position(x: cx, y: cy)
        }
    }

    /// 切页位移：贴在左右两侧时沿屏幕边（竖直）走，贴上下时横向走。
    private var shiftSize: CGSize {
        switch layout.edge {
        case .left, .right: return CGSize(width: 0, height: shift)
        case .bottom, .top: return CGSize(width: shift, height: 0)
        }
    }

    // MARK: 页指示

    /// 几个小圆点，竖着排在贴屏幕边的那条空档里（窗口靠边一侧有 `apexInset`
    /// 那么宽的透明区，正好用）。页多于 5 个就换成「2/7」的文字，免得排不下。
    ///
    /// 底下垫一条和 app 药丸同款的液态玻璃竖条：几个点直接浮在空里太散，
    /// 有了底板才像一块页码牌，材质也跟药丸是同一套。
    private var pageDots: some View {
        // 同一块页码条也用在「拖文件时先显示的落点指示」上（DropGuide），
        // 抽成独立视图，免得两处外观各写一份以后调样式跑偏。
        PageDotsView(pageCount: pageCount,
                     pageIndex: pageIndex,
                     vertical: layout.edge == .left || layout.edge == .right,
                     themeColor: dialAppearance.themeColor,
                     onPick: onPickPage)
            .position(dotsAnchor)
    }

    private var dotsAnchor: CGPoint {
        let inset = metrics.cardInset + 8
        switch layout.edge {
        case .left: return CGPoint(x: inset, y: layout.size.height / 2)
        case .right: return CGPoint(x: layout.size.width - inset, y: layout.size.height / 2)
        case .bottom: return CGPoint(x: layout.size.width / 2, y: layout.size.height - inset)
        case .top: return CGPoint(x: layout.size.width / 2, y: inset)
        }
    }

    // MARK: 刻度

    private var ticks: some View {
        let rt = metrics.tickRadius
        // 整盘跟着拨盘转过的角。刻度是刻在盘上的，所以永远铺满整个可见扇区，
        // 只在两端进出——不能像固定序号那样整片滑出可视范围后全部消失。
        // rubber 让整盘沿弧多转出去一点（橡皮筋），和药丸的 focusPosition 同步。
        let dial = -(cur + rubber) * metrics.chipStep
        let step = metrics.tickStep
        let half = metrics.tickSpan
        let count = Int(ceil(half / step)) + 2
        // 用「刻度序号」定位：rel = i*step + dial，序号随盘连续移动，
        // 长刻度的身份也跟着刻度走，不会在换序号时闪。
        let base = Int((-dial / step).rounded())

        return ZStack(alignment: .topLeading) {
            ForEach((base - count)...(base + count), id: \.self) { i in
                let rel = CGFloat(i) * step + dial
                if abs(rel) <= half {
                    let a = layout.arcAngle(for: rel)
                    let t = abs(rel) / half
                    let dim = 1 - t * t
                    // 端头虚化，跟药丸同一套：内侧 60% 原样，最外 40% 按 1.6 次
                    // 幂渐隐到 0。不然一列实线一直顶到扇区尽头，比药丸还抢眼。
                    let tail = max(0, (t - 0.6) / 0.4)
                    let vis = pow(1 - tail, 1.6)
                    // 浅色模式下是黑刻度压在亮底上，同样的透明度会比深色模式
                    // 显得淡一截，最外侧那几根几乎只剩一层灰。所以浅色模式
                    // 起点抬到 0.75、衰减放缓，最深那根直接到实黑。
                    let base: Double = scheme == .dark ? 0.42 : 0.75
                    let gain: Double = scheme == .dark ? 0.48 : 0.25
                    // 长度/粗细都读共享常量，滚动条读同一组，保证规格一致。
                    // 长刻度 3.9 只是刻度自身的强调；原来 16×2.4 在 Retina 上偏细碎。
                    let w = tickLineLength * (0.88 + 0.12 * dim)
                    let h = abs(i) % 3 == 0 ? 3.9 : tickLineWeight
                    // 墨色刻度 + 一圈很淡的反色描边：浅雪山/深湖水这种混搭壁纸上，
                    // 纯黑刻度在深色区域会融进去，白边把轮廓勾出来（深色模式反过来）。
                    // 描边透明度乘 vis，跟刻度一起在两端渐隐，不会突然冒出一圈边。
                    let bodyAlpha = (base + gain * dim) * vis
                    Capsule()
                        .fill(ink.opacity(bodyAlpha))
                        .overlay(
                            Capsule()
                                .stroke(edge.opacity(bodyAlpha * 0.55), lineWidth: 0.9)
                        )
                        .frame(width: w, height: h)
                        .rotationEffect(.radians(a))
                        .position(x: center.x + cos(a) * rt, y: center.y + sin(a) * rt)
                }
            }
            // 固定中心刻度：永远停在弧顶正中（rel=0），不跟着 dial 转。
            // 动态刻度经过正中时会与它重合，但同色同材质，叠加后只是更实一点，
            // 不会像两根错位的线。比普通刻度长、用长刻度的粗细，作稳定的中心标记。
            Capsule()
                .fill(ink.opacity(scheme == .dark ? 0.9 : 1.0))
                .overlay(
                    Capsule()
                        .stroke(edge.opacity(scheme == .dark ? 0.5 : 0.55), lineWidth: 0.9)
                )
                .frame(width: tickLineLength * 1.7, height: 3.9)
                .rotationEffect(.radians(angle))
                .position(x: center.x + cos(angle) * rt, y: center.y + sin(angle) * rt)
        }
        .allowsHitTesting(false)
    }

    // MARK: 图标

    private var chips: some View {
        let half = metrics.chipSpan
        let fade = metrics.chipFade
        let step = metrics.chipStep
        let focus = focusPosition
        let reach = Int(ceil(half / step)) + 1
        let low = max(0, Int(floor(focus)) - reach)
        let high = min(items.count - 1, Int(ceil(focus)) + reach)

        return ZStack(alignment: .topLeading) {
            if low <= high {
                ForEach(low...high, id: \.self) { idx in
                    let rel = (CGFloat(idx) - focus) * step
                    let ratio = abs(rel)
                    if ratio < half {
                        let tail = max(0, (ratio - fade) / max(half - fade, 0.0001))
                        // 选中 = 离 `cur` 最近的那颗。不能按「谁在弧顶」来判：
                        // 滚到两端时弧顶那颗已经不是选中的了。
                        let selected = abs(CGFloat(idx) - cur) < 0.5
                        // 滚到端头时选中那颗正好落在淡出区里，会淡成一块灰片。
                        // 它是当前要启动的那一颗，永远不许淡。
                        let vis = selected ? 1 : (ratio <= fade ? 1 : pow(1 - tail, 1.6))
                        chip(item: items[idx], rel: rel, vis: vis,
                             isSelected: selected, isDropTarget: dropTargetIndex == idx)
                    }
                }
            }
        }
    }

    /// 药丸贴弧线的点：弧心 + 半径 × 方向。
    private func arcPoint(_ a: CGFloat) -> CGPoint {
        CGPoint(x: center.x + cos(a) * metrics.arcRadius,
                y: center.y + sin(a) * metrics.arcRadius)
    }

    /// 药丸宽度按名字长度算，长短不一才像视频里那样参差。
    ///
    /// 量宽度必须用**实际渲染的字号 + 字重**：文字是 14.5pt，选中项是 medium。
    /// 早先用 15.2 + 宽余量兜底，结果每个药丸右端都多空一截，白占地方。
    private func chipWidth(for name: String) -> CGFloat {
        // 宽度同时吃「字号」和「当前尺寸档」：只按名字缓存的话，切小/中/大之后
        // 高度缩放了、宽度还是旧档的值，药丸比例会变形。key 里带上尺寸参数。
        let key = ChipWidthCache.Key(name: name,
                                     minWidth: metrics.chipMinWidth,
                                     maxWidth: metrics.chipWidth,
                                     height: metrics.chipHeight)
        if let cached = ChipWidthCache.shared.widths[key] { return cached }
        let font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        let text = (name as NSString).size(withAttributes: [.font: font]).width
        // 左边距 + 圆标 + **两个** HStack 间距 10×2 + 右边距 12，再留 2pt 抗锯齿余量。
        // 注意 Spacer 前也有一个 spacing，只算一个 10 会少 10pt → 名字被压成省略号。
        let leftPad = chipIconInset
        let chrome = leftPad + chipIconSize + 10 + 10 + 12
        let width = min(max(text + chrome + 2, metrics.chipMinWidth), metrics.chipWidth)
        ChipWidthCache.shared.widths[key] = width
        return width
    }

    /// 四种「新增入口」共用的符号：文件夹用 folder.badge.plus，文件用 doc.badge.plus，
    /// 纯「添加」已有的都用 plus。放在这里免得 switch 里堆三元表达式。
    private func actionIcon(for kind: RingItem.Kind) -> String {
        switch kind {
        case .newFolder: return "folder.badge.plus"
        case .newFile: return "doc.badge.plus"
        default: return "plus"
        }
    }

    /// 图标上下各留的空隙。左边距取同一个值，图标圆心才会跟药丸端部的
    /// 那段圆弧同心 —— 两条弧同心、半径只差这一圈，看起来才是「同一套弧度」。
    private var chipIconInset: CGFloat { 3.5 }
    /// 图标直径：顶到离药丸上下边只剩 `chipIconInset`。
    private var chipIconSize: CGFloat { metrics.chipHeight - chipIconInset * 2 }

    /// 药丸左边那枚图标：按 Apple Watch 列表的样子——满幅圆形、没有方角。
    ///
    /// app 用真实系统图标（裁圆法见下）；文件夹页的条目不用系统图标——圆角方形
    /// 塞进圆里只剩一块没辨识度的蓝色块——改为按类型自绘：彩色渐变圆底 + 符号，
    /// 颜色按路径 hash 生成，每颗天然不同。返回上级用独立的深灰箭头。
    @ViewBuilder
    private func chipIcon(_ item: RingItem, size: CGFloat, isSelected: Bool) -> some View {
        ZStack {
            switch item.kind {
            case .goUp:
                Circle()
                    .fill(Color.secondary.opacity(0.22))
                Image(systemName: "arrow.up")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.9))
            case .addFolder, .newFolder, .addFile, .newFile:
                Circle()
                    .fill(LinearGradient(colors: itemIconColors(item),
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: actionIcon(for: item.kind))
                    .font(.system(size: size * (item.kind == .newFolder || item.kind == .newFile ? 0.44 : 0.5), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.97))
            case .folder, .file:
                Circle()
                    .fill(LinearGradient(colors: itemIconColors(item),
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: item.kind == .folder ? "folder.fill" : fileGlyph(for: item))
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white.opacity(0.97))
            case .appPage:
                // 页落点药丸：用「一叠 app」的图标，跟文件夹/文件的自绘圆底同款。
                Circle()
                    .fill(LinearGradient(colors: itemIconColors(item),
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white.opacity(0.97))
            case .search:
                // 搜索入口：蓝色渐变圆底 + 放大镜，跟其它虚拟入口同款。
                Circle()
                    .fill(LinearGradient(colors: [Color.blue, Color.cyan],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: "magnifyingglass")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.97))
            case .app:
                if let icon = item.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        // 1.26 = 1 / 0.805：Big Sur 图标画布留白约 19.5%，
                        // 放大到图标的直边刚好越过圆形边界，裁完才是满幅圆。
                        .frame(width: size * 1.26, height: size * 1.26)
                } else {
                    Circle()
                        .fill(LinearGradient(colors: [item.color, item.deepColor],
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                    Text(item.glyph)
                        .font(.system(size: size * 0.47, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.96))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            if isSelected {
                // 预选框：套在圆形图标外沿的那圈环，用当前页主题色，跟页码点、滚动条同色；
                // 关掉主题色则回墨环。放在 clipShape 之后，环画在图标边界上，不被裁掉。
                let ring: Color = dialAppearance.themeColor
                    ? PagePalette.color(for: pageIndex, scheme: scheme) : ink.opacity(0.9)
                Circle()
                    .strokeBorder(ring, lineWidth: 2.2)
            } else {
                Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            }
        }
    }

    /// 文件夹页自绘图标的渐变色：跟 app 兜底图标共用 Apple 强调色板，
    /// 颜色鲜明、相邻条目也容易区分（见 AccentPalette）。
    private func itemIconColors(_ item: RingItem) -> [Color] {
        let pair = AccentPalette.pair(for: item.hue)
        return [pair.0, pair.1]
    }

    /// 文件按扩展名选一个贴切的符号；纯文本 / 未知类型用 doc.fill。
    private func fileGlyph(for item: RingItem) -> String {
        switch item.url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "heic", "webp", "tiff", "bmp", "svg":
            return "photo.fill"
        case "mp4", "mov", "avi", "mkv", "m4v":
            return "video.fill"
        case "mp3", "wav", "aac", "flac", "m4a", "aiff":
            return "music.note"
        case "zip", "tar", "gz", "bz2", "xz", "7z", "rar":
            return "archivebox.fill"
        case "swift", "py", "js", "ts", "json", "html", "css", "sh", "md", "txt", "log", "yml", "yaml":
            return "doc.text.fill"
        default:
            return "doc.fill"
        }
    }

    private func chip(item: RingItem, rel: CGFloat, vis: CGFloat, isSelected: Bool,
                      isDropTarget: Bool = false) -> some View {
        let a = layout.arcAngle(for: rel)
        let p = arcPoint(a)
        // 用拨盘显示名（有短名就用短名）算宽度，药丸才会跟着变短。
        let shownName = customNames[item.id] ?? item.name
        let w = chipWidth(for: shownName)
        let h = metrics.chipHeight

        // 贴左/右边时药丸水平、整颗沿法线往屏幕内挪半个身位；
        // 贴上/下边时弧点是沿水平方向以 chipPitch 排开的，药丸必须转 90° 竖起来，
        // 否则 178pt 的横宽按 46pt 间距排会严重重叠。旋转后中心正好落在弧点。
        let pos: CGPoint
        switch layout.edge {
        case .left: pos = CGPoint(x: p.x + w / 2, y: p.y)
        case .right: pos = CGPoint(x: p.x - w / 2, y: p.y)
        case .bottom, .top: pos = p
        }
        let chipRotation: Angle = layout.edge == .top ? .degrees(90)
                                : layout.edge == .bottom ? .degrees(-90) : .zero

        return ZStack {
            // 药丸这一段的隐形底衬（见 hitBand 注释）：比药丸略大，
            // 高度取「相邻两颗的间距」而不是药丸高度，正好把 3.4pt 的缝也盖住，
            // 滚轮在缝里不会漏到桌面上。alpha 0.008，看不见。
            RoundedRectangle(cornerRadius: metrics.chipRadius + 3, style: .continuous)
                .fill(Color.black.opacity(0.008))
                .frame(width: w + 10, height: metrics.chipPitch + 4)

            Button {
                onLaunch(item)
            } label: {
                HStack(spacing: 10) {
                    chipIcon(item, size: chipIconSize, isSelected: isSelected)

                    Text(shownName)
                        .font(.system(size: 14.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(ink.opacity(isSelected ? 1 : 0.82))
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .padding(.leading, chipIconInset)
                .padding(.trailing, 12)
                .frame(width: w, height: h)
                // 图标药丸的玻璃底：用户要求这个面板永远存在、不能关，
                // 所以不受 dialAppearance.backdrop 控制；开关只管整盘那圈磨砂。
                .background { ChipBackdrop(radius: metrics.chipRadius) }
                .overlay {
                    if isDropTarget {
                        // 文件正悬停在这一颗上：蓝色实环 + 淡蓝底，明确「松手存进这里」。
                        RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                            .fill(Color.accentColor.opacity(0.28))
                        RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2.6)
                    }
                    // 选中态只由图标外沿那圈预选框表示，药丸本体不再加框。
                }
            }
            .buttonStyle(.plain)
            // 点过药丸后系统会给 Button 留键盘焦点圈（蓝色粗框），
            // 拨盘是纯鼠标/触控板交互，这圈除了碍眼没有任何提示价值。
            .focusEffectDisabled()
            .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.14), radius: 12, y: 4)
            .environment(\.layoutDirection, layout.edge == .right ? .rightToLeft : .leftToRight)
            .scaleEffect(isSelected ? 1.02 : 0.98)
            .opacity(vis)
            // 选中的药丸做动效（不改大小）：跟全局开关走呼吸或流光。
            // 浅色模式主题色开=当前页饱和深色彩光、关=墨色光；深色开=亮色光、关=白光。
            .modifier(ChipMotionModifier(active: isSelected,
                                         radius: metrics.chipRadius,
                                         style: dialAppearance.motionStyle,
                                         light: dialAppearance.themeColor
                                            ? PagePalette.color(for: pageIndex, scheme: scheme)
                                            : Color.white,
                                         themeOn: dialAppearance.themeColor))
        }
        .rotationEffect(chipRotation)
        .position(pos)
        .zIndex(Double(100 - abs(rel) / max(metrics.chipSpan, 0.001) * 100))
    }

    // MARK: 滚动位置条

    /// 一条沿着刻度弧内侧走的小弧线，跟着刻度带一起弯——不能是直竖线，
    /// 否则窗口一高，两端就戳到弧的上下外面去了。
    private var scrollBar: some View {
        let total = max(items.count, 1)
        let span = metrics.tickSpan
        // 位置条不跑整条刻度带：只在中间 60% 的弧上往来，两头留空。
        // 跑满全程时，它从扇区一端滑到另一端，像条跟着刻度走的长线，
        // 反而比刻度还抢眼；收进中段才像「一段指示」。
        let travel: CGFloat = 0.60
        let tSpan = span * travel
        // 居中放在刻度外沿与 app 药丸内侧的正中：三档尺寸都自动居中，不写死偏移。
        // 刻度外沿 = tickRadius + tickLength/2，药丸内侧 = arcRadius。
        let rBar = (metrics.tickRadius + metrics.tickLength / 2 + metrics.arcRadius) / 2
        let progress = min(max(cur / CGFloat(max(total - 1, 1)), 0), 1)
        // 长度 / 粗细只比刻度多一点点：完全等长等粗时，位置条会混进刻度带里
        // 认不出来。长度 ×1.25、线宽 +0.4 都是轻微区分，不回到早先 34pt/4 那么抢眼。
        // 不再按「可见几颗 / 总数」伸缩，长度固定。
        let barLength = tickLineLength * 1.25
        let lw = tickLineWeight + 0.4
        // .round 圆头两端各多伸 lw/2，减掉才是想要的视觉长度。
        let barArcLength = max(barLength - lw, 1)
        let frac = min(1, barArcLength / max(rBar * 2 * tSpan, 1))
        let from = progress * (1 - frac)
        // 颜色用当前页的主题色（关掉主题色开关则回墨色），跟页码点、预选框三处同规则；
        // 底下垫一圈淡反色描边，免得它压在深色背景上时整条融进去。

        // 自己采样画弧：addArc 的 clockwise 在 SwiftUI 坐标系里容易搞反方向，
        // 采样能保证起点一定在弧的上端（progress = 0）。
        let arc = Path { p in
            let steps = 48
            var points: [CGPoint] = []
            points.reserveCapacity(steps + 1)
            for i in 0...steps {
                let offset = -tSpan + 2 * tSpan * CGFloat(i) / CGFloat(steps)
                let a = layout.arcAngle(for: offset)
                points.append(CGPoint(x: center.x + cos(a) * rBar,
                                      y: center.y + sin(a) * rBar))
            }
            p.addLines(points)
        }

        // 整条一次 stroke，圆头收尾：底下垫一条略粗的淡反色线当描边，
        // 再压墨色主线，深色背景上也有轮廓。
        let seg = arc.trim(from: from, to: min(from + frac, 1))
        let style = StrokeStyle(lineWidth: lw, lineCap: .round)
        let edgeStyle = StrokeStyle(lineWidth: lw + 1.8, lineCap: .round)
        let barColor: Color = dialAppearance.themeColor
            ? PagePalette.color(for: pageIndex, scheme: scheme) : ink.opacity(0.9)
        return ZStack {
            seg.stroke(edge.opacity(0.5), style: edgeStyle)
            seg.stroke(barColor, style: style)
        }
            .opacity(barVisible ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: barVisible)
            .allowsHitTesting(false)
    }
}

/// 页码圆点条：拨盘里显示的那块玻璃小牌，同时也是拖文件时提前显示的落点指示。
/// 两处共用同一个视图，保证「先看到点、再展开面板」时外观严丝合缝。
struct PageDotsView: View {
    let pageCount: Int
    let pageIndex: Int
    /// 贴左右时竖排、贴上下时横排，跟 BandLayout 一致。
    let vertical: Bool
    /// 当前页小点是否用主题色；关掉则回墨点。拨盘和落点提示同一开关。
    var themeColor: Bool = true
    /// 面板里点圆点可以切页；落点指示窗口忽略鼠标，传 nil 即可。
    var onPick: ((Int) -> Void)? = nil
    /// 拖文件时屏幕边那个提前提示条专用：让**整块玻璃背板**做动效，
    /// 便于用户在别的窗口拖动时一眼发现「落点在边缘这条线上」。
    /// 注意不是让某一颗小点动——里面的圆点保持静态，动效盖住整块。
    /// 拨盘里不传、保持静态（拨盘的动效由选中药丸自己负责）。
    var guideMotion = false
    /// 动效样式：跟选中药丸共用同一个全局开关。
    var motionStyle: MotionStyle = .flow

    @Environment(\.colorScheme) private var scheme
    private var ink: Color { scheme == .dark ? .white : .black }

    var body: some View {
        if pageCount > 1 {
            Group {
                if pageCount <= 5 {
                    if vertical {
                        VStack(spacing: 0) {
                            ForEach(0..<pageCount, id: \.self) { pageDot($0) }
                        }
                    } else {
                        HStack(spacing: 0) {
                            ForEach(0..<pageCount, id: \.self) { pageDot($0) }
                        }
                    }
                } else {
                    Text("\(min(pageIndex + 1, pageCount))/\(pageCount)")
                        .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(themeColor
                            ? PagePalette.color(for: pageIndex, scheme: scheme)
                            : ink.opacity(0.72))
                        .frame(width: vertical ? 18 : 28, height: vertical ? 28 : 18)
                }
            }
            // 竖条要做成「一条线」，窄边只给 4：条宽 = 点的横向 frame 10 + 8 = 18，
            // 圆角取半宽 9，正好是一条圆头胶囊。
            .padding(vertical ? EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4)
                              : EdgeInsets(top: 4, leading: 3, bottom: 4, trailing: 3))
            // 页码条玻璃底：图标面板的一部分，始终保留，不受整盘背景开关影响。
            .background { ChipBackdrop(radius: 9, tintScale: 0.55) }
            .overlay {
                // 一圈极淡的静态描边，跟拨盘里的页码条完全同款。
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(ink.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.14 : 0.08), radius: 5, y: 2)
            // 拖动提前提示条：整块跟着全局开关走呼吸或流光（不是某一颗点）。
            // 流光配色跟药丸那套一致：浅色开=彩光/关=墨光，深色开=亮光/关=白光。
            .modifier(ChipMotionModifier(active: guideMotion,
                                         radius: 9,
                                         style: motionStyle,
                                         light: themeColor
                                            ? PagePalette.color(for: pageIndex, scheme: scheme)
                                            : Color.white,
                                         themeOn: themeColor))
            .animation(.easeOut(duration: 0.16), value: pageCount)
        }
    }

    private func pageDot(_ index: Int) -> some View {
        let active = index == pageIndex
        // 不用 Button：macOS 的 Button 自带最小高度，会把 VStack 的间距撑成一宽一窄。
        // 圆圈 + tap 手势，尺寸完全由 frame 决定。
        // 点本身 5.5pt，外面 10×11 的点击区：横向只留 10（条就那么宽），
        // 纵向 11 让三颗排开后有 5.5pt 的视觉间隙。
        // 只有当前页那颗用主题色（跟图标预选框、滚动条同色），其余页回到墨点不上色。
        // 当前页实心稍大，位置一眼可见。小点保持静态——不做缩放呼吸。
        // 拖动提前提示条里的动效交给整块背板（guideMotion + ChipMotionModifier），
        // 跟这里的圆点无关；拨盘里的动效由选中药丸自己负责。
        let fill: Color = active
            ? (themeColor ? PagePalette.color(for: index, scheme: scheme) : ink.opacity(0.9))
            : ink.opacity(0.42)
        return Circle()
            .fill(fill)
            .frame(width: 5.5, height: 5.5)
            .scaleEffect(active ? 1.14 : 1)
            .frame(width: 10, height: 11)
            .contentShape(Rectangle())
            .onTapGesture { onPick?(index) }
    }
}

/// 沿拨盘弧线的一圈扇环，给整盘背景的液态玻璃当 Shape 用（`.glassEffect(in:)` 只吃 Shape）。
/// 直接铺在窗口坐标里，不跟着 rect 缩放。
private struct ArcBandShape: Shape {
    let center: CGPoint
    let angle: CGFloat
    let rIn: CGFloat
    let rOut: CGFloat
    let span: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let steps = 40
        var outer: [CGPoint] = []
        var inner: [CGPoint] = []
        outer.reserveCapacity(steps + 1)
        inner.reserveCapacity(steps + 1)
        for i in 0...steps {
            let a = angle - span + 2 * span * CGFloat(i) / CGFloat(steps)
            outer.append(CGPoint(x: center.x + cos(a) * rOut, y: center.y + sin(a) * rOut))
            inner.append(CGPoint(x: center.x + cos(a) * rIn, y: center.y + sin(a) * rIn))
        }
        p.addLines(outer + inner.reversed())
        p.closeSubpath()
        return p
    }
}

// MARK: - 底材

/// 药丸底：macOS 26 用原生 Dock 那一档玻璃，否则退回深色半透明。
///
/// 三层缺一不可（Tungsten Edge 的路子）：
///   1. `NativeGlassPlate` + 私有 variant 3 —— 底板色、随背景明暗的 1px 亮边、内折射全由系统画；
///   2. `NativeBackdrop`（3/255 的 behindWindow 订阅层）—— `NativeGlass` 内部已带。
///      少了它 WindowServer 不持续喂背景数据，玻璃「只透不雾」，看着就像一块半透明色片；
///   3. 窗口自称永远活跃 —— `RingPanel` 继承 `NativeGlassPanel` 已处理。
///
/// **不要再叠黑色蒙层 / 手绘描边**：variant 自带亮边与底板，叠上去就是双层白边 + 一层白雾，
/// 越叠越不像玻璃（之前药丸「完全没有玻璃效果」就是这两条一起犯的）。
/// 选中药丸的亮度呼吸：整颗药丸一起缓慢明暗起伏，不改大小、不上色。
/// 不用 `.brightness()`——那是 layer 滤镜，盖不到 ChipBackdrop 那层私有原生玻璃，
/// 之前就是因此一点都看不出来。改成叠一层 SwiftUI 覆盖层（跟悬停蓝底同一套，确实可见）：
/// 正弦波 -1↔1，低谷压黑、高峰提白，双向起伏才明显。
/// 用 TimelineView 逐帧算——本机裸 swiftc 下声明式动画不插值，逐帧最稳。
/// 搜索框里的闪烁光标：本机裸 swiftc 下声明式动画不插值，照呼吸那套用
/// TimelineView 逐帧算透明度，0.55 秒亮灭一次。
private struct SearchCursor: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let on = (t / 0.55).rounded(.down).truncatingRemainder(dividingBy: 2) == 0
            Rectangle()
                .fill(Color.accentColor)
                .opacity(on ? 0.9 : 0)
        }
    }
}

private struct ChipBreathModifier: ViewModifier {
    let active: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if active {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let delta = sin(t * 2 * .pi / 2.4)   // 2.4 秒一个完整呼吸周期，-1↔1
                return content.overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(delta >= 0 ? Color.white : Color.black)
                        .opacity(abs(delta) * (delta >= 0 ? 0.15 : 0.13))  // 幅度减半，更含蓄
                        .allowsHitTesting(false)
                }
            }
        } else {
            content
        }
    }
}

/// 流光：一道亮光沿圆角矩形边框跑圈。用一条窄的锥形渐变（angular gradient）
/// 铺在描边上，随时间旋转；只有渐变亮的那一段可见，看起来就是光点绕框走。
/// 用 TimelineView 逐帧推角度——本机裸 swiftc 下声明式动画不插值，逐帧最稳。
/// 亮源色走当前页主题色（主题色关掉时传中性白），拿不到环境色由调用方传进来。
private struct ChipFlowModifier: ViewModifier {
    let active: Bool
    let radius: CGFloat
    let light: Color
    /// 主题色开关：浅色模式下开着时用 light（PagePalette 浅色版是饱和深色，白底上够明显）；
    /// 关掉时 light 是白色，白上加白看不见，回退到墨色暗光。
    let themeOn: Bool

    @Environment(\.colorScheme) private var scheme

    private var beam: Color {
        if scheme == .light && !themeOn { return Color(white: 0.14) }
        return light
    }

    /// 浅色底白玻璃上光对比弱，亮段放宽、描边加粗、加一丢丢辉光才明显；深色沿用原来的窄亮段。
    private var stops: [Gradient.Stop] {
        if scheme == .light {
            return [
                .init(color: beam.opacity(0), location: 0),
                .init(color: beam.opacity(0), location: 0.80),
                .init(color: beam.opacity(0.5), location: 0.89),
                .init(color: beam, location: 0.955),
                .init(color: beam.opacity(0), location: 1),
            ]
        }
        return [
            .init(color: beam.opacity(0), location: 0),
            .init(color: beam.opacity(0), location: 0.86),
            .init(color: beam.opacity(0.55), location: 0.93),
            .init(color: beam, location: 0.975),
            .init(color: beam.opacity(0), location: 1),
        ]
    }

    func body(content: Content) -> some View {
        if active {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let angle = Angle(degrees: (t * 90).truncatingRemainder(dividingBy: 360))
                return content.overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            AngularGradient(stops: stops, center: .center, angle: angle),
                            lineWidth: scheme == .light ? 2.8 : 2.4
                        )
                        .shadow(color: beam.opacity(scheme == .light ? 0.35 : 0.5),
                                radius: scheme == .light ? 4 : 6)
                        .allowsHitTesting(false)
                }
            }
        } else {
            content
        }
    }
}

/// 动效统一入口：两处（选中药丸 / 拖放提示条）都挂这个，
/// 按全局 motionStyle 调度到呼吸或流光，避免出现一处呼吸一处流光的混搭。
private struct ChipMotionModifier: ViewModifier {
    let active: Bool
    let radius: CGFloat
    let style: MotionStyle
    let light: Color
    let themeOn: Bool

    func body(content: Content) -> some View {
        if style == .flow {
            content.modifier(ChipFlowModifier(active: active, radius: radius,
                                              light: light, themeOn: themeOn))
        } else {
            content.modifier(ChipBreathModifier(active: active, radius: radius))
        }
    }
}

struct ChipBackdrop: View {
    let radius: CGFloat
    /// tint 强度倍率。药丸里装着图标和名字，压得实一点才托得住；
    /// 页码条那种「空」的物件调到 0.55，否则一块实心黑片比里面三个点还抢眼。
    var tintScale: Double = 1

    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            // Tungsten Edge 的视图级那一层：.materialActiveAppearance(.active)
            // + appearsActive 缺一不可。贴边面板永远成不了 key window、NSApp 也不活跃，
            // 不把这两句钉住，系统会把液态玻璃降级成一块厚白磨砂 —— 看着「完全没有玻璃感」。
            //
            // 明暗由环境 colorScheme 决定（窗口跟随系统外观）。但 `.regular` 玻璃很通透，
            // 深浅只靠背景决定：压在浅色壁纸/白色窗口上时，深色模式也会被照成一块白片，
            // 白字直接读不出来。所以再按外观给一层同色 tint 把底色压实：
            // 深色 → 黑 tint 压暗，浅色 → 白 tint 提亮。tint 只染色，不破坏模糊和高光。
            shape
                .fill(.clear)
                .glassEffect(.regular
                                .tint(scheme == .dark ? Color.black.opacity(0.38 * tintScale)
                                                      : Color.white.opacity(0.24 * tintScale))
                                .interactive(false),
                             in: shape)
                .materialActiveAppearance(.active)
                .environment(\.appearsActive, true)
        } else {
            shape
                .fill(scheme == .dark ? Color.black.opacity(0.42 * tintScale)
                                      : Color.white.opacity(0.55 * tintScale))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
        }
    }
}

/// 整块卡片的底。
struct CardBackdrop: View {
    let radius: CGFloat

    var body: some View {
        if #available(macOS 26.0, *), NativeGlassPrivate.isAvailable {
            ZStack {
                NativeGlassPlate(cornerRadius: radius, variant: NativeGlassPrivate.dockVariant)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.black.opacity(0.44))
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.34), radius: 18, y: 6)
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
                )
                .shadow(color: .black.opacity(0.34), radius: 18, y: 6)
        }
    }
}

/// 文件夹页右键的小菜单：跟拨盘同一套玻璃材质、同一档字号。
/// 不用 NSMenu —— 系统菜单又大又方，跟液态玻璃药丸不是一个视觉语言，
/// 弹出来还会压住药丸。
/// 悬停态用 ObservableObject 而不是 @State：本机裸 swiftc 编宏那套起不来。
final class FolderActionMenuState: ObservableObject {
    @Published var hovered = -1
}

struct FolderActionMenu: View {
    let onShowInFinder: () -> Void
    let onRemove: () -> Void
    /// 文件夹页是「移出收纳盘」，文件收藏页是「移出收藏」。
    var removeTitle: String = "移出收纳盘"
    var removeIcon: String = "folder.badge.minus"
    @ObservedObject var state = FolderActionMenuState()

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 1) {
            row(0, icon: "folder", title: "在访达中显示", action: onShowInFinder)
            row(1, icon: removeIcon, title: removeTitle, action: onRemove)
        }
        .frame(width: 138)
        .padding(5)
        // 半径取内容高度的一半，做成跟药丸同款胶囊；tint 也用药丸的满档。
        .background { ChipBackdrop(radius: 34) }
        .overlay {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.10), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.18), radius: 10, y: 4)
    }

    @ViewBuilder
    private func row(_ idx: Int, icon: String, title: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.78))
                .frame(width: 15)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.92))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(state.hovered == idx ? Color.accentColor.opacity(0.38) : Color.clear)
        }
        .contentShape(Rectangle())
        .onHover { entering in
            if entering { state.hovered = idx }
            else if state.hovered == idx { state.hovered = -1 }
        }
        .onTapGesture { action() }
    }
}

/// 拖 .app 进来后「选加到哪一页」的独立玻璃窗口状态。
final class AppPagePickerState: ObservableObject {
    @Published var hovered = -1
}

/// 拖 .app 进来后的选页窗口：列出所有可编辑 app 页，点一行把 app 加进去。
/// 外观跟右键菜单同一套玻璃（ChipBackdrop + 胶囊描边），不引入系统文件选择器。
struct AppPagePicker: View {
    struct Page: Identifiable {
        let id: String
        let name: String
        let appCount: Int
    }
    let pages: [Page]
    let appName: String
    let onPick: (String) -> Void
    let onCancel: () -> Void
    @ObservedObject var state = AppPagePickerState()

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "app.badge")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.7))
                Text("把「\(appName)」加入哪一页？")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.92))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)

            Divider().background(Color.primary.opacity(0.12))

            ForEach(Array(pages.enumerated()), id: \.element.id) { i, page in
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.7))
                        .frame(width: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(page.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.94))
                        Text("\(page.appCount) 个 app")
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(Color.primary.opacity(0.55))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(state.hovered == i ? Color.accentColor.opacity(0.38) : Color.clear)
                }
                .contentShape(Rectangle())
                .onHover { entering in
                    if entering { state.hovered = i }
                    else if state.hovered == i { state.hovered = -1 }
                }
                .onTapGesture { onPick(page.id) }
            }

            Divider().background(Color.primary.opacity(0.12))
            Button {
                onCancel()
            } label: {
                Text("取消")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
        }
        .frame(width: 210)
        .padding(6)
        .background { ChipBackdrop(radius: 14) }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.10), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.18), radius: 10, y: 4)
    }
}

/// 药丸宽度只跟名字有关，量一次就够。滚动时每帧都要算 8 颗，
/// 每次都走一遍 `NSFont.size(withAttributes:)` 是白扔的 CPU。
final class ChipWidthCache {
    struct Key: Hashable {
        let name: String
        let minWidth: CGFloat
        let maxWidth: CGFloat
        let height: CGFloat
    }
    static let shared = ChipWidthCache()
    var widths: [Key: CGFloat] = [:]
}
