import Foundation
import QuartzCore

// Sidle 纯函数测试（Tier 3）。与 Sources/*.swift 一起编进同一个可执行文件，
// 因此 internal 类型直接可见，不需要 @testable import，也不拆 module。
// 编译时使用 -D SIDLE_TESTS：Sources/App.swift 的 @main 被条件掉，
// 这里作为唯一的顶层入口。

private var passCount = 0
private var failCount = 0

private func section(_ name: String) {
    print("\n== \(name) ==")
}

/// 断言。每条调用点的注释写明「防哪个 bug 复发」。
private func expect(_ label: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        passCount += 1
        print("  PASS  \(label)")
    } else {
        failCount += 1
        print("  FAIL  \(label)")
    }
}

// MARK: - 锚点 / 尺寸档位

section("Anchor / RingMetrics 档位")

// 防 restorePreferences 里 rawValue 直接进来的脏数据：非法值必须被拒，不能带出越界 anchor。
expect("sideAnchors 恰好 6 项（左右各上中下）", Anchor.sideAnchors.count == 6)
expect("sideAnchors 只含左/右边缘", Anchor.sideAnchors.allSatisfy { $0.edge == .left || $0.edge == .right })
expect("未开放的 topCenter 不在 sideAnchors 里", !Anchor.sideAnchors.contains(.topCenter))
expect("非法 rawValue 返回 nil", Anchor(rawValue: "leftMiddle") == nil)

// 防偏好文件里 size 被手改成任意字符串导致拨盘尺寸错乱。
expect("preset small", RingMetrics.preset("small") == .small)
expect("preset large", RingMetrics.preset("large") == .large)
expect("preset 非法值回 medium", RingMetrics.preset("huge") == .medium)
expect("presetName 往返一致", RingMetrics.preset("large").presetName == "large")
expect("默认 presetName 是 medium", RingMetrics().presetName == "medium")

// MARK: - 几何 clamp

section("RingMetrics.focusPosition（滚动两端 clamp）")

let m = RingMetrics()
// 防拨盘滚到头时选中项不贴端头、上面空一格（edgePad 被绕过的老 bug）。
expect("头端夹到 edgePad", m.focusPosition(cur: -5, rubber: 0, count: 9) == m.edgePad)
expect("尾端夹到 last-edgePad", m.focusPosition(cur: 99, rubber: 0, count: 9) == CGFloat(8) - m.edgePad)
// 防 rubber 把选中项也带偏：rubber 只影响视觉，clamp 之后再加。
expect("rubber 叠加在 clamp 之后", m.focusPosition(cur: 99, rubber: 1.5, count: 9) == CGFloat(8) - m.edgePad + 1.5)
// 防药丸数少于可见槽位时硬贴边导致一边死空（少项居中分支）。
expect("少项不夹，直接 cur+rubber", m.focusPosition(cur: 1, rubber: 2, count: 5) == 3)

// MARK: - 配置类型还原

section("ConfigTransfer 偏好类型还原")

// 防导出时 Bool 被写成 "1"/"yes" 后导入读不回来（bool(forKey:) 读到 0）。
expect("true 文本 → true", ConfigTransfer.restoredBool("true"))
expect("1 文本 → true", ConfigTransfer.restoredBool("1"))
expect("yes 文本 → true", ConfigTransfer.restoredBool("YES"))
expect("false 文本 → false", !ConfigTransfer.restoredBool("false"))
expect("空文本 → false", !ConfigTransfer.restoredBool(""))
expect("乱文本 → false", !ConfigTransfer.restoredBool("maybe"))
// 防数值型偏好导入非法文本时变成 NaN / 崩溃。
expect("合法小数 → Double", ConfigTransfer.restoredDouble("0.14") == 0.14)
expect("合法整数 → Double", ConfigTransfer.restoredDouble("42") == 42)
expect("非法文本 → 0", ConfigTransfer.restoredDouble("abc") == 0)
expect("空文本 → 0", ConfigTransfer.restoredDouble("") == 0)

// MARK: - URL 解析

section("SidleCommand.parse（sidle:// scheme）")

// 防裸 sidle:// 不呼出、以及 sidle:///launch/x 这种三斜杠写法解析不到。
expect("裸 sidle:// → reveal", SidleCommand.parse(URL(string: "sidle://")!) == .reveal)
expect("sidle://open → reveal", SidleCommand.parse(URL(string: "sidle://open")!) == .reveal)
expect("sidle://show → reveal", SidleCommand.parse(URL(string: "sidle://show")!) == .reveal)
expect("sidle://page 无参 → reveal", SidleCommand.parse(URL(string: "sidle://page")!) == .reveal)
// 防中文页名百分号编码后解析成乱码（removingPercentEncoding 漏掉）。
expect("sidle://page/中文 → .page", SidleCommand.parse(URL(string: "sidle:///page/%E4%B8%AD%E6%96%87")!) == .page("中文"))
expect("sidle://launch/bundleID → .launch", SidleCommand.parse(URL(string: "sidle://launch/com.apple.Safari")!) == .launch("com.apple.Safari"))
expect("三斜杠 launch 同解", SidleCommand.parse(URL(string: "sidle:///launch/com.apple.Safari")!) == .launch("com.apple.Safari"))
expect("app 动词别名 → .launch", SidleCommand.parse(URL(string: "sidle://app/com.apple.Safari")!) == .launch("com.apple.Safari"))
expect("动词大小写不敏感", SidleCommand.parse(URL(string: "sidle://LAUNCH/x")!) == .launch("x"))
// 防乱七八糟的 URL 被当成命令误触发。
expect("非 sidle scheme → nil", SidleCommand.parse(URL(string: "https://example.com")!) == nil)
expect("未知动词 → nil", SidleCommand.parse(URL(string: "sidle://frobnicate/x")!) == nil)

// MARK: - 拖拽落点纯函数（Tier 2④ 前置安全网）

section("pageDotsSize（拖文件时的页码圆点条）")

// 防 >5 页时圆点条仍逐页铺开、超出拨盘长度（老版折叠阈值写错）。
expect("竖排 1 页 18×17", RingController.pageDotsSize(pageCount: 1, vertical: true) == CGSize(width: 18, height: 17))
expect("竖排 5 页逐页 11px", RingController.pageDotsSize(pageCount: 5, vertical: true) == CGSize(width: 18, height: 5 * 11 + 6))
expect("竖排 6 页折叠成固定尺寸", RingController.pageDotsSize(pageCount: 6, vertical: true) == CGSize(width: 26, height: 34))
expect("横排 5 页逐页 10px", RingController.pageDotsSize(pageCount: 5, vertical: false) == CGSize(width: 5 * 10 + 6, height: 19))
expect("横排 6 页折叠成固定尺寸", RingController.pageDotsSize(pageCount: 6, vertical: false) == CGSize(width: 34, height: 26))
// 防 count=0 时 height 为负导致窗口 frame 翻转。
expect("0 页尺寸非负", {
    let s = RingController.pageDotsSize(pageCount: 0, vertical: true)
    return s.width > 0 && s.height >= 0
}())

section("dotsCenter（四边落点中心）")

let dm = RingMetrics()
let dInset = dm.cardInset + 8
// 防换边后圆点条跑到窗口外：四边都按 cardInset+8 往内缩，取各自布局尺寸的中轴。
let dl = BandLayout(edge: .left, metrics: dm)
let dr = BandLayout(edge: .right, metrics: dm)
let db = BandLayout(edge: .bottom, metrics: dm)
let dt = BandLayout(edge: .top, metrics: dm)
expect("贴左", RingController.dotsCenter(layout: dl, metrics: dm) == CGPoint(x: dInset, y: dl.size.height / 2))
expect("贴右", RingController.dotsCenter(layout: dr, metrics: dm) == CGPoint(x: dr.size.width - dInset, y: dr.size.height / 2))
expect("贴下", RingController.dotsCenter(layout: db, metrics: dm) == CGPoint(x: db.size.width / 2, y: db.size.height - dInset))
expect("贴上", RingController.dotsCenter(layout: dt, metrics: dm) == CGPoint(x: dt.size.width / 2, y: dInset))
// 纵向和横向的居中轴不同，防四边共用一套坐标。
expect("竖边居 y 中", {
    let l = BandLayout(edge: .left, metrics: dm)
    return RingController.dotsCenter(layout: l, metrics: dm).y == l.size.height / 2
}())
expect("横边居 x 中", {
    let l = BandLayout(edge: .bottom, metrics: dm)
    return RingController.dotsCenter(layout: l, metrics: dm).x == l.size.width / 2
}())

section("appPageDropChipItems（拖 .app 的可编辑页落点）")

// 防拖 app 时自动页/文件夹页/文件页也变成落点，app 被塞进不该去的地方。
let pages: [OrbitPanel] = [
    .all, .recent, .frequent,
    OrbitPanel(id: "p1", name: "工作", appIDs: ["a"]),
    .folder(id: "f1", name: "收纳", paths: ["/tmp"]),
    .files(id: "ff1", name: "文件", paths: []),
    OrbitPanel(id: "p2", name: "空页", appIDs: [])
]
let chips = RingController.appPageDropChipItems(from: pages)
// 防把 app 拖进来后松手时按 chip id 找不到原页（前缀是认页的唯一凭据）。
expect("只留 appIDs != nil 的页", chips.count == 2)
expect("页 id 带 __apppage_drop__ 前缀", chips.map(\.id) == ["__apppage_drop__p1", "__apppage_drop__p2"])
expect("页名原样保留", chips.map(\.name) == ["工作", "空页"])
expect("空 appIDs 的页也可选", chips[1].kind == .appPage)
// 防 hue 全 0 导致落点药丸颜色一样、看不出是哪一页。
expect("hue 按页数均分", chips[0].hue == 0 && chips[1].hue == 0.5)
expect("全是自动页时无落点", RingController.appPageDropChipItems(from: [.all, .recent]).isEmpty)

section("fileDropChipItems（拖普通文件的落点）")

// 防落点药丸被当成普通 app 启动 / 或 id 对不上导致松手认不出。
let fileChips = RingController.fileDropChipItems()
expect("恰好两颗（收录 + 隔空投送）", fileChips.count == 2)
expect("第一颗 id 是 __file_drop__", fileChips[0].id == "__file_drop__")
expect("第一颗 kind 是 addFile", fileChips[0].kind == .addFile)
expect("第一颗名字是添加文件", fileChips[0].name == "添加文件")
expect("第二颗 id 是 __airdrop_drop__", fileChips[1].id == "__airdrop_drop__")
expect("第二颗 kind 也是 addFile（复用渲染）", fileChips[1].kind == .addFile)
expect("第二颗名字是隔空投送", fileChips[1].name == "隔空投送")
expect("第二颗 hue 与第一颗不同（便于分辨）", fileChips[0].hue != fileChips[1].hue)
expect("只有第二颗被认成隔空投送", RingController.isAirDropChip(fileChips[1])
       && !RingController.isAirDropChip(fileChips[0]))

// MARK: - 滚动推进纯核（Wheel）

section("Wheel.accumulateTarget（目标值累积与钳制）")

// 防越界后选中项落到不存在的格、空页算出负坐标。
expect("中间位置正常累加", Wheel.accumulateTarget(0.2, delta: 0.3, count: 5) == 0.5)
expect("往头钳到 0", Wheel.accumulateTarget(0.2, delta: -1, count: 5) == 0)
expect("往尾钳到 count-1", Wheel.accumulateTarget(4.8, delta: 1, count: 5) == 4)
expect("空页恒为 0", Wheel.accumulateTarget(0, delta: 3, count: 0) == 0)
expect("单页恒为 0", Wheel.accumulateTarget(0, delta: 3, count: 1) == 0)

section("Wheel.projectLanding（投影落点）")

// 防甩动落点差半格 / 静止时误启动滑行。
expect("零速度不滑且落点不变", Wheel.projectLanding(target: 2, v0: 0, count: 8).landing == 2)
expect("零速度 shouldCoast=false", !Wheel.projectLanding(target: 2, v0: 0, count: 8).shouldCoast)
let forwardLanding = Wheel.projectLanding(target: 0, v0: 2.5, count: 8)
expect("向前甩投影 1.25 格落到 1", forwardLanding.landing == 1)
expect("向前甩启动滑行", forwardLanding.shouldCoast)
let backLanding = Wheel.projectLanding(target: 3, v0: -2.5, count: 8)
expect("向后甩落到 2", backLanding.landing == 2)
expect("投影不足半格不滑", !Wheel.projectLanding(target: 2, v0: 0.6, count: 8).shouldCoast)
expect("落点撞头钳到 0", Wheel.projectLanding(target: 0, v0: -2.5, count: 8).landing == 0)
expect("落点撞尾钳到 count-1", Wheel.projectLanding(target: 7, v0: 2.5, count: 8).landing == 7)
expect("空页落点恒为 0", Wheel.projectLanding(target: 0, v0: 2.5, count: 0).landing == 0)

section("Wheel.coastStep（滑行推进与帧率无关）")

// 防丢帧时步长跳变、终点留亚像素尾巴、count 中途变小冲出边界。
let oneTau = Wheel.coastStep(cur: 0, toward: 1, count: 8, dt: 0.499)
expect("过 τ 走 63.2%", abs(oneTau.cur - 0.632) < 0.002)
expect("过 τ 衰减到 1/e", abs(oneTau.decay - 0.3679) < 0.001)
expect("一帧未到终点不落位", !oneTau.settled)
let nearEnd = Wheel.coastStep(cur: 9.999, toward: 10, count: 12, dt: 1.0 / 120.0)
expect("距终点 0.004 内落位", nearEnd.settled && nearEnd.cur == 10)
let overEdge = Wheel.coastStep(cur: 8, toward: 9, count: 3, dt: 1.0 / 60.0)
expect("count 中途变小撞边界即落位", overEdge.settled)
var fastCur: CGFloat = 0
var slowCur: CGFloat = 0
for _ in 0..<2 { fastCur = Wheel.coastStep(cur: fastCur, toward: 10, count: 12, dt: 1.0 / 60.0).cur }
for _ in 0..<4 { slowCur = Wheel.coastStep(cur: slowCur, toward: 10, count: 12, dt: 1.0 / 120.0).cur }
expect("60Hz 两帧 ≈ 120Hz 四帧", abs(fastCur - slowCur) < 0.0001)

section("Wheel.ease（帧率归一化）")

// 防帧率波动时收敛忽快忽慢（Timer 时代的旧病）。
let frame = 1.0 / 60.0
expect("60Hz 基准等于原系数", abs(Wheel.ease(0.4, dt: frame) - 0.4) < 1e-9)
expect("两帧按平方收敛", abs(Wheel.ease(0.4, dt: frame * 2) - 0.64) < 1e-9)
expect("极小 dt 夹到 0.25 帧", abs(Wheel.ease(0.4, dt: 0.0001) - (1 - pow(0.6, 0.25))) < 1e-9)
expect("超大 dt 夹到 8 帧", abs(Wheel.ease(0.4, dt: 5) - (1 - pow(0.6, 8))) < 1e-9)

// MARK: - 药丸带（图层驱动）：可见范围与摆放
//
// 滚动物理没动（上面 Wheel 的断言原样通过）；这里锁住的是「哪些索引出药、每颗多透明」
// ——公式从原来 RingView.chips 的 ForEach 逐字搬来，断言防迁移时抄错。

section("ChipBandMath.visibleIndices")

let band = RingMetrics.medium
func bandIndices(_ focus: CGFloat, _ count: Int, gap: ClosedRange<Int>? = nil) -> [Int] {
    ChipBandMath.visibleIndices(focus: focus, count: count, span: band.chipSpan,
                                fade: band.chipFade, step: band.chipStep, gap: gap)
}
let midBand = bandIndices(10, 30)
expect("焦点居中时可见区关于焦点对称", midBand.first.map { 10 - $0 } == midBand.last.map { $0 - 10 })
expect("可见索引相邻连续、升序", zip(midBand, midBand.dropFirst()).allSatisfy { $1 == $0 + 1 })
expect("可见索引全部落在半程以内", midBand.allSatisfy { abs((CGFloat($0) - 10) * band.chipStep) < band.chipSpan })
expect("半程外的第一颗不出药", abs(CGFloat(midBand.first! - 1 - 10) * band.chipStep) >= band.chipSpan
       && abs(CGFloat(midBand.last! + 1 - 10) * band.chipStep) >= band.chipSpan)
expect("滚到头部不出现负索引", bandIndices(0, 30).first == 0)
expect("橡皮筋拉过头部也不出现负索引", bandIndices(-0.6, 30).first == 0)
expect("滚到尾部不越过 count-1", bandIndices(29, 30).last == 29)
expect("空页不出药", bandIndices(0, 0).isEmpty)
expect("非法焦点不出药", bandIndices(.nan, 30).isEmpty && bandIndices(.infinity, 30).isEmpty)
let gappedBand = bandIndices(3, 12, gap: 3...5)
expect("翻页空档区的索引不出药", !gappedBand.contains { (3...5).contains($0) })
expect("空档两侧照常出药", gappedBand.contains(2) && gappedBand.contains(6))

section("ChipBandMath.placement")

func bandPlacement(_ index: Int, focus: CGFloat, cursor: CGFloat) -> ChipBandMath.Placement {
    ChipBandMath.placement(index: index, focus: focus, cursor: cursor,
                           span: band.chipSpan, fade: band.chipFade, step: band.chipStep)
}
let atFocus = bandPlacement(10, focus: 10, cursor: 10)
expect("焦点处 rel=0、选中、不透明、层序最高",
       atFocus.rel == 0 && atFocus.selected && atFocus.vis == 1 && atFocus.z == 100)
let leftHalf = bandPlacement(10, focus: 10.4, cursor: 10.4)
let rightHalf = bandPlacement(11, focus: 10.4, cursor: 10.4)
expect("游标 10.4：第 10 颗选中、第 11 颗不选中", leftHalf.selected && !rightHalf.selected)
expect("全实区（≤chipFade）不淡", leftHalf.vis == 1 && rightHalf.vis == 1)
let farChip = bandPlacement(14, focus: 10, cursor: 10)
let expectFar = 1 - (4 * band.chipStep - band.chipFade) / (band.chipSpan - band.chipFade)
expect("淡出区按线性收", abs(farChip.vis - expectFar) < 1e-9)
expect("层序：离焦点越近越在上", atFocus.z > leftHalf.z && leftHalf.z > farChip.z && farChip.z > 0)
let edgeSel = bandPlacement(10, focus: 13.5, cursor: 10)
expect("滚到端头时选中项不淡", edgeSel.selected && edgeSel.vis == 1)
let stripSel = bandPlacement(5, focus: 5.4, cursor: 5)
expect("翻页过渡期选中跟游标走", stripSel.selected && !bandPlacement(6, focus: 5.4, cursor: 5).selected)

section("ChipBandMath.centeredTransform")

// 防药丸的旋转 / 缩放绕到角上去：AppKit layer-backed 视图的 anchorPoint 不保证是中心。
// CATransform3D 是行向量约定：x' = m11·x + m21·y + m41，y' = m12·x + m22·y + m42。
func moved(_ t: CATransform3D, _ x: CGFloat, _ y: CGFloat) -> (CGFloat, CGFloat) {
    (t.m11 * x + t.m21 * y + t.m41, t.m12 * x + t.m22 * y + t.m42)
}
let cellSize = CGSize(width: 100, height: 40)
let anchors = [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.2, y: 0.8)]
for (n, anchor) in anchors.enumerated() {
    let t = ChipBandMath.centeredTransform(rotation: .pi / 2, scale: 1, size: cellSize, anchor: anchor)
    let cx = (0.5 - anchor.x) * cellSize.width
    let cy = (0.5 - anchor.y) * cellSize.height
    let c = moved(t, cx, cy)
    expect("anchorPoint \(n)：旋转绕视图中心", hypot(c.0 - cx, c.1 - cy) < 1e-6)
}
let quarter = ChipBandMath.centeredTransform(rotation: .pi / 2, scale: 0.5,
                                             size: cellSize, anchor: CGPoint(x: 0.5, y: 0.5))
let turned = moved(quarter, 10, 0)
expect("旋转 90° 落到另一条轴上，缩放 0.5 后距离减半",
       abs(turned.0) < 1e-9 && abs(abs(turned.1) - 5) < 1e-9)

// MARK: - 汇总

print("\n────────────────────────")
print("PASS \(passCount)  FAIL \(failCount)")
if failCount > 0 { exit(1) }
