import Foundation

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
expect("恰好一颗", fileChips.count == 1)
expect("id 带 __file_drop__ 前缀", fileChips[0].id == "__file_drop__")
expect("kind 是 addFile", fileChips[0].kind == .addFile)
expect("名字是添加文件", fileChips[0].name == "添加文件")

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
let oneTau = Wheel.coastStep(cur: 0, toward: 1, count: 8, dt: Wheel.coastTau)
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

section("Wheel.settleTarget（顺滚动方向落位，不回拽）")

// 滚了小半格：顺向走到下一格，不再被 rounded 拽回原格（阻尼感来源）。
expect("正向小滚进一格", Wheel.settleTarget(0.3, direction: 1, count: 8) == 1)
expect("反向小滚退一格", Wheel.settleTarget(0.7, direction: -1, count: 8) == 0)
expect("正向过半仍进一格", Wheel.settleTarget(2.6, direction: 1, count: 8) == 3)
expect("反向过半仍退一格", Wheel.settleTarget(2.6, direction: -1, count: 8) == 2)
// 极小位移（误触）不算滚动，回原格。
expect("极小位移回原格", Wheel.settleTarget(2.05, direction: 1, count: 8) == 2)
expect("已在整数格不动", Wheel.settleTarget(3, direction: -1, count: 8) == 3)
// 边界钳制：顺向不能越过 count-1，反向不能小于 0。
expect("尾端顺向不越界", Wheel.settleTarget(6.8, direction: 1, count: 8) == 7)
expect("头端反向不越界", Wheel.settleTarget(0.2, direction: -1, count: 8) == 0)
expect("单页恒落 0", Wheel.settleTarget(0.3, direction: 1, count: 1) == 0)

// MARK: - 汇总

print("\n────────────────────────")
print("PASS \(passCount)  FAIL \(failCount)")
if failCount > 0 { exit(1) }
