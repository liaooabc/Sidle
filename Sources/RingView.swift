import AppKit
import SwiftUI

/// 拖动换边时的视图状态：由控制器写入，视图据此把整盘内容换成单个页面按钮。
final class DragState: ObservableObject {
    @Published var dragging = false
}

/// 拨盘状态：`cur` 是指针当前对准的项（浮点，便于平滑滚动）。
///
/// 惯性模型照 iOS UIScrollView / UIDatePicker 重做：
/// - 跟手（gestureActive）：target 直接累加事件 delta，cur 一帧内贴合，1:1 不插值。
/// - 松手：从最近 100ms 的轨迹点做时间加权回归求真实初速度（不是相邻两帧差分，
///   那样 8ms 内 1px 抖动就能造出上百格/秒的假速度）；按 WWDC18 的投影公式
///   `landing = target + v0·τ` 算出落点，吸附到最近整数格，再以「刚好滑到该格」
///   的有效初速度做指数衰减。τ=0.499s 是 iOS `.normal` (0.998/ms) 的精确换算。
/// - 每帧用精确积分 `cur += v·τ·(1-e^(-dt/τ))`，帧率无关；终点锁在整数格，
///   不再等速度自然耗尽再突兀吸附。
/// - 系统的 momentum 事件由控制器吞掉，不喂进来，避免两套惯性打架。
/// 记账与渲染解耦：一帧最多推进一次，不因触控板每秒上百事件而反复重建玻璃。
final class Wheel: ObservableObject {
    @Published var cur: CGFloat = 0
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

    /// 触控板拖动时的即时目标（手指动到哪、逻辑位置跟到哪）。松手后不再由它驱动，
    /// 改由 velocity 积分。外部读它只用于边界判定，仍保持有效。
    private(set) var target: CGFloat = 0
    private(set) var count: Int = 0
    /// 最近一次输入是不是触控板/拖动的精确像素。
    private(set) var precise = true

    /// 最近一次估算出的速度（格/秒）。只用于「有没有速度可滑」的判定，
    /// 滑行本身由 coastTarget 驱动，不再拿它逐帧积分。
    private var velocity: CGFloat = 0
    /// 是否正在惯性滑行。松手后由 releaseToCoast 启动，
    /// cur 指数逼近 `coastTarget`（投影吸附后的整数格）。
    private var coasting = false
    /// 投影落点：松手瞬间由 `target + v0·τ` 投影并吸附到最近整数格。
    private var coastTarget: CGFloat = 0
    /// iOS `.normal` = 0.998 /ms → τ = -1/ln(0.998) = 0.499s。
    /// 每过 τ 速度衰减到 1/e；半衰期 346ms。这就是 iOS 那条长尾。
    private static let coastTau: TimeInterval = 0.499
    /// 低于此速度（格/秒）不启动惯性，免得静止时微微一抖也滑半格。
    private static let coastStop: CGFloat = 0.30
    /// 明显甩动至少走一格（iOS 滚轮的分页手感：投影不足半格也认这次甩）。
    private static let minFlickVelocity: CGFloat = 2.5

    // MARK: 速度采样（最近 100ms 的时间加权回归）
    private struct VelocitySample {
        let t: TimeInterval   // timeIntervalSinceReferenceDate
        let x: CGFloat        // 钳制后的 target（格）
    }
    private var samples: [VelocitySample] = []
    /// 只留最近 100ms：窗口太长会把「先慢后快」甩动的末尾速度稀释掉。
    private static let sampleWindow: TimeInterval = 0.10
    /// 回归权重的时间常数：越靠近松手的点权重越大（50ms 衰减到 1/e）。
    private static let weightTau: TimeInterval = 0.05

    private func recordSample(_ x: CGFloat) {
        let now = Date().timeIntervalSinceReferenceDate
        samples.append(VelocitySample(t: now, x: x))
        let cutoff = now - Self.sampleWindow
        while samples.count > 2, samples[1].t < cutoff { samples.removeFirst() }
    }

    /// 时间加权最小二乘求斜率（格/秒）。相比「相邻两点差分」，
    /// 它把 120Hz 里 1px 的采样抖动摊到十几个点上，松手速度才稳定、不忽快忽慢。
    private func sampledVelocity() -> CGFloat {
        guard samples.count >= 2, let last = samples.last else { return 0 }
        // 采样过期（手势早结束了，或切页/搜索后才回来看）：返回 0，绝不拿旧速度重启滑行。
        guard Date().timeIntervalSinceReferenceDate - last.t < Self.sampleWindow + 0.02 else { return 0 }
        var sw: CGFloat = 0, sx: CGFloat = 0, st: CGFloat = 0
        var stx: CGFloat = 0, stt: CGFloat = 0
        for s in samples {
            let age = last.t - s.t
            let w = CGFloat(exp(-age / Self.weightTau))
            let t = CGFloat(-age)   // 相对时间，避免大数相减丢精度
            sw += w
            sx += w * s.x
            st += w * t
            stx += w * t * s.x
            stt += w * t * t
        }
        let denom = sw * stt - st * st
        guard denom > 1e-9, denom.isFinite else { return 0 }
        let v = (sw * stx - st * sx) / denom
        return v.isFinite ? v : 0
    }

    /// 最近一次滚动输入的时间。只有「手停了」才允许吸附，滚动中绝不插手。
    private var lastInput = Date.distantPast
    /// 上次事件的时间，用来算事件间隔 → 瞬时速度。
    private var lastEventTime = Date.distantPast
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
        velocity = 0
        coasting = false
        coastTarget = target
        samples.removeAll()
        settling = false
        lastInput = .distantPast
        lastEventTime = .distantPast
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
        velocity = 0
        coasting = false
        coastTarget = target
        samples.removeAll()
        settling = false
        lastInput = .distantPast
        lastEventTime = .distantPast
    }

    /// 手指拖动中收到一个滚动事件：累积目标位置（1:1 跟手），
    /// 并把「钳制后的位置 + 时间戳」记进 100ms 窗口。速度不在事件里算——
    /// 相邻两事件只隔 8ms，1px 抖动就能算出 125px/s 的假速度，这正是忽快忽慢的来源。
    /// 列表有限：target 钳在 [0, count-1]；撞到边界时位置不再变，回归自然算出 0。
    func nudge(_ delta: CGFloat, precise: Bool) {
        guard delta.isFinite, abs(delta) > 0.0001 else { return }
        // 零位移过滤很关键：.ended 事件先由 releaseToCoast() 启动惯性，
        // 若这里再带 delta≈0 进来，会把刚启动的 coasting 取消、还刷新 lastInput。
        self.precise = precise
        let now = Date()
        target = Self.accumulateTarget(target, delta: delta, count: count)
        guard target.isFinite else { target = 0; samples.removeAll(); return }
        recordSample(target)
        // 鼠标滚轮是离散事件（一次滚动一个点），回归窗口里凑不够 2 个点。
        // 留一份单步估算作后备：原触控板走回归，鼠标用这个，不会丢掉惯性。
        velocity = precise ? 0 : delta * 20
        lastInput = now
        lastEventTime = now
        coasting = false   // 新输入打断正在滑行的尾巴，重新跟手
        settling = false
    }

    /// iOS 的投影吸附：landing = 松手位置 + v0·τ，取最近整数格。
    /// 滑行期间 cur 精确指数逼近这个固定终点，而不是让速度自然耗尽再 rounded——
    /// 后者会让甩动的「意图落点」和真实落点差半格，手感发飘。
    private func beginCoast(_ measured: CGFloat) {
        // 鼠标滚轮往往只有一个采样点，回归得 0；退回 nudge 里留的单步估算。
        let raw = measured != 0 ? measured : (precise ? 0 : velocity)
        // 鼠标滚轮的离散 delta 比触控板粗，压到 35%，尾巴短一些。
        let v0 = raw * (precise ? 1 : 0.35)
        let landing = Self.projectLanding(target: target, v0: v0, count: count)
        velocity = v0
        // 没跨过半格 / 没速度：不滑，交给 settleIfIdle 把当前位置吸到最近格。
        guard landing.shouldCoast else {
            coasting = false
            samples.removeAll()
            return
        }
        coastTarget = landing.landing
        coasting = true
        settling = false
        samples.removeAll()   // 一次手势只启动一次，免得滑完又用旧速度重启
    }

    /// 松手：用最近 100ms 的加权速度锁定投影落点，之后由 advance 逐帧逼近。
    /// 手指按住不动 40ms 再抬 → 判定为没有甩动，不滑（iOS/Android 同一规则）。
    func releaseToCoast() {
        if Date().timeIntervalSince(lastEventTime) > 0.04 {
            samples.removeAll()
            velocity = 0
            coasting = false
            return
        }
        beginCoast(sampledVelocity())
    }

    /// 鼠标滚轮没有 phase/.ended，靠帧回调在「停手一小会」时替它启动惯性。
    /// 触控板走 releaseToCoast，不会进这里（gestureActive=true 时不满足）。
    func coastIfMouseIdle() {
        guard !coasting, !gestureActive else { return }
        guard Date().timeIntervalSince(lastEventTime) > 0.09 else { return }
        // 采样器自带过期判定：手势过去太久速度归零，不会滑完又用旧速度重启。
        beginCoast(sampledVelocity())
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

    // MARK: - 滚动推进纯核（补测试用，实例方法只留采样与状态翻转）

    /// 目标值累积：nudge 收到一格位移后的新 target，钳在 [0, count-1]。
    /// 防越界后选中项落到不存在的格、或空页算出负坐标。
    static func accumulateTarget(_ current: CGFloat, delta: CGFloat, count: Int) -> CGFloat {
        let raw = current + delta
        return min(max(raw, 0), CGFloat(max(count - 1, 0)))
    }

    /// 投影落点：松手位置 + v0·τ，轻甩补一格，取整后钳到合法格。
    /// shouldCoast=false 时不启动惯性，交给 settleIfIdle 把当前位置吸附到最近格。
    static func projectLanding(target: CGFloat, v0: CGFloat, count: Int)
        -> (landing: CGFloat, shouldCoast: Bool) {
        var projected = target + v0 * CGFloat(coastTau)
        if abs(projected - target) < 0.5, abs(v0) >= minFlickVelocity {
            projected = target + (v0 > 0 ? 0.51 : -0.51)
        }
        let lo: CGFloat = 0
        let hi = CGFloat(max(count - 1, 0))
        let snapped = min(max(projected.rounded(), lo), hi)
        let shouldCoast = abs(v0) > coastStop && abs(snapped - target) > 0.01
        return (snapped, shouldCoast)
    }

    /// 滑行推进一帧：cur 指数逼近 landing，返回本帧衰减值供实例层同步 velocity。
    /// settled=true 表示已到终点或撞边界，实例层直接落位收尾。
    static func coastStep(cur: CGFloat, toward landing: CGFloat, count: Int, dt: TimeInterval)
        -> (cur: CGFloat, decay: CGFloat, settled: Bool) {
        let decay = CGFloat(exp(-dt / coastTau))
        var next = cur + (landing - cur) * (1 - decay)
        let lo: CGFloat = 0
        let hi = CGFloat(max(count - 1, 0))
        var hitEdge = false
        if next < lo { next = lo; hitEdge = true }
        if next > hi { next = hi; hitEdge = true }
        if abs(landing - next) < 0.004 || hitEdge {
            return (landing, decay, true)
        }
        return (next, decay, false)
    }

    /// 把「每帧系数」按真实 dt 换算成指数收敛系数。
    /// 原写法 `cur += delta * 0.40` 隐含稳定 60Hz：一旦帧率被事件挤到 50fps，
    /// 每帧步长还是 0.40，收敛就忽快忽慢，看着一顿一顿。
    /// 换成 1-(1-f)^(dt/frame60)，dt=1/60 时数值与原来完全相同，帧率波动时
    /// 单位时间内的收敛量恒定。dt 夹在 [0.25, 8] 帧，防后台恢复时一步跳到底。
    static func ease(_ perFrame: CGFloat, dt: TimeInterval) -> CGFloat {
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
    /// - Parameter dt: 距上一次推进的真实秒数（CADisplayLink 的 vsync 间隔）。
    @discardableResult
    func advance(dt: TimeInterval = frame60) -> Bool {
        settleIfIdle()
        relaxRubber(dt: dt)

        // ── 惯性滑行 ──────────────────────────────────────────
        // 松手后不受事件驱动，精确指数逼近投影终点 coastTarget。
        // x(t) = T + (x0-T)·e^(-t/τ)，等价于 v(t)=v0·e^(-t/τ) 的位移积分，
        // 但用「剩余距离 × 衰减因子」逐步逼近：帧率无关，且终点精确锁在投影格。
        if coasting {
            let prev = cur
            let step = Self.coastStep(cur: cur, toward: coastTarget, count: count, dt: dt)
            cur = step.cur
            velocity *= step.decay
            target = cur   // 跟住，边界判定（consumeEdgeScroll）读的是 target
            if step.settled {
                cur = coastTarget
                target = coastTarget
                velocity = 0
                coasting = false
                settling = false
            }
            return cur != prev || !coasting
        }

        // ── 手指拖动中：cur 跟 target ──────────────────────────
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
            cur += delta * Self.ease(0.40, dt: dt)   // 键盘/搜索的离散步进：短过渡
        }
        return true
    }

    /// 松手 0.22 秒、且 cur 已追上 target 时，把落点吸到最近的整数格。
    /// 只要还有滚动输入（含惯性收尾的零位移事件）就绝不插手，不打断手势；
    /// 手势没结束（手指还在触控板上，哪怕暂时不动）时也绝不插手——
    /// 否则刚滚到的非整数位置会被吸回上一格，看着就像「还没松手就往回弹」。
    private func settleIfIdle() {
        guard !settling else { return }
        guard !coasting else { return }   // 惯性滑行中绝不吸附，否则滑到一半被拽回整数格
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
    /// 刻度样式：紧凑（中间一簇、两端渐短）/ 经典（通栏、等长、靠透明度渐隐）。
    /// 缺省=紧凑。两套实现都在 RingView 里，切了即时重绘。
    @Published var tickStyle: TickStyle {
        didSet { UserDefaults.standard.set(tickStyle.rawValue, forKey: PrefKey.tickStyle) }
    }
    /// 页面自定义配色的版本号：设置里改了颜色就 +1。
    /// 颜色表本身存在 UserDefaults（PagePalette 读），不放进这个对象——
    /// 这里只需要一个能让视图重算 body 的触发点。
    @Published var pageColorRevision = 0
    /// 拨盘主题预设：缺省=原生。非原生主题会覆盖整盘底色、刻度、选中环等配色。
    @Published var theme: DialTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: PrefKey.dialTheme) }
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
        // 刻度样式：没存过 = 紧凑（当前定版）。
        tickStyle = TickStyle(rawValue: defaults.string(forKey: PrefKey.tickStyle) ?? "") ?? .compact
        // 拨盘主题：没存过 = 原生。
        theme = DialTheme(rawValue: defaults.string(forKey: PrefKey.dialTheme) ?? "") ?? .native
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
        // 刻度样式：没存过 = 紧凑（当前定版）。
        tickStyle = TickStyle(rawValue: defaults.string(forKey: PrefKey.tickStyle) ?? "") ?? .compact
        // 拨盘主题：没存过 = 原生。
        theme = DialTheme(rawValue: defaults.string(forKey: PrefKey.dialTheme) ?? "") ?? .native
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
    let theme: DialTheme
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
        let tint: Color = theme == .native
            ? (scheme == .dark ? Color.black.opacity(0.16) : Color.white.opacity(0.10))
            : theme.backdropTint
        let fallbackTint: Color = theme == .native
            ? (scheme == .dark ? Color.black.opacity(0.06) : Color.white.opacity(0.09))
            : theme.backdropTint.opacity(0.7)
        return Group {
            if #available(macOS 26.0, *) {
                band.fill(.clear)
                    .glassEffect(.regular.tint(tint).interactive(false), in: band)
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
            } else {
                band.fill(.ultraThinMaterial)
                    .overlay(band.fill(fallbackTint))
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
        let tickTint: Color = theme == .native
            ? (scheme == .dark ? Color.black.opacity(0.22) : Color.white.opacity(0.14))
            : theme.backdropTint.opacity(0.8)
        let tickFallback: Color = theme == .native
            ? (scheme == .dark ? Color.black.opacity(0.20) : Color.white.opacity(0.28))
            : theme.backdropTint.opacity(0.9)
        return Group {
            if #available(macOS 26.0, *) {
                // tint 压到药丸的一半上下：只托底、不抢眼。
                band.fill(.clear)
                    .glassEffect(.regular.tint(tickTint).interactive(false), in: band)
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
            } else {
                band.fill(.ultraThinMaterial)
                    .overlay(band.fill(tickFallback))
            }
        }
        .mask(band.fill(fade))
        .allowsHitTesting(false)
    }
}

// MARK: - 主题氛围动画层
//
// 非原生主题专属的轻量动画：霓虹沿弧扫过的青光带 + 灯管闪烁；樱花沿盘长轴
// 缓缓飘落、旋转的花瓣。单独一层，不进静态盘底——参数只有 theme/metrics/layout，
// 滚动时 cur 每帧变化本层被 Equatable 跳过；动画由内部 TimelineView 自己的时钟推进。
// 原生主题返回 EmptyView，零开销。

private struct ThemeAmbience: View, Equatable {
    let theme: DialTheme
    let metrics: RingMetrics
    let layout: BandLayout

    var body: some View {
        Group {
            switch theme {
            case .native:
                EmptyView()
            case .neon:
                NeonFlow(metrics: metrics, layout: layout)
            case .sakura:
                SakuraPetals(metrics: metrics, layout: layout)
            case .cny:
                CNYFireworks(metrics: metrics, layout: layout)
            case .cnyPaper:
                CNYPaperCuts(metrics: metrics, layout: layout)
            case .macaron:
                MacaronBubbles(metrics: metrics, layout: layout)
            case .galaxy:
                GalaxyStars(metrics: metrics, layout: layout)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }
}

/// 霓虹：一道青光沿弧带来回扫过，亮度随时间轻微起伏（灯管闪烁感）。
/// 逐帧只重画一条窄扇环 + 渐变，不碰整盘玻璃。
private struct NeonFlow: View {
    let metrics: RingMetrics
    let layout: BandLayout

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            // 三角波：7 秒从一端扫到另一端，再折返
            let cycle = (t / 7).truncatingRemainder(dividingBy: 2)
            let phase = cycle <= 1 ? cycle : 2 - cycle
            let offset = -metrics.tickSpan + 2 * metrics.tickSpan * phase
            let a = layout.arcAngle(for: offset)
            let flicker = 0.82 + 0.18 * sin(t * 2.3)

            let center = layout.center
            let half: CGFloat = 0.08
            let rIn = metrics.tickRadius - 18
            let rOut = metrics.arcRadius + metrics.chipWidth + 6
            let rMid = (rIn + rOut) / 2
            // 光带中心与切向：渐变沿切向铺，中间亮两端透明
            let bx = center.x + cos(a) * rMid
            let by = center.y + sin(a) * rMid
            let tx = -sin(a), ty = cos(a)
            let spanPx = rMid * half
            let p1 = UnitPoint(x: (bx - tx * spanPx) / layout.size.width,
                               y: (by - ty * spanPx) / layout.size.height)
            let p2 = UnitPoint(x: (bx + tx * spanPx) / layout.size.width,
                               y: (by + ty * spanPx) / layout.size.height)
            let beam = LinearGradient(
                gradient: Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Color(red: 0.28, green: 0.90, blue: 1.0).opacity(0.30 * flicker), location: 0.5),
                    .init(color: .clear, location: 1),
                ]), startPoint: p1, endPoint: p2)

            return Path { p in
                let steps = 16
                var outer: [CGPoint] = []
                var inner: [CGPoint] = []
                for i in 0...steps {
                    let aa = a - half + 2 * half * CGFloat(i) / CGFloat(steps)
                    outer.append(CGPoint(x: center.x + cos(aa) * rOut,
                                         y: center.y + sin(aa) * rOut))
                    inner.append(CGPoint(x: center.x + cos(aa) * rIn,
                                         y: center.y + sin(aa) * rIn))
                }
                p.addLines(outer + inner.reversed())
                p.closeSubpath()
            }
            .fill(beam)
            .allowsHitTesting(false)
        }
    }
}

/// 樱花：几片淡粉花瓣沿盘长轴缓缓飘落、旋转。相位/速度/大小错开，避免整齐划一。
private struct SakuraPetals: View {
    let metrics: RingMetrics
    let layout: BandLayout

    /// lane = 花瓣在短轴上的固定车道（0~1 的比例），分散开才不会被药丸全盖住。
    private let petals: [(phase: Double, speed: Double, size: CGFloat, lane: CGFloat, sway: Double)] = [
        (0.00, 13, 13, 0.18, 0.6), (0.18, 17, 11, 0.78, 1.1), (0.37, 15, 14, 0.32, 0.8),
        (0.55, 19, 10, 0.88, 1.3), (0.72, 14, 12, 0.10, 0.9), (0.89, 16, 11, 0.62, 1.2),
    ]

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vertical = layout.edge == .left || layout.edge == .right
            let long = vertical ? layout.size.height : layout.size.width
            let short = vertical ? layout.size.width : layout.size.height

            return ZStack {
                ForEach(petals.indices, id: \.self) { i in
                    let petal = petals[i]
                    let prog = ((t / petal.speed) + petal.phase).truncatingRemainder(dividingBy: 1)
                    let along = prog * (long + 40) - 20
                    let sway = sin(t * 1.6 + petal.phase * 10) * 8 * petal.sway
                    let rot = Angle(degrees: t * 26 * (i % 2 == 0 ? 1 : -1) + petal.phase * 360)
                    let lanePos = short * petal.lane + sway
                    let cx = vertical ? lanePos : along
                    let cy = vertical ? along : lanePos
                    // 两端淡入淡出，避免花瓣在边界硬切
                    let edgeFade = min(1, min(prog, 1 - prog) * 8)

                    PetalShape()
                        .fill(Color(red: 1.0, green: 0.80, blue: 0.88).opacity(0.62 * edgeFade))
                        .frame(width: petal.size, height: petal.size * 0.7)
                        .rotationEffect(rot)
                        .position(x: cx, y: cy)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 一片花瓣：两头尖、中间鼓的柳叶形。
private struct PetalShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addCurve(to: CGPoint(x: rect.maxX, y: rect.midY),
                   control1: CGPoint(x: rect.midX, y: rect.minY),
                   control2: CGPoint(x: rect.midX, y: rect.minY))
        p.addCurve(to: CGPoint(x: rect.minX, y: rect.midY),
                   control1: CGPoint(x: rect.midX, y: rect.maxY),
                   control2: CGPoint(x: rect.midX, y: rect.maxY))
        return p
    }
}

/// 春节：几簇金色烟花在盘面上错峰炸开——光线从中心放射扩散 + 淡出，
/// 炸开后带几颗缓缓下坠的火星。逐帧只画几条线，轻量、不碰玻璃。
private struct CNYFireworks: View {
    let metrics: RingMetrics
    let layout: BandLayout

    /// 每簇烟花：周期（秒）、相位、在盘面上的落点比例（短轴/长轴 0~1）、条数。
    private let bursts: [(period: Double, phase: Double, lane: CGFloat, along: CGFloat, rays: Int)] = [
        (9.0, 0.0, 0.30, 0.28, 12),
        (11.5, 0.45, 0.72, 0.62, 10),
        (13.0, 0.72, 0.48, 0.82, 14),
    ]

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vertical = layout.edge == .left || layout.edge == .right
            let long = vertical ? layout.size.height : layout.size.width
            let short = vertical ? layout.size.width : layout.size.height

            return ZStack {
                ForEach(bursts.indices, id: \.self) { i in
                    let b = bursts[i]
                    let raw = ((t / b.period) + b.phase).truncatingRemainder(dividingBy: 1)
                    // 烟花寿命占周期的前 45%，其余时间空着，避免满屏一直炸。
                    let life = raw / 0.45
                    if life < 1 {
                        let cx = vertical ? short * b.lane : long * b.along
                        let cy = vertical ? long * b.along : short * b.lane
                        let ease = 1 - pow(1 - life, 2)       // 扩散：先快后慢
                        let fade = pow(1 - life, 1.4)         // 淡出
                        let radius = 6 + ease * 34
                        let gold = Color(red: 1.0, green: 0.82, blue: 0.36)

                        ZStack {
                            // 放射光线：外端更亮，内端淡，像炸开的火花
                            ForEach(0..<b.rays, id: \.self) { r in
                                let ang = Angle(degrees: Double(r) * (360.0 / Double(b.rays)) + b.phase * 40)
                                Capsule()
                                    .fill(gold.opacity(0.65 * fade))
                                    .frame(width: 1.6, height: 9)
                                    .offset(y: -radius)
                                    .rotationEffect(ang)
                            }
                            // 中心闪点
                            Circle()
                                .fill(Color.white.opacity(0.85 * fade))
                                .frame(width: 3.5, height: 3.5)
                        }
                        .position(x: cx, y: cy)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 春节·剪纸：几朵米白剪纸窗花在盘面上错峰淡淡浮现、缓慢旋转，像窗花贴上又隐去。
/// 用对称花瓣 + 中心镂空 + 菱形点睛，红底上呈现剪纸的镂空感。轻量 TimelineView。
private struct CNYPaperCuts: View {
    let metrics: RingMetrics
    let layout: BandLayout

    /// 周期、相位、落点（短轴/长轴比例）、大小、花瓣数。
    private let cuts: [(period: Double, phase: Double, lane: CGFloat, along: CGFloat, size: CGFloat, petals: Int)] = [
        (10.0, 0.00, 0.28, 0.26, 40, 8),
        (12.5, 0.42, 0.74, 0.60, 32, 6),
        (14.0, 0.70, 0.46, 0.84, 36, 8),
    ]

    private static let paper = Color(red: 1.0, green: 0.93, blue: 0.82)

    /// 单个窗花的显隐/位移，拆出来减轻 ViewBuilder 类型推断。
    private func place(_ i: Int, _ t: Double, vertical: Bool, long: CGFloat, short: CGFloat) -> some View {
        let c = cuts[i]
        let raw = ((t / c.period) + c.phase).truncatingRemainder(dividingBy: 1)
        let vis = raw < 0.25 ? raw / 0.25 : (raw < 0.70 ? 1 : (1 - raw) / 0.30)
        let opacity = 0.34 * vis
        let grow = 0.7 + 0.3 * min(1, raw / 0.25)
        let cx = vertical ? short * c.lane : long * c.along
        let cy = vertical ? long * c.along : short * c.lane
        let rot = Angle(degrees: t * 5 * (i % 2 == 0 ? 1 : -1))

        return PaperCutFlower(size: c.size, petals: c.petals, color: Self.paper)
            .opacity(opacity)
            .scaleEffect(grow)
            .rotationEffect(rot)
            .position(x: cx, y: cy)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vertical = layout.edge == .left || layout.edge == .right
            let long = vertical ? layout.size.height : layout.size.width
            let short = vertical ? layout.size.width : layout.size.height

            return ZStack {
                ForEach(cuts.indices, id: \.self) { i in
                    place(i, t, vertical: vertical, long: long, short: short)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 一朵剪纸窗花：一圈对称花瓣 + 中心镂空小圆 + 花瓣尖的菱点。
private struct PaperCutFlower: View {
    let size: CGFloat
    let petals: Int
    let color: Color

    var body: some View {
        ZStack {
            // 对称花瓣：每片是一片柳叶，绕中心均分
            ForEach(0..<petals, id: \.self) { i in
                PetalShape()
                    .fill(color)
                    .frame(width: size * 0.34, height: size * 0.5)
                    .offset(y: -size * 0.32)
                    .rotationEffect(.degrees(Double(i) * (360.0 / Double(petals))))
            }
            // 中心镂空：红色实心圆挖掉中心（盖在花瓣上，露出红底）
            Circle()
                .fill(Color(red: 0.52, green: 0.06, blue: 0.07))
                .frame(width: size * 0.22, height: size * 0.22)
            Circle()
                .fill(color)
                .frame(width: size * 0.08, height: size * 0.08)
        }
        .frame(width: size, height: size)
    }
}

/// 马卡龙：几颗粉彩奶油泡泡沿盘长轴缓缓上浮，轻微左右摇、明暗呼吸。
/// 三色（薄荷/蜜桃/薰衣草）错峰，浅色盘底上是柔和的甜品气泡感。逐帧只画几个圆。
private struct MacaronBubbles: View {
    let metrics: RingMetrics
    let layout: BandLayout

    /// 周期、相位、短轴车道、大小、颜色索引。
    private let bubbles: [(period: Double, phase: Double, lane: CGFloat, size: CGFloat, tint: Int)] = [
        (16, 0.00, 0.22, 13, 0), (20, 0.30, 0.76, 9, 1), (18, 0.58, 0.40, 11, 2),
        (22, 0.12, 0.88, 8, 1), (17, 0.74, 0.14, 10, 0), (19, 0.45, 0.62, 12, 2),
    ]
    private static let tints: [Color] = [
        Color(red: 0.55, green: 0.84, blue: 0.74),   // 薄荷
        Color(red: 1.00, green: 0.73, blue: 0.72),   // 蜜桃
        Color(red: 0.76, green: 0.64, blue: 0.90),   // 薰衣草
    ]

    /// 拆出来减轻 ViewBuilder 类型推断。
    private func place(_ i: Int, _ t: Double, vertical: Bool, long: CGFloat, short: CGFloat) -> some View {
        let b = bubbles[i]
        let prog = ((t / b.period) + b.phase).truncatingRemainder(dividingBy: 1)
        // 从长轴一端浮到另一端
        let along = prog * (long + 40) - 20
        let sway = sin(t * 1.1 + b.phase * 12) * 7
        let lanePos = short * b.lane + sway
        let cx = vertical ? lanePos : along
        let cy = vertical ? along : lanePos
        // 两端淡入淡出，避免硬切
        let edgeFade = min(1, min(prog, 1 - prog) * 8)
        let breathe = 0.92 + 0.08 * sin(t * 1.7 + b.phase * 6)
        let color = Self.tints[b.tint]

        return ZStack {
            Circle().fill(color.opacity(0.34 * edgeFade))
            // 一圈稍深的描边，泡泡才不是纯色块
            Circle().strokeBorder(color.opacity(0.42 * edgeFade), lineWidth: 1)
            // 左上高光点
            Circle()
                .fill(Color.white.opacity(0.55 * edgeFade))
                .frame(width: b.size * 0.24, height: b.size * 0.24)
                .offset(x: -b.size * 0.22, y: -b.size * 0.22)
        }
        .frame(width: b.size, height: b.size)
        .scaleEffect(breathe)
        .position(x: cx, y: cy)
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vertical = layout.edge == .left || layout.edge == .right
            let long = vertical ? layout.size.height : layout.size.width
            let short = vertical ? layout.size.width : layout.size.height

            return ZStack {
                ForEach(bubbles.indices, id: \.self) { i in
                    place(i, t, vertical: vertical, long: long, short: short)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// 星空：十几颗星点按各自频率明暗闪烁，一道流星每隔一段时间斜掠过盘面。
/// 星点是小圆 + 十字光芒，流星是一条带尾巴的渐隐线。逐帧只画小几何，不碰玻璃。
private struct GalaxyStars: View {
    let metrics: RingMetrics
    let layout: BandLayout

    /// 星点：短轴/长轴落点比例、大小、闪烁相位、速度。
    private let stars: [(lane: CGFloat, along: CGFloat, size: CGFloat, phase: Double, speed: Double)] = [
        (0.16, 0.12, 2.2, 0.0, 1.3), (0.78, 0.20, 1.6, 0.4, 1.9), (0.42, 0.30, 2.6, 0.2, 1.1),
        (0.88, 0.44, 1.8, 0.7, 1.6), (0.28, 0.52, 1.5, 0.5, 2.1), (0.62, 0.62, 2.4, 0.1, 1.4),
        (0.10, 0.70, 1.7, 0.8, 1.8), (0.72, 0.80, 2.0, 0.3, 1.2), (0.48, 0.90, 1.5, 0.6, 2.0),
        (0.34, 0.18, 1.4, 0.9, 2.3), (0.90, 0.72, 2.1, 0.15, 1.5), (0.20, 0.86, 1.6, 0.55, 1.7),
    ]

    private func starPlace(_ i: Int, _ t: Double, vertical: Bool, long: CGFloat, short: CGFloat) -> some View {
        let s = stars[i]
        let cx = vertical ? short * s.lane : long * s.along
        let cy = vertical ? long * s.along : short * s.lane
        let twinkle = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * s.speed + s.phase * 8))
        return ZStack {
            Circle()
                .fill(Color(red: 0.86, green: 0.82, blue: 1.0).opacity(0.90 * twinkle))
                .frame(width: s.size, height: s.size)
            // 大一点的星才加十字光芒
            if s.size >= 2.2 {
                Capsule()
                    .fill(Color.white.opacity(0.42 * twinkle))
                    .frame(width: 0.8, height: s.size * 2.6)
                Capsule()
                    .fill(Color.white.opacity(0.42 * twinkle))
                    .frame(width: s.size * 2.6, height: 0.8)
            }
        }
        .position(x: cx, y: cy)
    }

    /// 流星：3 道错峰斜掠。每道头亮尾淡，尾巴沿运动方向旋转、真正连在头后面。
    /// period 周期、phase 相位、laneStart 短轴起点、laneSweep 短轴跨度（正右下/负右上）、tail 尾长。
    private let meteors: [(period: Double, phase: Double, laneStart: CGFloat, laneSweep: CGFloat, tail: CGFloat)] = [
        (9.0, 0.00, 0.05, 1.30, 64),
        (11.0, 0.36, 0.92, -1.20, 54),
        (13.0, 0.68, 0.45, 1.00, 48),
    ]
    private let meteorVisible = 0.42   // 一轮里前 42% 时间在划，其余空档

    private func meteorAt(_ i: Int, _ t: Double, vertical: Bool, long: CGFloat, short: CGFloat) -> AnyView {
        let m = meteors[i]
        let raw = ((t / m.period) + m.phase).truncatingRemainder(dividingBy: 1)
        let p = raw / meteorVisible
        if p >= 1 { return AnyView(EmptyView()) }
        // 两端淡入淡出，避免开头/结尾硬切
        let fade = min(1, p * 5, (1 - p) * 5)

        // 头的位置：沿长轴 -8%→108%，短轴按 laneStart→laneStart+sweep 斜移
        let along = long * (-0.08 + 1.16 * p)
        let lane = short * (m.laneStart + m.laneSweep * p)
        let hx = vertical ? lane : along
        let hy = vertical ? along : lane

        // 运动方向（屏幕坐标）：长轴跨度 + 短轴跨度的向量
        let vAlong = long * 1.16
        let vLane = short * m.laneSweep
        let vx = vertical ? vLane : vAlong
        let vy = vertical ? vAlong : vLane
        let vlen = max(1, sqrt(vx * vx + vy * vy))
        // 尾巴末端 = 头往运动反方向退 tail 长度
        let tx = hx - vx / vlen * m.tail
        let ty = hy - vy / vlen * m.tail
        // 拖尾胶囊沿「尾→头」方向旋转，跟斜掠轨迹严格对齐
        let angle = atan2(vy, vx) * 180 / .pi
        let midX = (hx + tx) / 2, midY = (hy + ty) / 2

        let tail = LinearGradient(
            gradient: Gradient(stops: [
                .init(color: Color(red: 0.78, green: 0.70, blue: 1.0).opacity(0.0), location: 0),
                .init(color: Color(red: 0.88, green: 0.80, blue: 1.0).opacity(0.85 * fade), location: 1),
            ]), startPoint: .leading, endPoint: .trailing)

        return AnyView(
            ZStack {
                // 外层不再定位；各元素都用盘面绝对坐标，避免偏移叠加。
                Capsule()
                    .fill(tail)
                    .frame(width: m.tail, height: 2.6)
                    .rotationEffect(.degrees(angle))
                    .position(x: midX, y: midY)
                // 头上一圈柔光 + 白亮点，跟随头部坐标
                Circle()
                    .fill(Color(red: 0.82, green: 0.74, blue: 1.0).opacity(0.42 * fade))
                    .frame(width: 12, height: 12)
                    .position(x: hx, y: hy)
                Circle()
                    .fill(Color.white.opacity(1.0 * fade))
                    .frame(width: 4, height: 4)
                    .position(x: hx, y: hy)
            }
        )
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let vertical = layout.edge == .left || layout.edge == .right
            let long = vertical ? layout.size.height : layout.size.width
            let short = vertical ? layout.size.width : layout.size.height

            return ZStack {
                ForEach(stars.indices, id: \.self) { i in
                    starPlace(i, t, vertical: vertical, long: long, short: short)
                }
                ForEach(meteors.indices, id: \.self) { i in
                    meteorAt(i, t, vertical: vertical, long: long, short: short)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

struct RingView: View {
    /// 玻璃背景开关，由设置面板的「通用」页写入。
    @ObservedObject var dialAppearance: DialAppearance
    /// 拖动换边状态：dragging 时把整盘内容换成单个页面提示药丸。
    @ObservedObject var drag: DragState
    /// 按住空格的文件预览。只在按下 / 松开时变化，不进滚动每帧路径。
    @ObservedObject var filePreview: FilePreviewState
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
    /// 滚动位置条是否可见：不滚动时隐藏，滚动时淡入。
    let barVisible: Bool
    /// 切页过渡：整层的不透明度与沿屏幕边方向的位移。
    let contentOpacity: Double
    let shift: CGFloat
    /// 翻页滚动带子：非空时药丸层渲染这条拼接带子，焦点用 stripFocus（带子索引坐标）。
    /// 只影响药丸渲染，页码点、刻度、提示仍走正式 items。
    let stripItems: [RingItem]?
    let stripFocus: CGFloat
    let stripSelected: Int
    /// 带子里的空白区间：这段索引上有占位元素但不出药丸，
    /// 让旧页退干净、新页才开始进，任何时刻弧上只有一页。
    let stripGapRange: ClosedRange<Int>?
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
    let searchHint: String
    /// 键盘钩子没装成（缺辅助功能权限）：搜索药丸改显提示 + 跳转按钮，不静默失效。
    let searchKeyboardBlocked: Bool
    /// 搜索药丸里的真输入框。由控制器持有同一实例（键盘事件要直接喂它），
    /// 这里通过 NSViewRepresentable 把它嵌进药丸自己的视图树：
    /// 药丸移动 / 淡出 / 缩放 / 旋转时，文字和光标一起走，不再是一层独立贴纸。
    let searchField: NSTextField
    /// 空状态下点「去设置添加」用——打开设置面板。
    let onOpenSettings: () -> Void
    /// 混合页提示卡片点击：打开文件/文件夹选择器。
    let onAddFiles: () -> Void
    /// 搜索键盘钩子装不上时，点药丸里的按钮跳系统设置开辅助功能权限。
    let onOpenAccessibility: () -> Void

    private var center: CGPoint { layout.center }
    private var angle: CGFloat { layout.angle }

    /// 视点的槽位坐标：`cur` 在两端会被夹住，夹住的那一截就是整盘外滑的量。
    ///
    /// 拨盘是有限的，选中项如果永远钉在弧顶，滚到第一个就是「中间一颗、
    /// 下面 4 颗、上面空 4 格」，滚到最后一个反过来。所以到端头时让整盘
    /// （药丸 + 指针一起）往外滑几格，选中那颗就贴到弧的端头上，两头不空。
    private var focusPosition: CGFloat {
        metrics.focusPosition(cur: cur, rubber: rubber, count: items.count)
    }

    @Environment(\.colorScheme) private var scheme

    /// 跟着系统外观走的墨色：深色模式白、浅色模式黑。
    private var ink: Color { scheme == .dark ? .white : .black }
    /// 拨盘内文字色：原生走系统墨色，非原生主题走主题文字色（暗底上才看得清）。
    private var chipInk: Color { dialAppearance.theme == .native ? ink : dialAppearance.theme.chipText }

    /// 反色描边：墨色融进背景时（黑刻度压在深色湖水上、白刻度压在浅色雪地上）
    /// 这圈淡边把轮廓勾出来。深浅各取反色，两端都保证看得清。
    private var edge: Color { scheme == .dark ? .black : .white }

    /// 主题刻度色：原生沿用系统墨色，非原生用主题强调色。
    private var themeInk: Color { dialAppearance.theme == .native ? ink : dialAppearance.theme.accent }
    /// 主题刻度的反色描边：非原生主题压在深色底上，统一用淡黑勾边。
    private var themeEdge: Color { dialAppearance.theme == .native ? edge : Color.black.opacity(0.45) }

    /// 选中段刻度的颜色：跟当前页的主题色走，和药丸选中态的呼吸光同源，
    /// 翻页时整盘颜色一起换。
    /// 不联动「页面主题色」开关：那个开关关掉时药丸的光晕退回白色，白色刻度
    /// 在浅色壁纸上等于看不见；刻度是 30% 的小面积强调，始终保持主题色才认得出
    /// 当前项，也正好是用户要的「三条跟着主题色走」。
    private var tickAccent: Color {
        if dialAppearance.theme != .native { return dialAppearance.theme.accent }
        // 「页面主题色」关掉时回墨色，跟页码点、选中环同一个开关、同一句话
        // （设置里写的是「关闭：统一回到黑白墨色」）。用 themeInk 而不是白色：
        // 白色在浅色壁纸上等于看不见，墨色是 primary，深浅模式自动切。
        return dialAppearance.themeColor
            ? PagePalette.color(for: pageIndex, scheme: scheme)
            : themeInk
    }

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
                // 预览时整层虚化退背景；这个 blur 只在按住空格那一瞬挂上，
                // 松开即消失——正常滚动路径永远走不带 modifier 的原样 content。
                if filePreview.isShowing && !drag.dragging {
                    content
                        .opacity(contentOpacity)
                        .offset(shiftSize)
                        .blur(radius: 5)
                } else {
                    content
                        .opacity(contentOpacity)
                        .offset(shiftSize)
                }
                pageDots
                    .opacity(filePreview.isShowing ? 0.25 : 1)
            }
            // 缺辅助功能权限时的独立覆盖层：与 content 平级，content 内部一行都不改。
            // 权限正常时这个分支根本不存在，视图树与平时完全一致——滚动每帧重建的
            // 那几层（chips/ticks/scrollBar）上不会多出任何合成层或 modifier。
            if searchKeyboardBlocked && !drag.dragging {
                accessibilityOverlay
            }
            // 按住空格的预览卡：与 content 平级的独立分支，content 本身一行不改。
            // 预览态下把盘面整层虚化退背景；正常时这个分支不存在、也不挂 blur——
            // 滚动每帧重建的那几层上零 modifier，别重蹈 12-05 把滚动拖钝的覆辙。
            if filePreview.isShowing && !drag.dragging && !searchKeyboardBlocked {
                previewOverlay
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        // 出现/消失动画统一在窗口层做（alpha + 贴边方向 8pt 位移，见
        // RingController.animatePanel）。这里曾有一层 opacity+scale 0.94→1 的
        // SwiftUI 动画，跟窗口层不同拍，且中心缩放是"抖动感"的来源，已删。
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
                         showBackdrop: dialAppearance.backdrop || dialAppearance.theme != .native,
                         // 刻度玻璃底在整盘磨砂开着时自动失效：两层玻璃叠在同一片
                         // 像素上，只会互相糊成一块，谁也读不出来。这里是「有效值」，
                         // 不动用户存的那个值——磨砂一关，他原来的选择自动回来。
                         showTickGlass: (dialAppearance.tickGlass && !dialAppearance.backdrop)
                             || dialAppearance.theme != .native,
                         theme: dialAppearance.theme,
                         scheme: scheme)
                .equatable()
            // 主题氛围动画层：非原生主题专属（霓虹流动光 / 樱花飘落）。
            // 单独一层、不进静态盘底，封成 Equatable 让滚动时跳过重建；
            // 动画由内部 TimelineView 自己的时钟推进，不依赖父视图重绘。
            ThemeAmbience(theme: dialAppearance.theme, metrics: metrics, layout: layout)
                .equatable()
            // 滚动条压在窗口最边上，得先画，否则会盖住药丸。
            scrollBar
            ticks
            // 药丸照常显示；文件拖入时盘上临时摆的「添加文件」落点也是一颗普通药丸。
            // 搜索态不再另画浮层：搜索药丸本身就是原生输入框的位置。
            chips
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
                .foregroundStyle(chipInk.opacity(0.55))
                .lineLimit(1)
                .fixedSize()
                .blur(radius: 0.6)
                .position(x: cx, y: cy)
                .allowsHitTesting(false)
        }
    }

    /// 按住空格的文件预览：整盘虚化（在 body 的 content 分支上）+ 中央玻璃卡。
    /// 独立挂在 body 层、与 content 平级，不包住也不进 chips 的循环。
    /// 卡片复用权限提示卡那套 ChipBackdrop + 实底 + 描边 + 阴影，视觉上是同一张卡。
    @ViewBuilder
    private var previewOverlay: some View {
        if let item = filePreview.item {
            // 卡片画在弧顶（当前焦点），跟权限提示卡同一套定位：贴左/右沿药丸中线内移，
            // 贴上下小幅内移，避开外侧刻度带。
            let a = layout.arcAngle(for: 0)
            let p = arcPoint(a)
            let inset: CGFloat = (layout.edge == .left || layout.edge == .right)
                ? metrics.chipWidth / 2 : 26
            let cx: CGFloat = layout.edge == .left ? p.x + inset
                            : layout.edge == .right ? p.x - inset : p.x
            let cy: CGFloat = layout.edge == .bottom ? p.y - inset
                            : layout.edge == .top ? p.y + inset : p.y

            VStack(spacing: 8) {
                if let thumb = filePreview.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 200, maxHeight: 130)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: item.kind == .folder ? "folder.fill" : "doc.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(chipInk.opacity(0.7))
                        .frame(height: 130)
                }
                Text(item.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(chipInk.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !filePreview.detail.isEmpty {
                    Text(filePreview.detail)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(chipInk.opacity(0.6))
                        .lineLimit(1)
                }
                Text(FilePreview.shortPath(item.url.standardizedFileURL.path))
                    .font(.system(size: 9.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(chipInk.opacity(0.42))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .frame(width: 224)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                        .fill(scheme == .dark ? Color.black.opacity(0.90) : Color.white.opacity(0.95))
                    ChipBackdrop(radius: metrics.chipRadius, theme: dialAppearance.theme, scheme: scheme)
                        .equatable()
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                    .strokeBorder(dialAppearance.theme == .native
                                    ? ink.opacity(scheme == .dark ? 0.10 : 0.08)
                                    : dialAppearance.theme.chipStroke.opacity(0.55), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.18), radius: 14, y: 4)
            .position(x: cx, y: cy)
            .zIndex(210)
            .allowsHitTesting(false)
        }
    }

    /// 缺辅助功能权限：整盘压暗 + 一张和空页提示同款的玻璃卡。
    /// 独立挂在 body 层、与 content 平级，不包住也不修饰 chips——权限正常时
    /// 本分支根本不存在，滚动每帧重建的内容层上零改动。
    /// 压暗只用半透明色，绝不用 .blur：blur 会让底下那几层走离屏合成，
    /// 曾把触控板 1:1 跟手的手感拖钝，这正是要避开的坑。
    @ViewBuilder
    private var accessibilityOverlay: some View {
        // 遮罩不吞点击：点盘外退出搜索走控制器层，别把交互锁死；卡片按钮单独可点。
        Rectangle()
            .fill(scheme == .dark ? Color.black.opacity(0.46) : Color.white.opacity(0.55))
            .frame(width: layout.size.width, height: layout.size.height)
            .allowsHitTesting(false)
            .zIndex(190)

        // 画在弧顶（当前焦点），也就是搜索药丸原先所在的位置。
        let a = layout.arcAngle(for: 0)
        let p = arcPoint(a)
        // 贴左/右时把卡片放到药丸那条中线上，避开外侧刻度带；贴上下时小幅内移。
        let inset: CGFloat = (layout.edge == .left || layout.edge == .right)
            ? metrics.chipWidth / 2 : 26
        let cx: CGFloat = layout.edge == .left ? p.x + inset
                        : layout.edge == .right ? p.x - inset : p.x
        let cy: CGFloat = layout.edge == .bottom ? p.y - inset
                        : layout.edge == .top ? p.y + inset : p.y
        VStack(spacing: 8) {
            Text(L("需辅助功能权限"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(chipInk.opacity(0.9))
            Text(L("开启后可搜索应用"))
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(chipInk.opacity(0.62))
                .multilineTextAlignment(.center)
            Button { onOpenAccessibility() } label: {
                HStack(spacing: 3) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10, weight: .bold))
                    Text(L("去开启"))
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
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(width: 170)
        .background {
            ZStack {
                // 实底：底下那颗搜索药丸透出来会叠字，卡片必须完全盖住它。
                RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                    .fill(scheme == .dark ? Color.black.opacity(0.86) : Color.white.opacity(0.92))
                ChipBackdrop(radius: metrics.chipRadius, theme: dialAppearance.theme, scheme: scheme)
                    .equatable()
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                .strokeBorder(dialAppearance.theme == .native
                                ? ink.opacity(scheme == .dark ? 0.10 : 0.08)
                                : dialAppearance.theme.chipStroke.opacity(0.55), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.14), radius: 12, y: 4)
        .position(x: cx, y: cy)
        .zIndex(200)
    }

    /// 空页提示：始终保底一页，所以当这页没勾任何 app 时，在药丸该在的位置
    /// 画一行字 + 按钮，点一下打开设置的「面板」页去勾选 app。刻度是盘的一部分照常画。
    /// 文字块和 app 药丸用同一套玻璃底（ChipBackdrop），不直接浮在空里。
    @ViewBuilder
    private var emptyHint: some View {
        // 每页第 0 槽是搜索药丸，所以「只剩它」就等于没有内容（空页 / 搜索无结果）。
        // 子目录例外：那里没有搜索药丸，空目录就是 items 为空。
        let onlySearch = items.count == 1 && items.first?.kind == .search
        // 缺权限时盘面已有独立提示卡，别再叠一张空页卡。
        if !searchKeyboardBlocked && (items.isEmpty || onlySearch) {
            // 避开第 0 槽的搜索药丸，画在第 1 颗之后。
            let a = layout.arcAngle(for: metrics.chipStep * 1.4)
            let p = arcPoint(a)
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
                    Text(L("没有匹配的结果"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chipInk.opacity(0.9))
                } else if isFolderPage {
                    Text(folderAtTop ? L("还没有添加文件夹") : L("这个文件夹是空的"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chipInk.opacity(0.9))
                    if folderAtTop {
                        Text(L("拖文件夹到拨盘上，或点下面的按钮"))
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(chipInk.opacity(0.62))
                            .multilineTextAlignment(.center)
                    }
                } else if isFilePage {
                    // 常驻「添加文件」入口已去掉：直接把文件 / 文件夹拖到拨盘上即可收录。
                    Text(L("还没有文件"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chipInk.opacity(0.9))
                    Text(L("把文件或文件夹拖到这里"))
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(chipInk.opacity(0.62))
                        .multilineTextAlignment(.center)
                } else if isRecentPage || isFrequentPage {
                    Text(L("还没有使用记录"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chipInk.opacity(0.9))
                } else {
                    Text(L("这页还没有 app"))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chipInk.opacity(0.9))
                    Button { onOpenSettings() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text(L("点击添加 app"))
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
            .background { ChipBackdrop(radius: metrics.chipRadius, theme: dialAppearance.theme, scheme: scheme).equatable() }
            .overlay {
                RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                    .strokeBorder(dialAppearance.theme == .native
                                    ? ink.opacity(scheme == .dark ? 0.10 : 0.08)
                                    : dialAppearance.theme.chipStroke.opacity(0.55), lineWidth: 0.6)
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
                     theme: dialAppearance.theme,
                     onPick: onPickPage,
                     motionStyle: dialAppearance.motionStyle)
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

    /// 刻度：两套完整实现，按设置里的「刻度样式」切换。
    /// 用 @ViewBuilder 而不是 AnyView——分支里的泛型类型能保留，重绘开销更小。
    @ViewBuilder
    private var ticks: some View {
        switch dialAppearance.tickStyle {
        case .compact: ticksCompact
        case .classic: ticksClassic
        }
    }

    private var ticksCompact: some View {
        let rt = metrics.tickRadius
        // 整盘跟着拨盘转过的角。刻度是刻在盘上的，所以永远铺满整个可见扇区，
        // 只在两端进出——不能像固定序号那样整片滑出可视范围后全部消失。
        // rubber 让整盘沿弧多转出去一点（橡皮筋），和药丸的 focusPosition 同步。
        let dial = -(cur + rubber) * metrics.chipStep
        let step = metrics.tickStep
        // 刻度带和药丸带是两条平行的带，端头要齐平。药丸是**按颗离散**排的：
        // 最外那颗的中心落在 floor(chipSpan/chipStep) 颗处，再加半颗高度才是
        // 药丸带的真实上下沿。不能直接拿连续的 chipSpan 当边界——那个角度上
        // 并没有药丸，只剩一圈空气，刻度会白白伸出去一截。
        // 刻度半径比药丸小，同样的纵向高度要用更大的角（asin 反算）。
        let outerIndex = (metrics.chipSpan / metrics.chipStep).rounded(.down)
        let chipEdgeY = metrics.arcRadius * sin(outerIndex * metrics.chipStep) + metrics.chipHeight / 2
        // 再往里收两根刻度（tickStep = chipStep/2，所以正好是一颗药丸的高度）：
        // 齐平到药丸外沿时端头那几根已经很淡，留白反而更干净。
        let reach = max(0, min(metrics.tickSpan, asin(min(1, chipEdgeY / rt))) - 2 * step)
        let count = Int(ceil(reach / step)) + 2
        // 用「刻度序号」定位：rel = i*step + dial，序号随盘连续移动，
        // 长刻度的身份也跟着刻度走，不会在换序号时闪。
        let base = Int((-dial / step).rounded())
        // 选中段：以弧顶为中心、约一颗药丸宽（= 2 根刻度），用强调色标出当前项。
        let coreSpan = metrics.chipStep * 0.55

        return ZStack(alignment: .topLeading) {
            ForEach((base - count)...(base + count), id: \.self) { i in
                let rel = CGFloat(i) * step + dial
                if abs(rel) <= reach {
                    let a = layout.arcAngle(for: rel)
                    // t：0 = 弧顶正中，1 = 最外那一根。长度按它渐短，颜色不再渐淡。
                    let t = abs(rel) / reach
                    let isCore = abs(rel) <= coreSpan
                    // 衰减系数只管长度：0 = 不收，1 = 端点归零。
                    // 0.30（原 0.45）→ 最外一根还留 70% 长，两端渐短的节奏照旧。
                    let falloff: CGFloat = 1 - 0.30 * t
                    let len = isCore ? tickLineLength * 0.95
                                    : tickLineLength * falloff
                    let thick: CGFloat = isCore ? 3.9
                                       : (abs(i) % 3 == 0 ? 3.4 : tickLineWeight)
                    // 全部刻度做实：跟弧顶那三根 core 同一档不透明度（浅 0.78 / 深 0.50），
                    // 不再按 falloff 往两端淡出（小夭 12-07：只做实颜色，两端渐短不变）。
                    // 取色照旧：core 走主题色 tickAccent，其余走 themeInk。
                    let alpha: Double = scheme == .dark ? 0.50 : 0.78
                    let tint = isCore ? tickAccent : themeInk
                    Capsule()
                        .fill(tint.opacity(alpha))
                        .overlay(
                            Capsule()
                                .stroke(themeEdge.opacity(alpha * 0.5), lineWidth: 0.9)
                        )
                        .frame(width: len, height: thick)
                        .rotationEffect(.radians(a))
                        .position(x: center.x + cos(a) * rt, y: center.y + sin(a) * rt)
                }
            }
            // 固定中心刻度：永远停在弧顶正中（rel=0），不跟着 dial 转。
            // 动态刻度经过正中时会与它重合，但同色同材质，叠加后只是更实一点，
            // 不会像两根错位的线。用强调色加长加粗，作稳定的「当前项」标记。
            Capsule()
                .fill(tickAccent.opacity(scheme == .dark ? 0.75 : 0.92))
                .overlay(
                    Capsule()
                        .stroke(themeEdge.opacity(scheme == .dark ? 0.45 : 0.55), lineWidth: 0.9)
                )
                .frame(width: tickLineLength * 1.15, height: 3.9)
                .rotationEffect(.radians(angle))
                .position(x: center.x + cos(angle) * rt, y: center.y + sin(angle) * rt)
        }
        .allowsHitTesting(false)
    }

    /// 经典刻度：刻度重做之前的那套——铺满整条药丸带、几乎等长，
    /// 只靠透明度向两端渐隐，当前项靠弧顶那根更长的定标刻度认。
    ///
    /// 保留原版的辨识特征（通栏、长度只缩 12%、1.6 次幂渐隐），但范围
    /// 用和紧凑版同一套反算：按最外那颗药丸的外沿取，不再拿连续的
    /// chipSpan 当边界——那样上下会各多出一截空气。
    private var ticksClassic: some View {
        let rt = metrics.tickRadius
        let dial = -(cur + rubber) * metrics.chipStep
        let step = metrics.tickStep
        let outerIndex = (metrics.chipSpan / metrics.chipStep).rounded(.down)
        let chipEdgeY = metrics.arcRadius * sin(outerIndex * metrics.chipStep) + metrics.chipHeight / 2
        let half = min(metrics.tickSpan, asin(min(1, chipEdgeY / rt)))
        // 淡出起点跟药丸同一比例（chipFade / chipSpan），两端才不会比药丸露得多。
        let fadeStart = metrics.chipFade / metrics.chipSpan
        let count = Int(ceil(half / step)) + 2
        let base = Int((-dial / step).rounded())

        return ZStack(alignment: .topLeading) {
            ForEach((base - count)...(base + count), id: \.self) { i in
                let rel = CGFloat(i) * step + dial
                if abs(rel) <= half {
                    let a = layout.arcAngle(for: rel)
                    let t = abs(rel) / half
                    // dim 让中段实、两端略短；长度只缩 12%，保住「通栏」的观感。
                    let dim = 1 - t * t
                    // 端头虚化：fadeStart 之前原样，之后按 1.6 次幂渐隐到 0。
                    // 不然一列实线一直顶到扇区尽头，比药丸还抢眼。
                    let tail = max(0, (t - fadeStart) / (1 - fadeStart))
                    let vis = pow(1 - tail, 1.6)
                    // 浅色模式下黑刻度压在亮底上会显淡一截，起点抬到 0.75、
                    // 最深那根直接到实黑；深色模式反过来。
                    let inkBase: Double = scheme == .dark ? 0.42 : 0.75
                    let gain: Double = scheme == .dark ? 0.48 : 0.25
                    let w = tickLineLength * (0.88 + 0.12 * dim)
                    let h = abs(i) % 3 == 0 ? 3.9 : tickLineWeight
                    let bodyAlpha = (inkBase + gain * dim) * vis
                    Capsule()
                        .fill(themeInk.opacity(bodyAlpha))
                        .overlay(
                            Capsule()
                                .stroke(themeEdge.opacity(bodyAlpha * 0.55), lineWidth: 0.9)
                        )
                        .frame(width: w, height: h)
                        .rotationEffect(.radians(a))
                        .position(x: center.x + cos(a) * rt, y: center.y + sin(a) * rt)
                }
            }
            // 固定中心刻度：弧顶定标，比普通刻度长、更实。
            // 取色跟紧凑版同一套（tickAccent）：主题色开着就是页面色、
            // 关掉回墨色。原版这里是写死的墨色，但那样切到经典样式后
            // 「页面主题色」开关就完全没效果了，两个样式之间会断档。
            Capsule()
                .fill(tickAccent.opacity(0.9))
                .overlay(
                    Capsule()
                        .stroke(themeEdge.opacity(scheme == .dark ? 0.5 : 0.55), lineWidth: 0.9)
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
        // 过渡期整条带子顶替 items，焦点直接用带子坐标；静止时走原来的 focusPosition。
        // 这样翻页时药丸是沿弧连续滚过去的，而不是换内容后整层平移。
        let displayItems = stripItems ?? items
        let focus = stripItems == nil ? focusPosition : stripFocus
        let reach = Int(ceil(half / step)) + 1
        let low = max(0, Int(floor(focus)) - reach)
        let high = min(displayItems.count - 1, Int(ceil(focus)) + reach)

        return ZStack(alignment: .topLeading) {
            if low <= high {
                ForEach(low...high, id: \.self) { idx in
                    // 空档区不画药丸：焦点经过这段时弧上是空的，
                    // 保证旧页退干净之前新页不会露头，不会两页并排。
                    if stripGapRange?.contains(idx) != true {
                    let rel = (CGFloat(idx) - focus) * step
                    let ratio = abs(rel)
                    if ratio < half {
                        let tail = max(0, (ratio - fade) / max(half - fade, 0.0001))
                        // 选中 = 离游标最近的那颗。不能按「谁在弧顶」来判：
                        // 滚到两端时弧顶那颗已经不是选中的了。过渡期游标是带子里的
                        // stripSelected，静止时是 wheel.cur。
                        let cursor = stripItems == nil ? cur : CGFloat(stripSelected)
                        let selected = abs(CGFloat(idx) - cursor) < 0.5
                        // 滚到端头时选中那颗正好落在淡出区里，会淡成一块灰片。
                        // 它是当前要启动的那一颗，永远不许淡。
                        // 刻度的收尾是匀速的（长度线性到 55%、透明度线性到 16.5%），
                        // 药丸原来用 pow(1.6) 是先撑满再陡降的台阶，放在一起一个像斜坡
                        // 一个像断崖。改成线性之后两端是同一条斜坡，最外一格正好归零，
                        // 不会在可见边界上硬切。
                        let vis = selected ? 1 : (ratio <= fade ? 1 : 1 - tail)
                        chip(item: displayItems[idx], rel: rel, vis: vis,
                             isSelected: selected,
                             isDropTarget: stripItems == nil && dropTargetIndex == idx)
                    }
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
                    .foregroundStyle(chipInk.opacity(0.9))
            case .addFolder, .newFolder, .addFile, .newFile:
                gradientDisc(itemIconColors(item))
                Image(systemName: actionIcon(for: item.kind))
                    .font(.system(size: size * (item.kind == .newFolder || item.kind == .newFile ? 0.44 : 0.5), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.97))
            case .folder, .file:
                gradientDisc(itemIconColors(item))
                Image(systemName: item.kind == .folder ? "folder.fill" : fileGlyph(for: item))
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white.opacity(0.97))
            case .appPage:
                // 页落点药丸：用「一叠 app」的图标，跟文件夹/文件的自绘圆底同款。
                gradientDisc(itemIconColors(item))
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white.opacity(0.97))
            case .search:
                // 搜索入口：蓝色渐变圆底 + 放大镜，跟其它虚拟入口同款。
                gradientDisc([.blue, .cyan])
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
                    gradientDisc([item.color, item.deepColor])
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
                let ring: Color = dialAppearance.theme == .native
                    ? (dialAppearance.themeColor
                        ? PagePalette.color(for: pageIndex, scheme: scheme) : ink.opacity(0.9))
                    : dialAppearance.theme.accent
                ZStack {
                    if dialAppearance.theme == .neon {
                        Circle().strokeBorder(ring.opacity(0.32), lineWidth: 5)
                    } else if dialAppearance.theme == .sakura {
                        Circle().strokeBorder(ring.opacity(0.26), lineWidth: 4.5)
                    }
                    Circle().strokeBorder(ring, lineWidth: 2.2)
                }
            } else {
                Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            }
        }
    }

    /// 自绘图标的渐变圆底。深色模式下压暗、降饱和，免得高饱和色块在深色盘面上太跳；
    /// 浅色模式原样。只改圆底，叠在上面的白色符号不受影响。
    private func gradientDisc(_ colors: [Color]) -> some View {
        Circle()
            .fill(LinearGradient(colors: colors,
                                 startPoint: .topLeading,
                                 endPoint: .bottomTrailing))
            // 浅色主题（马卡龙）盘底是奶白，图标保持鲜亮不被深色模式压暗。
            .brightness(scheme == .dark && !dialAppearance.theme.isLight ? -0.38 : 0)
            .saturation(scheme == .dark && !dialAppearance.theme.isLight ? 0.6 : 1)
            // 非原生主题：叠一圈淡主题描边，让自绘图标也归到这套主题里；
            // 渐变本身保留（辨识不同文件/文件夹靠它），不动内容色。
            .overlay {
                if dialAppearance.theme != .native {
                    Circle().strokeBorder(dialAppearance.theme.chipStroke.opacity(0.45), lineWidth: 1)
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
        // 搜索药丸固定用 searchWidth：静息态和输入态同宽，点击时不会突然变长；
        // 也比满宽短一截，同时留得下「搜索…」占位文字和几个汉字的输入区。
        let isSearchField = searchActive && item.kind == .search
        let w = item.kind == .search ? metrics.searchWidth : chipWidth(for: shownName)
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

                    // 搜索态这颗药丸的文字交给覆盖在上面的 NSTextField，
                    // SwiftUI 这里留空，避免同一段文字画两遍。
                    if isSearchField {
                        Text("")
                    } else {
                        Text(shownName)
                            .font(.system(size: 14.5, weight: isSelected ? .medium : .regular))
                            .foregroundStyle((dialAppearance.theme == .native ? ink : dialAppearance.theme.chipText)
                                                .opacity(isSelected ? 1 : 0.82))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.leading, chipIconInset)
                .padding(.trailing, 12)
                .frame(width: w, height: h)
                // 图标药丸的玻璃底：用户要求这个面板永远存在、不能关，
                // 所以不受 dialAppearance.backdrop 控制；开关只管整盘那圈磨砂。
                .background { ChipBackdrop(radius: metrics.chipRadius, theme: dialAppearance.theme, scheme: scheme).equatable() }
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
            .shadow(color: dialAppearance.theme == .native
                        ? .black.opacity(scheme == .dark ? 0.26 : 0.14)
                        : dialAppearance.theme.chipGlow.opacity(0.7), radius: 12, y: 4)
            .environment(\.layoutDirection, layout.edge == .right ? .rightToLeft : .leftToRight)
            // 全实区（±chipFade 颗）保持 0.98；进了淡出区随 vis 线性收到 0.90。
            // 只做等比缩放，绝不压宽度——药丸装的是图标和文字，压宽会截字，
            // 那是缺陷不是风格。8% 是保守值：Cover Flow 那种 20% 在这盘上会显散。
            // 这样两条带的端头都是「逐渐收细」，而不是刻度收细、药丸齐头切断。
            .scaleEffect(isSelected ? 1.02 : 0.90 + 0.08 * vis)
            .opacity(vis)
            // 选中的药丸做动效（不改大小）：跟全局开关走呼吸或流光。
            // 浅色模式主题色开=当前页饱和深色彩光、关=墨色光；深色开=亮色光、关=白光。
            .modifier(ChipMotionModifier(active: isSelected,
                                         radius: metrics.chipRadius,
                                         style: dialAppearance.motionStyle,
                                         light: dialAppearance.theme == .native
                                            ? (dialAppearance.themeColor
                                                ? PagePalette.color(for: pageIndex, scheme: scheme)
                                                : Color.white)
                                            : dialAppearance.theme.accent,
                                         themeOn: dialAppearance.theme == .native
                                            ? dialAppearance.themeColor : true))

            // 搜索药丸：真输入框就是药丸内部的一块内容（占原来名称文字的位置）。
            // 它跟药丸共用 position / opacity / scale / rotation，滚出可见区时一起淡出，
            // 不会再出现「药丸没了、文字还钉在原地」的贴纸层。
            if isSearchField {
                let leftInset = chipIconInset + chipIconSize + 10
                let rightInset: CGFloat = 12
                let textWidth = max(w - leftInset - rightInset, 20)
                SearchFieldView(field: searchField, hint: searchHint,
                                theme: dialAppearance.theme)
                    .frame(width: textWidth, height: h)
                    // 内嵌后输入框按自身固有高度（约 18pt）在 h 高的框里居中，
                    // 文字天然落在药丸垂直中心，不需要旧版独立层的 9pt 下移补偿。
                    // 水平按 HStack 的 leading 图标 + 间距、trailing 12 对齐文字区。
                    .offset(x: (leftInset - rightInset) / 2)
                    // 全实区（±chipFade 颗）保持 0.98；进了淡出区随 vis 线性收到 0.90。
            // 只做等比缩放，绝不压宽度——药丸装的是图标和文字，压宽会截字，
            // 那是缺陷不是风格。8% 是保守值：Cover Flow 那种 20% 在这盘上会显散。
            // 这样两条带的端头都是「逐渐收细」，而不是刻度收细、药丸齐头切断。
            .scaleEffect(isSelected ? 1.02 : 0.90 + 0.08 * vis)
                    .opacity(vis)
                    .zIndex(2)
            }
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
        let barColor: Color = dialAppearance.theme == .native
            ? (dialAppearance.themeColor
                ? PagePalette.color(for: pageIndex, scheme: scheme) : ink.opacity(0.9))
            : dialAppearance.theme.accent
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
    /// 拨盘主题：非原生时页码点直接用主题强调色，不再走页面色板。
    var theme: DialTheme = .native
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
                        .foregroundStyle(theme == .native
                            ? (themeColor
                                ? PagePalette.color(for: pageIndex, scheme: scheme)
                                : ink.opacity(0.72))
                            : theme.accent)
                        .frame(width: vertical ? 18 : 28, height: vertical ? 28 : 18)
                }
            }
            // 竖条要做成「一条线」，窄边只给 4：条宽 = 点的横向 frame 10 + 8 = 18，
            // 圆角取半宽 9，正好是一条圆头胶囊。
            .padding(vertical ? EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4)
                              : EdgeInsets(top: 4, leading: 3, bottom: 4, trailing: 3))
            // 页码条玻璃底：图标面板的一部分，始终保留，不受整盘背景开关影响。
            .background { ChipBackdrop(radius: 9, tintScale: 0.55, theme: theme, scheme: scheme).equatable() }
            .overlay {
                // 一圈极淡的静态描边，跟拨盘里的页码条完全同款。
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(theme == .native
                                    ? ink.opacity(scheme == .dark ? 0.10 : 0.08)
                                    : theme.chipStroke.opacity(0.55), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.14 : 0.08), radius: 5, y: 2)
            // 拖动提前提示条：整块跟着全局开关走呼吸或流光（不是某一颗点）。
            // 流光配色跟药丸那套一致：浅色开=彩光/关=墨光，深色开=亮光/关=白光。
            .modifier(ChipMotionModifier(active: guideMotion,
                                         radius: 9,
                                         style: motionStyle,
                                         light: theme == .native
                                            ? (themeColor
                                                ? PagePalette.color(for: pageIndex, scheme: scheme)
                                                : Color.white)
                                            : theme.accent,
                                         themeOn: theme == .native ? themeColor : true))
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
            ? (theme == .native
                ? (themeColor ? PagePalette.color(for: index, scheme: scheme) : ink.opacity(0.9))
                : theme.accent)
            : ink.opacity(0.42)
        return Circle()
            .fill(fill)
            .frame(width: 5.5, height: 5.5)
            .scaleEffect(active ? 1.14 : 1)
            // 切页时当前点轻轻弹一下，明确交代「页变了」。页码点留在原地、
            // 不跟内容滑走，避免看着像整块指示牌也在翻页。「动效=关闭」时不弹。
            .animation(motionStyle == .off
                       ? nil
                       : .spring(response: 0.24, dampingFraction: 0.75),
                       value: active)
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
/// 把控制器持有的 NSTextField 嵌进 SwiftUI 视图树。
///
/// 关键：这个 NSView 是药丸的子视图，不再由控制器 `addSubview` 到 layer 上。
/// 药丸滑出可见区被 SwiftUI 移除时，输入框一起移除（文字自然跟着消失）；
/// 药丸淡出/缩放/旋转时，输入框被同一套 modifier 带着走。输入框实例由控制器
/// 持有，全局键盘事件仍直接喂它，accessory app 拿不到焦点的问题照旧绕过。
private struct SearchFieldView: NSViewRepresentable {
    let field: NSTextField
    let hint: String
    /// 非原生主题下药丸是暗底，输入文字/占位文字改走主题色，避免系统墨色融进背景。
    var theme: DialTheme = .native

    func makeNSView(context: Context) -> NSTextField {
        // 同一实例可能在退出/再进搜索时被 SwiftUI 重新挂上；先摘掉旧父视图，
        // 避免一个 NSView 同时挂在两处。
        if field.superview != nil { field.removeFromSuperview() }
        let hintColor: NSColor = theme == .native
            ? .placeholderTextColor
            : NSColor(theme.chipText).withAlphaComponent(0.55)
        field.placeholderAttributedString = NSAttributedString(
            string: hint,
            attributes: [.font: field.font as Any,
                         .foregroundColor: hintColor])
        if theme != .native {
            field.textColor = NSColor(theme.chipText)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        // 绝不在这里重置 stringValue / 选区：搜索时 SwiftUI 每帧都会重算 body，
        // 重置会把正在输入的文字和光标冲掉。输入内容只由 NSTextField 自己持有。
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
/// 按全局 motionStyle 调度到关闭 / 呼吸 / 流光，避免出现一处呼吸一处流光的混搭。
private struct ChipMotionModifier: ViewModifier {
    let active: Bool
    let radius: CGFloat
    let style: MotionStyle
    let light: Color
    let themeOn: Bool

    func body(content: Content) -> some View {
        if style == .off {
            // 关掉动效：原样返回，不挂任何 TimelineView / 光效层。
            content
        } else if style == .flow {
            content.modifier(ChipFlowModifier(active: active, radius: radius,
                                              light: light, themeOn: themeOn))
        } else {
            content.modifier(ChipBreathModifier(active: active, radius: radius))
        }
    }
}

/// 药丸玻璃底。滚动时 `cur` 每帧变化会让每颗药丸重建，但这一层的参数
/// （半径 / tint / 主题 / 深浅色）逐帧都不变——液态玻璃是最贵的合成单元，
/// 每帧重新提交就是滚动卡顿的主因。封成 Equatable 视图，调用处加 `.equatable()`，
/// SwiftUI 比对参数相同就直接跳过 body，玻璃层不再逐帧重绘。视觉零变化。
struct ChipBackdrop: View, Equatable {
    let radius: CGFloat
    /// tint 强度倍率。药丸里装着图标和名字，压得实一点才托得住；
    /// 页码条那种「空」的物件调到 0.55，否则一块实心黑片比里面三个点还抢眼。
    var tintScale: Double = 1
    /// 主题：原生完全走原来的系统玻璃；霓虹/樱花换成主题底色 + 描边 + 外发光。
    var theme: DialTheme = .native
    /// 显式传入而非 @Environment：Equatable 只比较存储属性，环境值进不来比对；
    /// 外观切换时靠这个值变化触发重算（跟 DialBackdrop 同一套做法）。
    var scheme: ColorScheme = .light

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    private var glassTint: Color {
        if theme != .native { return theme.chipTint.opacity(tintScale) }
        return scheme == .dark ? Color.black.opacity(0.38 * tintScale)
                               : Color.white.opacity(0.24 * tintScale)
    }
    private var fallbackFill: Color {
        if theme != .native { return theme.chipTint.opacity(min(1, tintScale + 0.15)) }
        return scheme == .dark ? Color.black.opacity(0.42 * tintScale)
                               : Color.white.opacity(0.55 * tintScale)
    }

    var body: some View {
        if theme == .native {
            fillLayer
        } else {
            ZStack {
                fillLayer
                shape.strokeBorder(theme.chipStroke, lineWidth: 1.2)
            }
            // 主题光晕：霓虹青、樱花粉。放在玻璃底外面，跟外层黑影叠出「发光 + 立体」。
            .shadow(color: theme.chipGlow, radius: 9, y: 0)
        }
    }

    @ViewBuilder
    private var fillLayer: some View {
        if #available(macOS 26.0, *) {
            // Tungsten Edge 的视图级那一层：.materialActiveAppearance(.active)
            // + appearsActive 缺一不可。贴边面板永远成不了 key window、NSApp 也不活跃，
            // 不把这两句钉住，系统会把液态玻璃降级成一块厚白磨砂 —— 看着「完全没有玻璃感」。
            shape
                .fill(.clear)
                .glassEffect(.regular.tint(glassTint).interactive(false), in: shape)
                .materialActiveAppearance(.active)
                .environment(\.appearsActive, true)
        } else {
            shape
                .fill(fallbackFill)
                .overlay {
                    if theme == .native {
                        shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                    }
                }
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
    /// 文件夹页是「移出收纳盘」，文件收藏页是「移出收藏」，app 页是「从本页移除」。
    var removeTitle: String = L("移出收纳盘")
    var removeIcon: String = "folder.badge.minus"
    /// 自动页的 app 移不掉，只留「在访达中显示」一行。
    var showsRemove: Bool = true
    @ObservedObject var state = FolderActionMenuState()

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 1) {
            row(0, icon: "folder", title: L("在访达中显示"), action: onShowInFinder)
            if showsRemove {
                row(1, icon: removeIcon, title: removeTitle, action: onRemove)
            }
        }
        .frame(width: 120)
        .padding(5)
        // 半径取内容高度的一半，做成跟药丸同款胶囊；少一行时半径也收一半。
        // tint 用药丸的满档。
        .background { ChipBackdrop(radius: showsRemove ? 30 : 15, scheme: scheme).equatable() }
        .overlay {
            RoundedRectangle(cornerRadius: showsRemove ? 30 : 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.10), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.18), radius: 10, y: 4)
    }

    @ViewBuilder
    private func row(_ idx: Int, icon: String, title: String, action: @escaping () -> Void) -> some View {
        // 图标+文字作为一组整体居中，两行中轴线对齐；高亮胶囊仍是整行宽。
        // 图标固定 15pt，即使某行图标缺失也不会把文字挤偏。
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.78))
                .frame(width: 15)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.92))
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 8)
        .frame(height: 24)
        // 高亮胶囊左右各缩进 5pt、高度贴着行高，四周留缝，不顶外框玻璃边。
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(state.hovered == idx ? Color.accentColor.opacity(0.38) : Color.clear)
                .padding(.horizontal, 5)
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
                Text(String(format: L("把「%@」加入哪一页？"), appName))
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
                        Text(String(format: L("%d 个 app"), page.appCount))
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
                Text(L("取消"))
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
        .background { ChipBackdrop(radius: 14, scheme: scheme).equatable() }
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
