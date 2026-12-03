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

// MARK: - 汇总

print("\n────────────────────────")
print("PASS \(passCount)  FAIL \(failCount)")
if failCount > 0 { exit(1) }
