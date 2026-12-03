import AppKit
import SwiftUI

// MARK: - 首次引导 / 使用指南
//
// 一套页面两种入口：首次启动自动弹（记 orbit.onboardingDone），设置→关于「使用指南」随时重开。
// 整窗液态玻璃，跟设置面板同款视觉；左侧 SwiftUI 手绘拨盘示意，右侧文案，底部胶囊翻页。

/// 引导完成标记：只在首次启动时写，设置里重开不再写。
enum OnboardingKey {
    static let done = "orbit.onboardingDone"
}

/// 四页内容。index 用于小圆点与左右按钮。
private struct OnboardingPage: Identifiable {
    let id = UUID()
    let kicker: String
    let title: String
    let body: String
    let art: ArtKind

    enum ArtKind { case welcome, hotkey, drag, search }
}

private let onboardingPages: [OnboardingPage] = [
    .init(kicker: L("欢迎"), title: L("把常用的，放在手边"),
          body: L("Sidle 贴着屏幕边缘待命。一个热键或一次悬停，常用的 app、文件和文件夹就沿边展开。"),
          art: .welcome),
    .init(kicker: L("呼出与切页"), title: L("一键呼出，滚动切换"),
          body: L("按 ⌥空格 呼出拨盘，滚轮沿边滑动挑 app，点一下启动。左右滑动还能翻到下一页。"),
          art: .hotkey),
    .init(kicker: L("拖拽整理"), title: L("拖进去收好，拖出去移除"),
          body: L("把 app 或文件直接拖到拨盘上就归到当前页；反过来拖出去就移除。长按可拖到别的页。"),
          art: .drag),
    .init(kicker: L("搜索与更多"), title: L("第一颗，搜遍所有"),
          body: L("最近页搜 app，文件页搜全部收藏文件。设置 → 关于 里能随时打开「使用指南」再看一遍。"),
          art: .search),
]

/// 翻页状态：本机裸 swiftc 下 @State 宏起不来（项目里其它视图同理），用 ObservableObject。
final class OnboardingState: ObservableObject {
    @Published var index = 0
}

// MARK: - 视图

struct OnboardingView: View {
    /// true = 首次引导（关闭时写 done 标记）；false = 从菜单栏打开的使用指南。
    let isFirstRun: Bool
    let onFinish: () -> Void

    @ObservedObject var state: OnboardingState
    @Environment(\.colorScheme) private var scheme

    private var index: Int { state.index }
    private var page: OnboardingPage { onboardingPages[index] }
    private var isLast: Bool { index == onboardingPages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部留出标题栏高度：交通灯落在窗口内的玻璃上，不再骑在边框圆角上。
            Color.clear.frame(height: 28)

            HStack(spacing: 0) {
                artPane
                    .frame(width: 300)
                textPane
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 340)

            Divider().opacity(0.25)

            HStack(spacing: 12) {
                // 小圆点：当前页拉长成胶囊，可点击跳页。
                HStack(spacing: 5) {
                    ForEach(onboardingPages.indices, id: \.self) { i in
                        Button { state.index = i } label: {
                            Capsule().fill(i == index
                                           ? Color.accentColor
                                           : Color.primary.opacity(0.18))
                                .frame(width: i == index ? 16 : 6, height: 6)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
                // 原先孤零零落在文案区底部的小字，挪到圆点旁，位置合理也不空。
                Text(isFirstRun ? L("首次启动引导") : L("使用指南"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                if index > 0 {
                    Button(L("上一步")) { state.index -= 1 }
                        .buttonStyle(GuideCapsuleButton())
                }
                Button(isLast ? (isFirstRun ? L("开始使用") : L("知道了")) : L("下一步")) {
                    if isLast { onFinish() }
                    else { state.index += 1 }
                }
                .buttonStyle(GuideCapsuleButton(filled: true))
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.horizontal, 30)
            .frame(height: 62)
        }
        .frame(width: 720, height: 430)
        .ignoresSafeArea()
        .background {
            // 整窗一块液态玻璃：跟设置面板同款写法（Rectangle + ignoresSafeArea）。
            // 不再用圆角 shape + 外层 clipShape——那会裁掉玻璃自带的高光，渲染成灰板。
            if #available(macOS 26.0, *) {
                Rectangle()
                    .fill(.clear)
                    .glassEffect(.regular
                                    .tint(scheme == .dark
                                          ? Color.black.opacity(0.30)
                                          : Color.white.opacity(0.18))
                                    .interactive(false),
                                 in: Rectangle())
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
                    .ignoresSafeArea()
            } else {
                Color(nsColor: .windowBackgroundColor).opacity(0.82)
                    .ignoresSafeArea()
            }
        }
    }

    // 左侧手绘示意：按真实拨盘几何缩小——屏幕边线 + 同心弧刻度 + 弧上滚动条 + 沿弧药丸。
    // 圆心在屏幕外侧（左边），弧顶朝屏幕内（右），跟 RingMetrics 的 tickRadius/arcRadius 同构。
    private var artPane: some View {
        let mx: CGFloat = -120         // 圆心 x（容器 260 宽坐标）
        let my: CGFloat = 150          // 圆心 y（容器 300 高坐标）
        let rTick: CGFloat = 200       // 刻度弧半径
        let rBar: CGFloat = 220        // 滚动条半径（刻度与药丸之间）
        let rChip: CGFloat = 240       // 药丸内侧边贴的弧半径（中心再外移半个药丸宽）
        let chipCenter = rChip + 46    // 药丸中心弧半径：让药丸内侧边贴 rChip，不压刻度
        let chipAngles: [CGFloat] = [-0.44, -0.22, 0, 0.22, 0.44]

        func pt(_ r: CGFloat, _ th: CGFloat) -> CGPoint {
            CGPoint(x: mx + r * cos(th), y: my + r * sin(th))
        }
        func arc(_ r: CGFloat, _ from: CGFloat, _ to: CGFloat) -> Path {
            Path { p in
                let n = 48
                for i in 0...n {
                    let th = from + (to - from) * CGFloat(i) / CGFloat(n)
                    let q = pt(r, th)
                    if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                }
            }
        }

        return ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.045))
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)

            // 屏幕边缘竖线（刻度外侧，贴屏幕那边）
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.blue.opacity(0.55))
                .frame(width: 3, height: 240)
                .position(x: 30, y: 150)

            // 刻度弧底 + 一根根刻度，每 3 根加长——跟真实拨盘一致
            arc(rTick, -0.60, 0.60)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
            ForEach(0..<21, id: \.self) { i in
                let th = -0.60 + 0.06 * CGFloat(i)
                let long = i % 3 == 0
                Rectangle()
                    .fill(Color.primary.opacity(long ? 0.42 : 0.26))
                    .frame(width: long ? 11 : 6, height: 1.6)
                    .rotationEffect(.degrees(Double(th) * 180 / .pi))
                    .position(pt(rTick, th))
            }

            // 弧上滚动条：刻度和药丸之间的一小段彩色弧
            arc(rBar, -0.14, 0.04)
                .stroke(Color.accentColor.opacity(0.9), lineWidth: 3)

            // 五颗药丸沿弧排布：中间那颗最靠屏幕内，两端往外收
            ForEach(0..<5, id: \.self) { i in
                chip(i).position(pt(chipCenter, chipAngles[i]))
            }

            // 各页叠加的强调元素（键帽已挪到右侧文案区正文下方）
            switch page.art {
            case .welcome:
                EmptyView()
            case .hotkey:
                EmptyView()
            case .drag:
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .position(x: 218, y: 88)
            case .search:
                // 放大镜贴第一颗（搜索）药丸右上，不压在药丸上
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .position(x: 214, y: 32)
            }
        }
        .padding(20)
        .animation(.easeInOut(duration: 0.2), value: index)
    }

    /// 一颗药丸：彩色圆底 + 两条灰线，按页高亮某一颗。
    private func chip(_ i: Int) -> some View {
        let highlighted: Bool = {
            switch page.art {
            case .hotkey: return i == 2
            case .search: return i == 0
            case .drag: return i == 3
            default: return false
            }
        }()
        let tone: Color = [Color.blue, Color.green, Color.orange, Color.purple, Color.teal][i]
        return HStack(spacing: 10) {
            Circle().fill(tone).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.22))
                    .frame(width: highlighted ? 66 : 44, height: 5)
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.11))
                    .frame(width: 30, height: 4)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(
            Capsule().fill(highlighted ? Color.accentColor.opacity(0.16)
                                        : Color.primary.opacity(0.045))
        )
        .overlay(
            Capsule().strokeBorder(highlighted ? Color.accentColor.opacity(0.65)
                                               : Color.primary.opacity(0.08),
                                   lineWidth: highlighted ? 1.1 : 0.7)
        )
        .animation(.easeInOut(duration: 0.2), value: index)
    }

    // 右侧文案：整块垂直居中，不再堆在上半部、底部留一大片空白。
    private var textPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(page.kicker)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.bottom, 12)

                Text(page.title)
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 16)

                Text(page.body)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)

                // 第二页：热键说明放正文下方，跟文案一起读
                if page.art == .hotkey {
                    Text(L("⌥ 空格"))
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7))
                        .padding(.top, 18)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: index)
    }
}

/// 引导窗里的胶囊按钮，跟设置面板 CapsuleButtonStyle 同款。
private struct GuideCapsuleButton: ButtonStyle {
    var filled = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(Capsule().fill(filled ? Color.accentColor
                                              : Color.primary.opacity(scheme == .dark ? 0.08 : 0.05)))
            .overlay(Capsule().strokeBorder(filled ? Color.accentColor.opacity(0.9)
                                                  : Color.primary.opacity(0.13), lineWidth: 0.8))
            .foregroundStyle(filled ? Color.white : Color.primary)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - 窗口控制器

/// 无标题栏的引导窗；首次启动与使用指南共用同一个类，只差关闭时是否写标记。
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var isFirstRun = false
    var onFinish: (() -> Void)?

    /// - Parameter firstRun: true 时关闭会写 orbit.onboardingDone。
    func show(firstRun: Bool) {
        isFirstRun = firstRun
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingController(rootView: OnboardingView(
            isFirstRun: firstRun,
            onFinish: { [weak self] in
                guard let self else { return }
                if self.isFirstRun {
                    UserDefaults.standard.set(true, forKey: OnboardingKey.done)
                }
                self.onFinish?()
                self.close()
            }, state: OnboardingState()))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.delegate = self
        switch ProcessInfo.processInfo.environment["ORBIT_APPEARANCE"] {
        case "light": window.appearance = NSAppearance(named: .aqua)
        case "dark": window.appearance = NSAppearance(named: .darkAqua)
        default: window.appearance = nil
        }
        window.setContentSize(NSSize(width: 720, height: 430))
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { window.makeFirstResponder(nil) }
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 点红叉关首次引导也算看完，否则下次启动又弹。
        if isFirstRun { UserDefaults.standard.set(true, forKey: OnboardingKey.done) }
        onFinish?()
        close()
        return false
    }
}
