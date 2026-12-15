import Foundation
import CoreGraphics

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
// 改名后 slide:// 是新 scheme，旧 sidle:// 保持兼容。
expect("slide:// 裸 → reveal", SidleCommand.parse(URL(string: "slide://")!) == .reveal)
expect("slide://launch → .launch", SidleCommand.parse(URL(string: "slide://launch/com.apple.Safari")!) == .launch("com.apple.Safari"))
expect("slide://page → .page", SidleCommand.parse(URL(string: "slide:///page/%E5%8A%9E%E5%85%AC")!) == .page("办公"))
// 防乱七八糟的 URL 被当成命令误触发。
expect("非 sidle/slide scheme → nil", SidleCommand.parse(URL(string: "https://example.com")!) == nil)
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

section("Wheel.gestureAdvance（少药丸限流 / 多药丸 1:1）")

// 多药丸：一帧对齐 target，跟手手感不改。
expect("多药丸一帧对齐", Wheel.gestureAdvance(cur: 0, target: 3, count: 9) == 3)
expect("空页一帧对齐", Wheel.gestureAdvance(cur: 0, target: 3, count: 0) == 3)
// 少药丸：大位移分帧推进，每帧最多半格；总位移不变、灵敏度不变。
expect("少药丸限半格", Wheel.gestureAdvance(cur: 0, target: 3, count: 5) == 0.5)
expect("少药丸反向限半格", Wheel.gestureAdvance(cur: 2, target: 0, count: 5) == 1.5)
expect("少药丸小位移不限", Wheel.gestureAdvance(cur: 0.3, target: 0.5, count: 5) == 0.5)
// 边界：阈值两侧各归一边，避免 7/8 颗之间跳变。
expect("7 颗限流", Wheel.gestureAdvance(cur: 0, target: 3, count: 7) == 0.5)
expect("8 颗跟手", Wheel.gestureAdvance(cur: 0, target: 3, count: 8) == 3)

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

// MARK: - Sidle → Slide 迁移

section("Migration（改名迁移）")

expect("旧目录名常量", Migration.legacyShelfName == "Sidle 收藏")
expect("新目录名常量", Migration.shelfName == "Slide 收藏")
expect("旧 bundle id 常量", Migration.legacyBundleID == "com.hushixiong.Orbit")
// 防存档路径只换了一半：整段绝对路径里的目录名必须完整替换。
let oldJSON = #"[{"filePaths":["/Users/x/Sidle 收藏/a.png"],"folderPaths":["/Users/x/Sidle 收藏/sub"]}]"#
let newJSON = Migration.rewriteShelfPath(oldJSON)
expect("存档旧目录全部换新", !newJSON.contains("Sidle 收藏"))
expect("存档新目录正确", newJSON.contains("/Users/x/Slide 收藏/a.png")
       && newJSON.contains("/Users/x/Slide 收藏/sub"))
expect("无旧目录名时原样返回", Migration.rewriteShelfPath("{\"a\":1}") == "{\"a\":1}")

// 改名表 key 是药丸 id：文件 / 文件夹药丸的 id 是绝对路径，带旧目录名。
// 只换值不换 key 的话，这些药丸改过的名字升级后就丢了。
let renamed = Migration.rewriteCustomNameKeys([
    "/Users/x/Sidle 收藏/a.png": "合同",
    "com.apple.Safari": "浏览器",
])
expect("改名表：旧路径 key 换成新目录", renamed["/Users/x/Slide 收藏/a.png"] == "合同")
expect("改名表：旧 key 不再存在", renamed["/Users/x/Sidle 收藏/a.png"] == nil)
expect("改名表：app 的 bundle id 原样保留", renamed["com.apple.Safari"] == "浏览器")
expect("改名表：条数不变", renamed.count == 2)

section("SearchCoordinator 键盘钩子兜底")

// 防系统在回调超时 / 用户强制禁用后停掉 tap，搜索框从此打不出字。
expect("回调超时要重开 tap", SearchCoordinator.tapNeedsReenable(.tapDisabledByTimeout))
expect("用户禁用要重开 tap", SearchCoordinator.tapNeedsReenable(.tapDisabledByUserInput))
expect("普通按键不重开", !SearchCoordinator.tapNeedsReenable(.keyDown))

// 防搜索态把 ⌘Q / ⌘W / ⌘Tab 一起吞掉，看起来像 App 卡死。
expect("⌘Q 放行", SearchCoordinator.commandShortcutPassesThrough(keyCode: 12))
expect("⌘W 放行", SearchCoordinator.commandShortcutPassesThrough(keyCode: 13))
expect("⌘Tab 放行", SearchCoordinator.commandShortcutPassesThrough(keyCode: 48))
// 防编辑类快捷键被放走：⌘V 粘贴、⌘A 全选、⌘C 复制仍要进输入框。
expect("⌘V 不放行", !SearchCoordinator.commandShortcutPassesThrough(keyCode: 9))
expect("⌘A 不放行", !SearchCoordinator.commandShortcutPassesThrough(keyCode: 0))
expect("⌘C 不放行", !SearchCoordinator.commandShortcutPassesThrough(keyCode: 8))

// MARK: - 汇总

print("\n────────────────────────")
print("PASS \(passCount)  FAIL \(failCount)")
if failCount > 0 { exit(1) }
