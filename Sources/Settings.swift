import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 偏好

extension Notification.Name {
    /// 拨盘被拖到新屏幕边时发出，object 是新的 Anchor。设置面板据此同步吸附点显示。
    static let sidleAnchorChanged = Notification.Name("sidle.anchorChanged")
}

enum PrefKey {
    static let anchor = "orbit.anchor"
    static let size = "orbit.size"
    static let dwell = "orbit.dwell"
    static let appearance = "orbit.appearance"
    static let soundEnabled = "orbit.soundEnabled"
    static let soundVolume = "orbit.soundVolume"
    /// 滚动音效音色：存系统音效名（如 Tink），缺省 Tink。
    static let soundName = "orbit.soundName"
    /// 拨盘玻璃背景开关。缺省=开；只有显式关掉才写 false。
    static let dialBackdrop = "orbit.dialBackdrop"
    /// 刻度弧底下的玻璃底开关。缺省=关（新功能，默认不垫）。
    static let dialTickGlass = "orbit.dialTickGlass"
    /// 页面主题色开关：图标预选框 / 当前页小点 / 滚动条同色。缺省=开。
    static let themeColor = "orbit.themeColor"
    /// 拨盘主题预设：原生 / 霓虹 / 樱花 / 两套春节 / 马卡龙 / 星空。缺省=原生。
    static let dialTheme = "orbit.dialTheme"
    /// 全局热键预设。缺省=⌥空格（没存过时按这个来）。
    static let hotKey = "orbit.hotKey"
    /// 常驻显示开关（像 Dock 一样挂着）。缺省=关；只有显式打开才写 true。
    static let persistent = "orbit.persistent"
    /// 全局动效样式：选中药丸与拖放提示条共用。缺省=流光。
    static let motionStyle = "orbit.motionStyle"
    /// 刻度样式：紧凑（中间一簇、两端渐短）/ 经典（通栏、等长、透明度渐隐）。缺省=紧凑。
    static let tickStyle = "orbit.tickStyle"
    /// 玻璃浓度倍率：1 = 定版外观（最实），越小越透。缺省=1。
    static let glassOpacity = "orbit.glassOpacity"
}

/// 玻璃浓度计算：各处保留自己的相对权重（药丸 0.75、页码条 0.38、其余 1），
/// 再乘全局倍率。1 = 当前定版外观，拖左更小 = 更透。纯函数，便于测试锁住行为。
enum GlassTint {
    static let min = 0.15
    static let max = 1.0

    static func scale(_ base: Double, by opacity: Double) -> Double {
        Swift.min(max, Swift.max(min, base * opacity))
    }

    /// 读盘时夹到合法区间：防止手改 plist 写出负数 / 大于 1 的值。
    static func normalize(_ value: Double) -> Double {
        Swift.max(min, Swift.min(max, value))
    }
}

/// 滚动音效音色：直接用系统自带音效，rawValue 是 /System/Library/Sounds 下的文件名（不含扩展名）。
enum ScrollSound: String, CaseIterable {
    case pop = "Pop"
    case tink = "Tink"
    case ping = "Ping"
    case glass = "Glass"
    case blow = "Blow"
    case bottle = "Bottle"
    case frog = "Frog"
    case funk = "Funk"
    case hero = "Hero"
    case morse = "Morse"
    case purr = "Purr"
    case sosumi = "Sosumi"
    case submarine = "Submarine"
    case basso = "Basso"

    var title: String {
        switch self {
        case .pop: return L("气泡")
        case .tink: return L("叮咚（默认）")
        case .ping: return L("乒乓")
        case .glass: return L("玻璃")
        case .blow: return L("吹气")
        case .bottle: return L("瓶声")
        case .frog: return L("青蛙")
        case .funk: return L("放克")
        case .hero: return L("号角")
        case .morse: return L("摩斯")
        case .purr: return L("呼噜")
        case .sosumi: return L("经典提示")
        case .submarine: return L("声呐")
        case .basso: return L("低音")
        }
    }

    /// 每次取新实例：NSSound 复用同一实例时连续播放会互相打断，短音效按次 new 更干净。
    func makeSound() -> NSSound? {
        NSSound(contentsOfFile: "/System/Library/Sounds/\(rawValue).aiff", byReference: true)
    }

    static func named(_ raw: String) -> ScrollSound {
        ScrollSound(rawValue: raw) ?? .tink
    }
}

/// 动效样式：选中的 app 药丸、拖文件时的页码提示条，两处共用同一套。
enum MotionStyle: String, CaseIterable {
    case off = "off"
    case flow = "flow"
    case breath = "breath"

    var title: String {
        switch self {
        case .off: return L("关闭")
        case .flow: return L("流光")
        case .breath: return L("呼吸")
        }
    }
}

/// 刻度样式。两套都是完整实现，用户自己挑：
/// - 紧凑（当前默认）：收成药丸带中间一簇，两端同时变短变淡，当前项用页面主题色标出。
/// - 经典（刻度重做前的版本）：铺满药丸带、几乎等长，只靠透明度向两端渐隐，
///   当前项靠弧顶那根更长的定标刻度认。
enum TickStyle: String, CaseIterable {
    case compact = "compact"
    case classic = "classic"

    var title: String {
        switch self {
        case .compact: return L("紧凑")
        case .classic: return L("经典")
        }
    }
}

/// 盘底材质三档。底座上还是 backdrop / tickGlass 两个 Bool，
/// 这里只是把它们合成用户看得懂的一个选择——两个开关本来就互斥
/// （整盘磨砂开着时刻度玻璃底自动失效），分两行摆着等于让人自己推。
/// - 透明：都不要，壁纸直通
/// - 刻度玻璃：只给刻度那圈垫一块（默认）
/// - 整盘磨砂：整盘一圈磨砂，刻度玻璃自动让位
enum DialBase: String, CaseIterable {
    case clear, tick, full

    var title: String {
        switch self {
        case .clear: return L("透明")
        case .tick: return L("刻度玻璃")
        case .full: return L("整盘磨砂")
        }
    }
}

/// 拨盘主题预设。原生保持现状；其余主题改写整盘底色、刻度、
/// 选中环、滚动条和页码点，不逐项让用户调，保留原有开关做微调。
enum DialTheme: String, CaseIterable {
    case native = "native"
    case neon = "neon"
    case sakura = "sakura"
    case cny = "cny"
    case cnyPaper = "cnyPaper"
    case macaron = "macaron"
    case galaxy = "galaxy"

    var title: String {
        switch self {
        case .native: return L("原生")
        case .neon: return L("霓虹")
        case .sakura: return L("樱花")
        case .cny: return L("春节·烟花")
        case .cnyPaper: return L("春节·剪纸")
        case .macaron: return L("马卡龙")
        case .galaxy: return L("星空")
        }
    }

    /// 浅色盘底的主题。只有马卡龙——图标不该按深色模式压暗、文字走深咖。
    var isLight: Bool { self == .macaron }

    /// 非原生主题共用的强调色：选中环、刻度、滚动条、页码点。
    /// 霓虹=青蓝赛博，樱花=柔粉，春节=金色，马卡龙=薰衣草紫粉，星空=星尘银紫。
    var accent: Color {
        switch self {
        case .native: return .accentColor
        case .neon: return Color(red: 0.28, green: 0.90, blue: 1.0)
        case .sakura: return Color(red: 0.96, green: 0.78, blue: 0.84)
        case .cny: return Color(red: 1.0, green: 0.82, blue: 0.36)
        case .cnyPaper: return Color(red: 1.0, green: 0.93, blue: 0.82)
        case .macaron: return Color(red: 0.70, green: 0.48, blue: 0.78)
        case .galaxy: return Color(red: 0.78, green: 0.64, blue: 1.0)
        }
    }

    /// 非原生主题压在整盘玻璃上的底色。
    var backdropTint: Color {
        switch self {
        case .native: return .clear
        case .neon: return Color(red: 0.02, green: 0.09, blue: 0.17).opacity(0.66)
        case .sakura: return Color(red: 0.16, green: 0.08, blue: 0.14).opacity(0.58)
        case .cny: return Color(red: 0.30, green: 0.03, blue: 0.05).opacity(0.62)
        case .cnyPaper: return Color(red: 0.52, green: 0.06, blue: 0.07).opacity(0.66)
        case .macaron: return Color(red: 0.97, green: 0.91, blue: 0.90).opacity(0.60)
        case .galaxy: return Color(red: 0.04, green: 0.03, blue: 0.13).opacity(0.72)
        }
    }

    // MARK: - 药丸本体（背板 / 描边 / 光晕 / 文字）
    // 暗色主题整套用暗底 + 主题描边发光；马卡龙是浅色主题，药丸走奶白底 + 粉描边。
    // 原生一律返回 .clear / .primary，调用处仍走原来的深浅色逻辑，不受影响。

    /// 药丸玻璃底的 tint：霓虹深蓝黑、樱花深梅紫、马卡龙奶白粉、星空深蓝紫。
    var chipTint: Color {
        switch self {
        case .native: return .clear
        case .neon: return Color(red: 0.03, green: 0.12, blue: 0.22).opacity(0.64)
        case .sakura: return Color(red: 0.26, green: 0.11, blue: 0.20).opacity(0.56)
        case .cny: return Color(red: 0.42, green: 0.05, blue: 0.07).opacity(0.60)
        case .cnyPaper: return Color(red: 0.62, green: 0.08, blue: 0.09).opacity(0.62)
        case .macaron: return Color(red: 1.0, green: 0.96, blue: 0.96).opacity(0.66)
        case .galaxy: return Color(red: 0.08, green: 0.06, blue: 0.22).opacity(0.68)
        }
    }
    /// 药丸那圈静态描边：跟本主题 accent 同色系，整套才不混搭。
    var chipStroke: Color {
        switch self {
        case .native: return .clear
        case .neon: return Color(red: 0.28, green: 0.90, blue: 1.0).opacity(0.74)
        case .sakura: return Color(red: 0.96, green: 0.78, blue: 0.84).opacity(0.66)
        case .cny: return Color(red: 1.0, green: 0.82, blue: 0.36).opacity(0.76)
        case .cnyPaper: return Color(red: 1.0, green: 0.93, blue: 0.82).opacity(0.80)
        case .macaron: return Color(red: 0.99, green: 0.66, blue: 0.76).opacity(0.72)
        case .galaxy: return Color(red: 0.78, green: 0.64, blue: 1.0).opacity(0.74)
        }
    }
    /// 药丸外发光：跟描边同色系。
    var chipGlow: Color {
        switch self {
        case .native: return .clear
        case .neon: return Color(red: 0.22, green: 0.84, blue: 1.0).opacity(0.48)
        case .sakura: return Color(red: 0.98, green: 0.70, blue: 0.82).opacity(0.40)
        case .cny: return Color(red: 1.0, green: 0.72, blue: 0.20).opacity(0.50)
        case .cnyPaper: return Color(red: 1.0, green: 0.90, blue: 0.72).opacity(0.38)
        case .macaron: return Color(red: 0.98, green: 0.70, blue: 0.82).opacity(0.40)
        case .galaxy: return Color(red: 0.56, green: 0.40, blue: 0.95).opacity(0.52)
        }
    }
    /// 药丸文字：马卡龙浅底走深咖，其余压在暗底上走浅色。
    var chipText: Color {
        switch self {
        case .native: return .primary
        case .neon: return Color(red: 0.88, green: 0.97, blue: 1.0)
        case .sakura: return Color(red: 1.0, green: 0.90, blue: 0.94)
        case .cny: return Color(red: 1.0, green: 0.96, blue: 0.86)
        case .cnyPaper: return Color(red: 1.0, green: 0.95, blue: 0.88)
        case .macaron: return Color(red: 0.36, green: 0.22, blue: 0.30)
        case .galaxy: return Color(red: 0.94, green: 0.91, blue: 1.0)
        }
    }
}

/// 自愿打赏入口：微信收款码图片（用户扫码后自行填写金额）。
/// 不锁任何功能，纯自愿；设置「关于」页弹窗显示，README 里贴同一张图。

/// Orbit 的外观模式：跟随系统 / 浅色 / 深色。
/// 只作用于 Orbit 自己的窗口（拨盘 + 设置面板），不改系统外观。
enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
        }
    }
}

/// 统一胶囊分段控件：一条胶囊轨道 + 一颗胶囊滑块，无竖线分隔。
/// 取代系统原生 .segmented（方角 + 竖线），跟软件的液态玻璃药丸语言一致。
struct CapsuleSegmented<T: Hashable>: View {
    let options: [T]
    let title: (T) -> String
    @Binding var selection: T

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(max(options.count, 1))
            let seg = geo.size.width / count
            let idx = CGFloat(options.firstIndex(where: { $0 == selection }) ?? 0)
            ZStack(alignment: .leading) {
                // 轨道
                Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                // 滑块：同款胶囊弧度，上下左右都铺满整格
                Capsule().fill(Color.accentColor)
                    .frame(width: seg, height: geo.size.height)
                    .offset(x: idx * seg, y: 0)
                // 选项文字
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { opt in
                        Button {
                            selection = opt
                        } label: {
                            Text(title(opt))
                                .font(.system(size: 11, weight: opt == selection ? .semibold : .medium))
                                .foregroundStyle(opt == selection
                                                 ? Color.white
                                                 : Color.primary.opacity(0.75))
                                .frame(width: seg, height: geo.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                    }
                }
            }
        }
        .frame(height: 26)
    }
}

/// 统一胶囊按钮样式：把系统 .bordered 方角按钮换成全圆弧胶囊。
/// 三种变体覆盖面板页用到的：描边（普通）、强调（新建页）、破坏性（删除）。
struct CapsuleButtonStyle: ButtonStyle {
    enum Variant {
        case bordered, filled, destructive
    }
    var variant: Variant = .bordered

    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)                              // 文字始终单行，不被挤成上下两行
            .fixedSize(horizontal: true, vertical: false) // 按理想宽度布局，Label 图标+文字不被压缩
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(fill)
            )
            .overlay(
                Capsule().strokeBorder(border, lineWidth: 0.8)
            )
            .foregroundStyle(foreground)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Capsule())
    }

    private var fill: Color {
        switch variant {
        case .bordered:
            return Color.primary.opacity(scheme == .dark ? 0.07 : 0.04)
        case .filled:
            return Color.accentColor
        case .destructive:
            return Color.red.opacity(scheme == .dark ? 0.18 : 0.10)
        }
    }

    private var border: Color {
        switch variant {
        case .bordered:
            return Color.primary.opacity(scheme == .dark ? 0.14 : 0.12)
        case .filled:
            return Color.accentColor.opacity(0.9)
        case .destructive:
            return Color.red.opacity(0.45)
        }
    }

    private var foreground: Color {
        switch variant {
        case .filled:
            return .white
        case .destructive:
            return .red
        case .bordered:
            return .primary
        }
    }
}

/// 胶囊弹出菜单：取代系统原生 Picker（自带小圆角 + 系统按钮外观），
/// 外观跟 CapsuleButtonStyle 一致，高度 26、宽度由外部 frame 定，
/// 与「尺寸 / 动效样式」那几行 CapsuleSegmented 对齐。点按弹出选项、勾选当前值。
struct CapsuleMenuPicker<T: Hashable>: View {
    let options: [T]
    let optionTitle: (T) -> String
    @Binding var selection: T

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // 胶囊底画在 Menu 外层：.borderlessButton 会接管 label 的渲染，
        // 吞掉加在 label 上的 background/overlay，还会把 label 里的 Image
        // 提到文字前面并自己补一个箭头 —— 所以底垫外面、label 只放文字，
        // 箭头交给系统画一个，避免两个箭头 + 没底。
        ZStack {
            Capsule().fill(fill)
            Capsule().strokeBorder(border, lineWidth: 0.8)
            Menu {
                ForEach(options, id: \.self) { opt in
                    Button {
                        selection = opt
                    } label: {
                        HStack(spacing: 6) {
                            Text(optionTitle(opt))
                            if opt == selection {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(optionTitle(selection))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            .menuStyle(.borderlessButton)
        }
        .frame(height: 26)
        .contentShape(Capsule())
    }

    private var fill: Color {
        Color.primary.opacity(scheme == .dark ? 0.07 : 0.04)
    }
    private var border: Color {
        Color.primary.opacity(scheme == .dark ? 0.14 : 0.12)
    }
}

/// 把外观模式交给系统：`NSApp.appearance` 会传播到所有窗口和 panel，
/// SwiftUI 的 colorScheme 从窗口 effectiveAppearance 推导，跟着一起变。
/// 拨盘 panel 与设置窗口的 appearance 都是 nil（除调试钩子），所以会继承这里。
func applyAppearance(_ mode: AppearanceMode) {
    switch mode {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}

/// 设置面板与真正的拨盘之间唯一的桥：改这里 → 立刻生效 + 落盘。
final class SettingsStore: ObservableObject {
    @Published var anchor: Anchor = .leftCenter { didSet { push() } }
    @Published var sizeName: String = "medium" { didSet { push() } }
    @Published var dwell: Double = 0.14 { didSet { push() } }
    @Published var appCount: Int = 0
    /// 外观模式：切了立刻作用于整个 app，再落盘，下次启动恢复。
    @Published var appearance: AppearanceMode = .system {
        didSet {
            applyAppearance(appearance)
            guard ready else { return }
            UserDefaults.standard.set(appearance.rawValue, forKey: PrefKey.appearance)
        }
    }
    /// 开机启动：状态直接读系统登录项，不另存一份，免得和系统设置里改的不同步。
    @Published var launchAtLogin: Bool = false {
        didSet {
            guard ready else { return }
            setLaunchAtLogin(launchAtLogin)
        }
    }
    /// 滚动音效：开关 + 音量（0...1）+ 音色，改了立刻传给拨盘并落盘。
    @Published var soundEnabled: Bool = true { didSet { push() } }
    @Published var soundVolume: Float = 0.5 { didSet { push() } }
    /// 滚动音色：存 ScrollSound.rawValue，切换时试听一声（开关关着就不响）。
    @Published var soundName: String = ScrollSound.tink.rawValue {
        didSet {
            push()
            guard ready, soundEnabled, let preview = ScrollSound.named(soundName).makeSound() else { return }
            preview.volume = soundVolume
            preview.play()
        }
    }
    /// 常驻显示开关（像 Dock 一样一直挂着）：改了立刻传给拨盘并落盘。
    @Published var persistent: Bool = false { didSet { push() } }
    /// 拨盘玻璃背景：直接读写 controller 的 DialAppearance（它自己落盘），
    /// 拨盘视图观察同一个对象，改了即时生效。
    @Published var dialBackdrop: Bool = true {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.backdrop = dialBackdrop
        }
    }
    /// 刻度玻璃底：默认关，读写同一个 DialAppearance（它自己落盘）。
    @Published var dialTickGlass: Bool = false {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.tickGlass = dialTickGlass
        }
    }
    /// 盘底材质：由上面两个 Bool 派生的单一选择。
    ///
    /// 只读计算属性 + 写入方法，不另存一个 key——多一个真相来源就要多一处
    /// 同步和迁移，而这两个 Bool 本来就足以表达三档（不存「整盘 + 刻度玻璃」
    /// 这种第四种组合，那正是要消灭的重复）。
    var dialBase: DialBase {
        if dialBackdrop { return .full }
        return dialTickGlass ? .tick : .clear
    }

    func setDialBase(_ value: DialBase) {
        switch value {
        case .clear:
            dialTickGlass = false
            dialBackdrop = false
        case .tick:
            dialBackdrop = false
            dialTickGlass = true
        case .full:
            // 不动 tickGlass：用户从「整盘」切回「刻度玻璃」时还是原来的选择。
            dialBackdrop = true
        }
    }
    /// 页面主题色：默认开，读写同一个 DialAppearance（它自己落盘）。
    @Published var themeColor: Bool = true {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.themeColor = themeColor
        }
    }
    /// 动效样式（呼吸/流光）：选中药丸和拖放提示条共用，读写同一个 DialAppearance。
    @Published var motionStyle: MotionStyle = .flow {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.motionStyle = motionStyle
        }
    }
    /// 刻度样式：紧凑 / 经典，读写同一个 DialAppearance（它自己落盘）。
    @Published var tickStyle: TickStyle = .compact {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.tickStyle = tickStyle
        }
    }
    /// 玻璃浓度：1 = 定版外观，往左更透。读写同一个 DialAppearance（它自己落盘）。
    @Published var glassOpacity: Double = 1 {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.glassOpacity = glassOpacity
        }
    }

    /// 页面名快照：展开「页面配色」时刷一次。页名在拨盘里改，
    /// 设置面板不常开，没必要为此加一层监听。
    @Published var pageTitles: [String] = []

    /// 「页面配色」是否展开。放在 store 上而不是 @State——这个工程用裸
    /// swiftc 编译，@State 不可用。
    @Published var pageColorOpen = false

    /// 改过一次色就 +1：让设置面板自己重算（「恢复」按钮的显隐靠它）。
    @Published var pageColorRevision = 0

    func refreshPageTitles() {
        pageTitles = controller?.panels.panels.map(\.name) ?? []
    }

    /// 改某一页的颜色。颜色表存在 UserDefaults（PagePalette 读写），
    /// DialAppearance 这边只需要 bump 版本号让拨盘重绘。
    func setPageColor(_ color: Color, at index: Int) {
        PagePalette.setCustom(hex: color.hexString, for: index)
        controller?.dialAppearance.pageColorRevision += 1
        pageColorRevision += 1
    }

    /// 单页恢复内置色。
    func resetPageColor(at index: Int) {
        PagePalette.setCustom(hex: nil, for: index)
        controller?.dialAppearance.pageColorRevision += 1
        pageColorRevision += 1
    }

    /// 全部恢复内置 8 色。
    func resetAllPageColors() {
        PagePalette.resetAll()
        controller?.dialAppearance.pageColorRevision += 1
        pageColorRevision += 1
    }
    /// 拨盘主题：读写同一个 DialAppearance（它自己落盘并驱动拨盘重绘）。
    @Published var dialTheme: DialTheme = .native {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.theme = dialTheme
        }
    }
    /// 全局热键：改了立刻注销旧的、注册新的，并落盘。
    @Published var hotKey: HotKeyPreset = .optionSpace {
        didSet {
            guard ready else { return }
            HotKeyManager.shared.configure(hotKey)
            UserDefaults.standard.set(hotKey.rawValue, forKey: PrefKey.hotKey)
        }
    }

    private weak var controller: RingController?
    private var ready = false
    private var observer: NSObjectProtocol?

    func bind(_ controller: RingController) {
        self.controller = controller
        // 拖动换边后同步吸附点显示（只收一次，bind 可能被多次调用）。
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: .sidleAnchorChanged, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let newAnchor = note.object as? Anchor else { return }
                self.anchor = newAnchor   // didSet → push：同值回写，controller 侧无副作用
            }
        }
        ready = false
        anchor = controller.anchor
        sizeName = controller.metrics.presetName
        dwell = controller.dwell
        appCount = controller.appCount
        // 音效偏好：controller 已在 App.restorePreferences 里读过，这里取真值回填。
        soundEnabled = controller.soundEnabled
        soundVolume = controller.soundVolume
        soundName = controller.soundName
        persistent = controller.persistent
        // 玻璃背景：DialAppearance 自己从 UserDefaults 读过，这里取真值回填。
        dialBackdrop = controller.dialAppearance.backdrop
        dialTickGlass = controller.dialAppearance.tickGlass
        themeColor = controller.dialAppearance.themeColor
        motionStyle = controller.dialAppearance.motionStyle
        tickStyle = controller.dialAppearance.tickStyle
        glassOpacity = controller.dialAppearance.glassOpacity
        dialTheme = controller.dialAppearance.theme
        // 页面配色列表：bind 时先载一次，展开就有页名（点「自定义…」时还会再刷）。
        refreshPageTitles()
        // 外观在 bind 时应用一次（无动画、无需等设置面板打开）。
        let raw = UserDefaults.standard.string(forKey: PrefKey.appearance) ?? ""
        appearance = AppearanceMode(rawValue: raw) ?? .system
        // 热键：没存过 = ⌥空格；读到后立即注册（System event 已在 AppDelegate 注入）。
        let hotRaw = UserDefaults.standard.string(forKey: PrefKey.hotKey) ?? ""
        hotKey = HotKeyPreset(rawValue: hotRaw) ?? .optionSpace
        HotKeyManager.shared.configure(hotKey)
        // 开机启动读系统真实状态。
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        ready = true
    }

    func refreshCount() {
        appCount = controller?.appCount ?? 0
    }

    /// 系统登录项注册/注销。失败就回滚开关，避免开关显示开、实际没注册。
    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    private func push() {
        guard ready, let controller else { return }
        controller.apply(anchor: anchor, sizeName: sizeName, dwell: dwell,
                         soundEnabled: soundEnabled, soundVolume: soundVolume,
                         soundName: soundName, persistent: persistent)
        let defaults = UserDefaults.standard
        defaults.set(anchor.rawValue, forKey: PrefKey.anchor)
        defaults.set(sizeName, forKey: PrefKey.size)
        defaults.set(dwell, forKey: PrefKey.dwell)
        defaults.set(soundEnabled, forKey: PrefKey.soundEnabled)
        defaults.set(soundVolume, forKey: PrefKey.soundVolume)
        defaults.set(soundName, forKey: PrefKey.soundName)
        defaults.set(persistent, forKey: PrefKey.persistent)
    }
}

// MARK: - 分区导航

enum SettingsSection: String, CaseIterable, Hashable {
    case general, panels, about

    var title: String {
        switch self {
        case .general: return L("通用")
        case .panels: return L("面板")
        case .about: return L("关于")
        }
    }

    var subtitle: String? {
        switch self {
        case .general: return L("吸附位置、尺寸与触发方式")
        case .panels: return L("触控板左右横扫，或按住 Option 滚轮，切换拨盘的页")
        case .about: return nil
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .panels: return "square.on.square"
        case .about: return "info.circle"
        }
    }
}

final class SettingsNav: ObservableObject {
    @Published var section: SettingsSection = .general
}

// MARK: - 设置面板（系统原生容器）

/// 整个面板用 SwiftUI 原生容器搭：NavigationSplitView 给系统边栏，
/// Form + Section 给系统分组底、圆角、行高、深浅色。不手绘材质、描边、
/// 分组卡片——那些交给系统，跟着 macOS 版本走，也更贴合系统设置。
struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var panels: PanelStore
    @ObservedObject var catalog: AppCatalog
    @ObservedObject var recents: RecentStore
    @ObservedObject var editor: PanelEditor
    @ObservedObject var nav: SettingsNav
    var onPreview: () -> Void
    /// 右上角「预览拨盘」：开关式，点开保持、再点关掉（不同于「预览一次」的自动收起）。
    var onTogglePreview: () -> Void
    var onRescan: () -> Void
    var onPagesChanged: () -> Void
    var onExportConfig: () -> Void
    var onImportConfig: () -> Void
    /// 关于页「使用指南」：打开引导窗（非首次，不写标记）。
    var onGuide: () -> Void

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// 页签固定宽度：拖动时用「落在该页左半 / 右半」判断插到它前面还是后面，
    /// 宽度固定才能把落点换算成准确的位置。
    private let panelTabWidth: CGFloat = 76

    /// 本机裸 swiftc 下 @Environment 可用（NativeGlass / RingView 已在用），只有 @State 不行。
    @Environment(\.colorScheme) private var colorScheme

    /// 在设置里用文件夹选择器新建一页（等于是「从 Finder 拖进来」的替代入口）。
    private func addFolderPage() {
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.prompt = L("选择文件夹")
        open.message = L("选一个文件夹，把里面的文件变成拨盘上的药丸")
        guard open.runModal() == .OK, let url = open.url else { return }
        // 跟拨盘里拖文件夹建页一致：真移动进该页专属目录，药丸指向新位置。
        guard let id = panels.addFolderPanel(path: "") else { return }
        let landed = sidleImportFiles([url], into: sidleShelfDirectory(for: id), move: true)
        for item in landed {
            _ = panels.addFolder(to: id, path: item.standardizedFileURL.path)
        }
        editor.select(id)
        onPagesChanged()
    }

    /// 往当前文件夹页（收纳盘）里加一或多个文件夹。
    private func addFoldersToCurrentPage() {
        guard let panel = currentPanel, panel.isFolder || panel.isFilePage else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = L("添加文件夹")
        open.message = L("选一个或多个文件夹加入这个收纳盘")
        guard open.runModal() == .OK else { return }
        // 跟「添加文件」一样真移动进专属目录，药丸指向新位置。
        let landed = sidleImportFiles(open.urls, into: sidleShelfDirectory(for: panel.id), move: true)
        for item in landed {
            _ = panels.addFolder(to: panel.id, path: item.standardizedFileURL.path)
        }
        onPagesChanged()
    }

    /// 往当前混合页里加文件 OR 文件夹：都能选，都真移动到专属目录再分别收录，跟拨盘一致。
    private func addFilesToCurrentPage() {
        guard let panel = currentPanel, panel.isFilePage else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = L("添加")
        open.message = L("选文件或文件夹加入，它们会被移到这个收纳盘的专属目录")
        guard open.runModal() == .OK else { return }
        let dir = sidleShelfDirectory(for: panel.id)
        var isDir: ObjCBool = false
        let folders = open.urls.filter {
            FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
        }
        let files = open.urls.filter { url in
            !folders.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path })
        }
        for url in sidleImportFiles(folders, into: dir, move: true) {
            _ = panels.addFolder(to: panel.id, path: url.standardizedFileURL.path)
        }
        let landed = sidleImportFiles(files, into: dir, move: true)
        _ = panels.addFiles(to: panel.id, paths: landed.map { $0.standardizedFileURL.path })
        onPagesChanged()
    }

    /// 在当前混合页里新建一个空文件：命名窗口 + 落进专属目录。
    private func createFileInCurrentPage() {
        guard let panel = currentPanel, panel.isFilePage else { return }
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
        _ = panels.createEmptyFile(in: panel.id, named: field.stringValue)
        onPagesChanged()
    }

    /// Qark 式面板：顶部居中玻璃胶囊 + 居中大标题 + 内容区。
    /// 卡片底：整窗换成液态玻璃后，卡片退化成玻璃上的一层浅衬——
    /// 浅色用半透明白而不是纯白不透明，否则会把底下的玻璃完全盖死；
    /// 深色比玻璃底稍亮一点，让卡片从玻璃上微微浮起来。
    private var cardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.55)
    }

    /// 顶栏选中态。
    private var tabSelectedFill: Color {
        colorScheme == .dark ? Color.primary.opacity(0.12) : Color.black.opacity(0.06)
    }

    private var hairline: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.07)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 内容铺满窗口（含透明标题栏区），不再整体下移一个安全区高度；
        // 胶囊由 topBar 自己留出标题栏间距，既不被切也不浪费上方面积。
        .ignoresSafeArea()
        .background {
            // 整窗一块液态玻璃（macOS 26+）：透出后面的壁纸、边缘带高光。
            // 跟拨盘 ChipBackdrop 同款处理——materialActiveAppearance + appearsActive
            // 缺一不可，否则玻璃会降级成一块厚白磨砂。tint 只用来保证文字对比度：
            // 深色压一点黑、浅色提一点白，都是半透，壁纸隐约可见。
            if #available(macOS 26.0, *) {
                Rectangle()
                    .fill(.clear)
                    .glassEffect(.regular
                                    .tint(colorScheme == .dark
                                          ? Color.black.opacity(0.30)
                                          : Color.white.opacity(0.18))
                                    .interactive(false),
                                 in: Rectangle())
                    .materialActiveAppearance(.active)
                    .environment(\.appearsActive, true)
                    .ignoresSafeArea()
            } else {
                // 低版本系统没有原生液态玻璃，回退到原来的渐变/厚磨砂。
                Group {
                    if colorScheme == .dark {
                        LinearGradient(colors: [Color(white: 0.075), Color(white: 0.035)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle().fill(.ultraThickMaterial)
                    }
                }
                .ignoresSafeArea()
            }
        }
    }

    // MARK: 顶部导航

    private var topBar: some View {
        ZStack {
            // 胶囊以整个窗口宽度居中；右侧「预览拨盘」单独钉边，
            // 不参与排布，避免按钮宽度把胶囊挤偏。
            topCapsule
                .frame(maxWidth: .infinity, alignment: .center)

            HStack {
                Spacer(minLength: 0)
                Button { onTogglePreview() } label: {
                    Text(L("预览拨盘"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(.trailing, 18)
        }
        // 标签与右侧「预览拨盘」同属这个 ZStack，一起垂直居中，永远同一水平线。
        // 去掉手工偏移，胶囊在 54px 顶栏里真正上下居中；顶栏高度、左右、卡片都不动。
        .frame(height: 54, alignment: .center)
    }

    private var topCapsule: some View {
        HStack(spacing: 3) {
            // 原来这里画了个假的三点交通灯装饰。现在窗口开了真按钮，
            // 真按钮浮在左上角，保留假装饰会变成两组灯并排，去掉。
            ForEach(SettingsSection.allCases, id: \.self) { section in
                let on = nav.section == section
                Button { nav.section = section } label: {
                    Text(section.title)
                        .font(.system(size: 13.5, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(on ? tabSelectedFill : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }

            // 胶囊里原来还挂了个 ▶ 预览按钮，跟右边的「预览拨盘」重复；
            // 顶栏要收紧，去掉这个重复入口，预览只留右侧一个。
        }
        // 不再套独立的 ChipBackdrop 玻璃背板：让标签直接坐在窗口背景上、
        // 跟顶栏成为一体。选中态自己那枚淡色胶囊底（tabSelectedFill）保留，
        // 足以区分当前页，又不会浮出一块单独的面板。
    }

    // MARK: 内容卡片零件

    private func sectionCard<Content: View>(spacing: CGFloat = 10, inset: CGFloat = 14,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            content()
            Spacer(minLength: 0)
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(hairline, lineWidth: 0.7))
    }

    private func settingRow<Content: View>(_ title: String,
                                           @ViewBuilder control: () -> Content) -> some View {
        HStack {
            settingLabel(title)
            Spacer(minLength: 12)
            control()
        }
    }

    private func settingLabel(_ text: String, size: CGFloat = 12.5) -> some View {
        Text(text).font(.system(size: size))
    }

    private func captionText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 卡片分组标题：让「外观 / 交互 / 声音 / 系统」四组一眼可辨。
    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.accentColor.opacity(0.9))
    }

    // MARK: 主题接管提示

    /// 非原生主题接管盘底/配色时，右侧换成这行灰字。位置和行高都不变，
    /// 用户切回原生时能按原位找到控件，也不会怀疑上次设的值被清掉了。
    private var themeOverrideHint: some View {
        Text(L("由主题控制"))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
    }

    // MARK: 页面配色

    /// 一行「页面配色」：标题在左，右侧「自定义…」+ 总开关。
    /// 开关本身就是原来的「主题色」——开着时页码点、图标环、刻度都取当前页颜色。
    /// 关掉即刻回墨色，展开态一起收起；展开后的逐页行用左缩进 + 竖线表示从属。
    @ViewBuilder
    private var pageColorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            settingRow(L("页面配色")) {
                HStack(spacing: 10) {
                    if store.themeColor {
                        Button(store.pageColorOpen ? L("收起") : L("自定义")) {
                            store.pageColorOpen.toggle()
                            if store.pageColorOpen { store.refreshPageTitles() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    }
                    Toggle(L("页面配色"), isOn: Binding(
                        get: { store.themeColor },
                        set: { on in
                            withAnimation(.easeInOut(duration: 0.18)) { store.themeColor = on }
                            if !on { store.pageColorOpen = false }
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            if store.themeColor && store.pageColorOpen {
                VStack(alignment: .leading, spacing: 10) {
                    if store.pageTitles.isEmpty {
                        captionText(L("先在拨盘里加一页，再回来配色。"))
                    } else {
                        ForEach(Array(store.pageTitles.enumerated()), id: \.offset) { index, title in
                            pageColorRow(index: index, title: title)
                        }
                        Button(L("全部恢复默认")) { store.resetAllPageColors() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 14)
                // 子项的竖线：从缩进起点往下延伸，比纯缩进更能说明从属关系。
                // 用 primary 12% 而不是 hairline（0.5pt 分隔线那个色）——深色下
                // hairline 几乎与背景同色，一条看不见的引导线等于没有。
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1)
                        .padding(.vertical, 1)
                }
                .transition(.opacity)
            }
        }
    }

    /// 单页一行：页名 + 取色器 +（改过才亮起的）恢复按钮。
    private func pageColorRow(index: Int, title: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            ColorPicker(selection: Binding(
                get: { PagePalette.color(for: index, scheme: colorScheme) },
                set: { store.setPageColor($0, at: index) }
            ), supportsOpacity: false) {
                EmptyView()
            }
            .labelsHidden()
            // 恢复按钮始终占位（没改过就全透明），否则一改色这一行会突然
            // 变宽、取色器左右横跳。
            Button {
                store.resetPageColor(at: index)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(PagePalette.hasCustom(for: index) ? 1 : 0)
            .disabled(!PagePalette.hasCustom(for: index))
            .help(L("恢复这一页的默认颜色"))
        }
    }

    private var rowDivider: some View {
        Rectangle().fill(hairline).frame(height: 0.5)
    }

    private func actionRow(_ title: String, icon: String, large: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: large ? 12 : 9) {
                Image(systemName: icon)
                    .font(.system(size: large ? 15 : 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: large ? 24 : 18)
                Text(title)
                    .font(.system(size: large ? 14 : 12.5))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: large ? 11 : 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var detail: some View {
        switch nav.section {
        case .general:
            // 通用页：默认窗口高度下内容一屏铺平、两列最后一张卡拉伸填满到底部；
            // 用 GeometryReader 把最小高度钉到视口，用户手动缩小窗口时仍可滚动。
            GeometryReader { geo in
                ScrollView(.vertical, showsIndicators: false) {
                    generalPage
                        .frame(minHeight: geo.size.height)
                }
            }
        case .panels: panelsPage
        case .about: aboutPage
        }
    }

    // MARK: 通用

    private var generalPage: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) {
                sectionCard {
                    groupTitle(L("外观"))
                    settingRow(L("深浅色")) {
                        CapsuleSegmented(options: AppearanceMode.allCases,
                                         title: { $0.title },
                                         selection: $store.appearance)
                            .frame(width: 210)
                    }
                    rowDivider
                    settingRow(L("主题")) {
                        CapsuleMenuPicker(options: DialTheme.allCases,
                                          optionTitle: { $0.title },
                                          selection: Binding(
                                            get: { store.dialTheme },
                                            set: { store.dialTheme = $0 }))
                            .frame(width: 190)
                    }
                    rowDivider
                    settingRow(L("尺寸")) {
                        CapsuleSegmented(options: ["small", "medium", "large"],
                                         title: { size in
                                            switch size {
                                            case "small": return L("小")
                                            case "large": return L("大")
                                            default: return L("中")
                                            }
                                         },
                                         selection: $store.sizeName)
                            .frame(width: 190)
                    }
                    rowDivider
                    // 非原生主题接管盘底和配色时，这两行不隐藏——整行置灰写「由主题控制」。
                    // 隐藏的话，用户切回原生会找不到开关，也不知道上次设的值去哪了；
                    // 位置固定、状态可预期，比「干净」更重要。
                    settingRow(L("圆盘背景")) {
                        if store.dialTheme == .native {
                            CapsuleMenuPicker(options: DialBase.allCases,
                                              optionTitle: { $0.title },
                                              selection: Binding(
                                                get: { store.dialBase },
                                                set: { store.setDialBase($0) }))
                                .frame(width: 190)
                        } else {
                            themeOverrideHint
                        }
                    }
                    if store.dialTheme == .native {
                        captionText(L("磨砂与刻度玻璃互斥，只生效一层。"))
                        rowDivider
                        pageColorSection
                    } else {
                        rowDivider
                        settingRow(L("页面配色")) { themeOverrideHint }
                    }
                    rowDivider
                    settingRow(L("刻度")) {
                        CapsuleSegmented(options: TickStyle.allCases,
                                         title: { $0.title },
                                         selection: $store.tickStyle)
                            .frame(width: 190)
                    }
                    rowDivider
                    // 玻璃浓度：一处滑杆管拨盘上所有玻璃，省得各处数字各调各的。
                    // 1 = 定版外观；往左更透，不改图标和文字。
                    VStack(spacing: 4) {
                        HStack {
                            settingLabel(L("玻璃浓度"))
                            Spacer()
                            Text("\(Int(store.glassOpacity * 100))%")
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                        Slider(value: $store.glassOpacity,
                               in: GlassTint.min...GlassTint.max, step: 0.05)
                        HStack {
                            Text(L("更透"))
                            Spacer()
                            Text(L("更实"))
                        }
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                    }
                    rowDivider
                    settingRow(L("动效")) {
                        CapsuleSegmented(options: MotionStyle.allCases,
                                         title: { $0.title },
                                         selection: $store.motionStyle)
                            .frame(width: 190)
                    }
                }

                sectionCard {
                    groupTitle(L("声音"))
                    // 开关和音色合成一行：分开两行时，音色下拉永远是一个
                    // 被禁用的控件占着一整行，看着像少了什么。
                    settingRow(L("音效")) {
                        HStack(spacing: 10) {
                            Toggle(L("音效"), isOn: $store.soundEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            CapsuleMenuPicker(options: ScrollSound.allCases,
                                              optionTitle: { $0.title },
                                              selection: Binding(
                                                get: { ScrollSound.named(store.soundName) },
                                                set: { store.soundName = $0.rawValue }))
                                .frame(width: 132)
                                .disabled(!store.soundEnabled)
                        }
                    }
                    rowDivider
                    HStack(spacing: 10) {
                        settingLabel(L("音量"))
                            .foregroundStyle(store.soundEnabled ? Color.primary : Color.secondary)
                        Slider(value: $store.soundVolume, in: 0...1, step: 0.05)
                            .disabled(!store.soundEnabled)
                        Text("\(Int(store.soundVolume * 100))%")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
            // 垂直方向钉死成内容高度：外层 HStack 会被拉到满高并把高度提议下来，
            // 卡片里的 Spacer 会老实吃掉——内容不够就变成一张底下空一大片的卡。
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .top)

            VStack(spacing: 12) {
                sectionCard {
                    groupTitle(L("操作"))
                    AnchorPicker(selection: $store.anchor)
                        .frame(height: 118)
                    captionText(L("鼠标甩到屏幕边缘停一下就展开。"))
                    rowDivider
                    VStack(spacing: 4) {
                        HStack {
                            settingLabel(L("唤出延迟"))
                            Spacer()
                            Text(String(format: L("%.2f 秒"), store.dwell))
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.dwell, in: 0...0.4, step: 0.02)
                        HStack {
                            Text(L("立即"))
                            Spacer()
                            Text(L("慢"))
                        }
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                    }
                    rowDivider
                    settingRow(L("常驻")) {
                        Toggle(L("常驻"), isOn: $store.persistent)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    captionText(L("像 Dock 一样一直挂着，不自动收起；热键或菜单栏可临时收起。"))
                    rowDivider
                    settingRow(L("热键")) {
                        CapsuleMenuPicker(options: HotKeyPreset.allCases,
                                          optionTitle: { $0.title },
                                          selection: $store.hotKey)
                            .frame(width: 190)
                    }
                    captionText(L("再按一次收起。⌃ 空格可能与输入法切换冲突。"))
                    rowDivider
                    settingRow(L("开机启动")) {
                        Toggle(L("开机启动"), isOn: $store.launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
            }
            // 垂直方向钉死成内容高度：外层 HStack 会被拉到满高并把高度提议下来，
            // 卡片里的 Spacer 会老实吃掉——内容不够就变成一张底下空一大片的卡。
            // 两列都钉住，窗口高度按内容给（见 setContentSize），底边就自然齐平。
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 14)
    }

    // MARK: 面板

    private var currentPanel: OrbitPanel? {
        panels.panel(id: editor.selectedID) ?? panels.panels.first
    }

    private var filteredApps: [RingItem] {
        // 可编辑页：左栏是「还没加进来的」候选池，已经在本页的从右边看得到、能删，
        // 左边就不再重复显示。自动页（全部/最近/常用）没有「添加」概念，保持列全部。
        let pool: [RingItem]
        if let panel = currentPanel, !panel.automatic {
            pool = catalog.all.filter { !panels.contains($0.id, in: panel.id) }
        } else {
            pool = catalog.all
        }
        let query = editor.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return pool }
        // 按拨盘显示名搜：改名后在设置里搜短名也能搜到，跟看到的名字一致。
        return pool.filter { catalog.displayName(for: $0).localizedCaseInsensitiveContains(query) }
    }

    private var panelsPage: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                // 页签和操作按钮并成一条工具条：原来页签单独占一整行，
                // 下面工具栏又是一行，两行之间还留 12pt，白吃掉一大截高度。
                pageHeaderBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                rowDivider
                appsEditor
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(cardFill))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(hairline, lineWidth: 0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            captionText(String(format: L("共 %d 页 · 页签双击改名、按住拖动可排序；左右横扫屏幕边缘可切页。"), panels.panels.count))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 10)
    }

    /// 页签 + 页操作同一条工具条；页多时可横向滚动，8 页也不会把按钮挤掉。
    private var pageHeaderBar: some View {
        HStack(spacing: 10) {
            pagesStrip
            Spacer(minLength: 8)
            pagesToolbar
        }
    }

    /// 自定义页签：单击切页、双击就地改名、按住拖动排序。
    /// 选中态直接用系统强调色的蓝色胶囊 + 白字，不再自绘白底/阴影/蓝点。
    private var pagesStrip: some View {
        // 页签并进工具条后不再单独占一整行；页多（最多 8 页）时横向滚动，
        // 不跟右边的操作按钮抢宽度。页签仍是固定宽度，拖动的左右半判定不变。
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(panels.panels.enumerated()), id: \.element.id) { idx, panel in
                let isCurrent = panel.id == editor.selectedID
                ZStack {
                    if editor.renamingPanelID == panel.id {
                        TextField(L("页名"), text: $editor.renamingPanelText, onCommit: {
                            commitPanelRename(panel)
                        })
                        .textFieldStyle(.roundedBorder)
                        .frame(height: 20)
                    } else {
                        Text(panel.name)
                            .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(width: panelTabWidth, height: 26)
                // 整个胶囊都是点击区，单击立刻切页；改名改到右键菜单，避免双击判定拖慢单击。
                .contentShape(Rectangle())
                .onTapGesture {
                    editor.select(panel.id)
                    onPagesChanged()
                }
                .contextMenu {
                    Button(L("重命名")) {
                        guard !panel.automatic else { return }
                        editor.renamingPanelID = panel.id
                        editor.renamingPanelText = panel.name
                    }
                    .disabled(panel.automatic)
                }
                .background(
                    Capsule().fill(isCurrent ? Color.accentColor : Color.clear)
                )
                // 插入指示线：落在左半画在左边、右半画在右边。
                .overlay(alignment: .leading) {
                    if editor.panelDropInsertAt == idx {
                        Rectangle().fill(Color.accentColor).frame(width: 2)
                    }
                }
                .overlay(alignment: .trailing) {
                    if editor.panelDropInsertAt == idx + 1 {
                        Rectangle().fill(Color.accentColor).frame(width: 2)
                    }
                }
                .opacity(editor.draggingPanelID == panel.id ? 0.4 : 1)
                .onDrag {
                    editor.draggingPanelID = panel.id
                    return NSItemProvider(object: panel.id as NSString)
                }
                .onDrop(of: [.text], delegate: panelTabDrop(row: idx))
            }

            // 末尾落点：拖到这里放到最后一页。
            ZStack(alignment: .leading) {
                if editor.panelDropInsertAt == panels.panels.count {
                    Rectangle().fill(Color.accentColor).frame(width: 2)
                }
                Text(L("末尾"))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .frame(width: 36)
            }
            .onDrop(of: [.text],
                    delegate: panelTabDrop(row: panels.panels.count, atEnd: true))
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(panels.panels.isEmpty)
    }

    private var pagesToolbar: some View {
        HStack(spacing: 6) {
            // 「共 N 页」并入底部说明，不再占工具栏一整段宽度。
            if !panels.panels.contains(where: { $0.isRecent }) {
                Button {
                    if let id = panels.addRecentPanel() {
                        editor.select(id)
                        onPagesChanged()
                    }
                } label: {
                    Label(L("最近页"), systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(panels.panels.count >= PanelStore.maxPages)
            }
            if !panels.panels.contains(where: { $0.isFrequent }) {
                Button {
                    if let id = panels.addFrequentPanel() {
                        editor.select(id)
                        onPagesChanged()
                    }
                } label: {
                    Label(L("常用页"), systemImage: "chart.bar.fill")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(panels.panels.count >= PanelStore.maxPages)
            }
            Button { addFolderPage() } label: {
                Label(L("文件夹"), systemImage: "folder.badge.plus")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(CapsuleButtonStyle())
            .disabled(panels.panels.count >= PanelStore.maxPages)
            Button {
                if let id = panels.addPanel() {
                    editor.select(id)
                    onPagesChanged()
                }
            } label: {
                Label(L("新建页"), systemImage: "plus")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(CapsuleButtonStyle(variant: .filled))
            .disabled(panels.panels.count >= PanelStore.maxPages)

            if let panel = currentPanel {
                Rectangle()
                    .fill(hairline)
                    .frame(width: 0.5, height: 14)
                    .padding(.horizontal, 2)
                if !panel.automatic && !panel.isFolder && !panel.isFilePage {
                    Button(L("清空")) {
                        panels.clear(panel.id)
                        onPagesChanged()
                    }
                    .buttonStyle(CapsuleButtonStyle())
                }
                Button(L("删除"), role: .destructive) {
                    panels.removePanel(id: panel.id)
                    editor.select(panels.panels.first?.id ?? "")
                    onPagesChanged()
                }
                .buttonStyle(CapsuleButtonStyle(variant: .destructive))
                // 保护页：始终保底一页，最后一页删不掉。
                .disabled(panels.panels.count <= 1)
            }
        }
    }

    @ViewBuilder
    private var appsEditor: some View {
        if let panel = currentPanel, panel.isFolder {
            // 文件夹页（收纳盘）：可收录多个文件夹，内容实时读取，不显示 app 勾选双栏。
            let paths = panel.effectivePaths
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.accentColor)
                    Text(panel.name)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(String(format: L("%d 个文件夹"), paths.count))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 2)

                if paths.isEmpty {
                    Text(L("还没有添加文件夹。点下面按钮，或把文件夹拖到拨盘上。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(paths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(path)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
                            } label: {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                            .help(L("在访达中显示"))
                            Button {
                                panels.removeFolder(from: panel.id, path: path)
                                onPagesChanged()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L("从这个列表移除"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    }
                }

                Button {
                    addFoldersToCurrentPage()
                } label: {
                    Label(L("添加文件夹"), systemImage: "plus")
                        .font(.system(size: 11))
                }
                .buttonStyle(CapsuleButtonStyle())

                captionText(L("这一页是一个收纳盘：顶层列出你添加的文件夹，点一个进入浏览它的文件和子文件夹。把文件拖到拨盘上会自动弹出这页，松在某个文件夹上就把文件存进去（按住 Option 为移动）。文件夹内容每次展开都会重新读取。"))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if let panel = currentPanel, panel.isFilePage {
            // 混合收纳页：文件夹 + 文件混排，都能点开 / 移出。
            let paths = panel.filePaths ?? []
            let folderPaths = panel.effectivePaths
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color.accentColor)
                    Text(panel.name)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(String(format: L("%d 个文件夹 · %d 个文件"), folderPaths.count, paths.count))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 2)

                if !folderPaths.isEmpty {
                    ForEach(folderPaths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(path)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
                            } label: {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                            .help(L("在访达中打开"))
                            Button {
                                panels.removeFolder(from: panel.id, path: path)
                                onPagesChanged()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L("从这个列表移除"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    }
                }

                if paths.isEmpty {
                    Text(L("还没有收录文件。把文件拖到拨盘上就会真移动进来变成药丸。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(paths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "doc")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 11.5, weight: .medium))
                                Text(path)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: path))
                            } label: {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.plain)
                            .help(L("用默认程序打开"))
                            Button {
                                panels.removeFile(from: panel.id, path: path)
                                onPagesChanged()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L("从这个列表移除"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        addFilesToCurrentPage()
                    } label: {
                        Label(L("添加文件"), systemImage: "plus")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(CapsuleButtonStyle())
                }

                captionText(L("这一页是混合收纳盘：文件夹在上、文件在下。只需一个「添加文件」入口——文件或文件夹都能加入，也会真移动到专属目录（~/Sidle 收藏/），药丸指向新位置；文件夹往上排，文件往下排。拖进来会自动分辨类型。点药丸用默认程序打开，右键可移出收藏。"))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if let panel = currentPanel {
            let editable = !panel.automatic
            let pageApps = catalog.items(for: panel,
                                         recentIDs: recents.orderedIDs,
                                         frequentIDs: recents.frequentIDs)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    catalogColumn(panel: panel, editable: editable)
                    pageColumn(panel: panel, editable: editable, pageApps: pageApps)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !editable {
                    captionText(panel.isRecent
                                ? L("这一页自动收录最近使用的应用，按启动时间排序，不能编辑。想固定顺序就用自定义页。")
                                : panel.isFrequent
                                ? L("这一页按启动次数自动排序，用得多就排在前面，不能编辑。")
                                : L("这一页自动收录全部应用，不能编辑。想自己排就新建一个页面。"))
                }
            }
        } else {
            Text(L("还没有面板。点「新建页」开始搭一页。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 左栏：全部应用（可搜索、可拖出；拖回到这里 = 从本页移除）
    private func catalogColumn(panel: OrbitPanel, editable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                TextField(L("搜索应用"), text: $editor.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.primary.opacity(0.05)))

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filteredApps) { app in
                        let inPage = panels.contains(app.id, in: panel.id)
                        appListRow(app, marked: inPage,
                                   onToggle: editable ? {
                                       if inPage {
                                           panels.remove(app.id, from: panel.id)
                                       } else {
                                           panels.place(app.id, in: panel.id, at: Int.max)
                                       }
                                       onPagesChanged()
                                   } : nil)
                            .padding(.leading, 8)
                            .padding(.trailing, 14)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                            .onDrag {
                                if editable { editor.draggingID = app.id }
                                return NSItemProvider(object: app.id as NSString)
                            }
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(editor.hoverCatalog && editable
                      ? Color.accentColor.opacity(0.10)
                      : Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
        }
        .onDrop(of: [.text], delegate: catalogDrop(panel: panel, enabled: editable))
    }

    /// 右栏：本页应用（拖进来、拖动排序、× 或拖回左边移除）。
    private func pageColumn(panel: OrbitPanel, editable: Bool,
                            pageApps: [RingItem]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(columnTitle(panel: panel, editable: editable))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(pageApps.count)")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .frame(height: 26)

            ScrollView {
                LazyVStack(spacing: 0) {
                    if panel.isRecent, pageApps.isEmpty {
                        Text(L("还没有使用记录。用拨盘（或任意方式）启动应用后，这里会按最近顺序自动收录。"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    if panel.isFrequent, pageApps.isEmpty {
                        Text(L("还没有启动记录。多启动几次应用后，这里会按启动次数自动排序。"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    ForEach(Array(pageApps.enumerated()), id: \.element.id) { idx, app in
                        ZStack(alignment: .top) {
                            // 插入指示线：画在「插到第 idx 位之前」的那一行顶上。
                            if editor.dropInsertAt == idx {
                                Rectangle().fill(Color.accentColor).frame(height: 2)
                            }
                            appListRow(app, marked: false,
                                       trailing: editable ? "xmark.circle.fill" : nil,
                                       showsDragHandle: editable,
                                       onTrailing: {
                                           panels.remove(app.id, from: panel.id)
                                           onPagesChanged()
                                       })
                            .padding(.leading, 8)
                            .padding(.trailing, 26)
                            .frame(height: 34)
                            .contentShape(Rectangle())
                            .opacity(editor.draggingID == app.id ? 0.4 : 1)
                            .onDrag {
                                if editable { editor.draggingID = app.id }
                                return NSItemProvider(object: app.id as NSString)
                            }
                            .onDrop(of: [.text],
                                    delegate: rowDrop(row: idx, panel: panel, enabled: editable))
                        }
                    }
                    // 末尾落点：拖到这里加到最后一格。
                    ZStack(alignment: .top) {
                        if editor.dropInsertAt == pageApps.count {
                            Rectangle().fill(Color.accentColor).frame(height: 2)
                        }
                        if editable {
                            Text(L("拖到这里加到末尾"))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity, minHeight: 22)
                        }
                    }
                    .onDrop(of: [.text],
                            delegate: rowDrop(row: pageApps.count, panel: panel,
                                              enabled: editable, atEnd: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035))
        }
    }

    private func columnTitle(panel: OrbitPanel, editable: Bool) -> String {
        if editable { return L("本页应用") }
        if panel.isRecent { return L("本页应用 · 最近使用") }
        if panel.isFrequent { return L("本页应用 · 常用") }
        return L("本页应用 · 自动收录")
    }

    @ViewBuilder
    private func appIcon(_ app: RingItem) -> some View {
        if let icon = app.icon {
            Image(nsImage: icon)
                .resizable().interpolation(.high)
                .frame(width: 26, height: 26)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(app.color)
                .frame(width: 26, height: 26)
        }
    }

    /// 双栏共用的一行：开关 / 图标 + 显示名（双击改名）+ 可选尾标（右栏的删除与拖动手柄）。
    @ViewBuilder
    private func appListRow(_ app: RingItem, marked: Bool,
                            trailing: String? = nil,
                            showsDragHandle: Bool = false,
                            onTrailing: (() -> Void)? = nil,
                            onToggle: (() -> Void)? = nil) -> some View {
        HStack(spacing: 9) {
            if let onToggle {
                Button(action: onToggle) {
                    Image(systemName: marked ? "checkmark.circle.fill" : "plus.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                        // 已添加=绿色勾，未添加=蓝色加号：两种状态一眼可分。
                        .foregroundStyle(marked ? Color.green : Color.accentColor)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(marked ? L("从本页移除") : L("加到本页"))
            }
            appIcon(app)
            if editor.renamingID == app.id {
                TextField(L("显示名"), text: $editor.renamingText, onCommit: {
                    commitRename(app)
                })
                .textFieldStyle(.roundedBorder)
                .frame(height: 26)
            } else {
                Text(catalog.displayName(for: app))
                    .font(.system(size: 13.5))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        editor.renamingID = app.id
                        editor.renamingText = catalog.customNames[app.id] ?? app.name
                    }
            }
            Spacer(minLength: 4)
            if let trailing, let onTrailing {
                Button(action: onTrailing) {
                    Image(systemName: trailing)
                        .font(.system(size: 15))
                        // 红底白叉：实心圆用系统红，叉是镂空透出的白色，一眼看出是「移除」。
                        .foregroundStyle(.red)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help(L("从本页移除"))
            }
            if showsDragHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .onDrag {
                        editor.draggingID = app.id
                        return NSItemProvider(object: app.id as NSString)
                    }
                    .help(L("拖动排序"))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(hairline)
                .frame(height: 0.5)
                .padding(.leading, onToggle == nil ? 38 : 60)
        }
    }

    /// 右栏某一行的放置代理：按指针落在这一行的上半 / 下半，决定插在它之前 / 之后。
    /// 末尾那行固定落在 count，不按上下半再加一。
    private func rowDrop(row: Int, panel: OrbitPanel, enabled: Bool, atEnd: Bool = false) -> AppRowDrop {
        AppRowDrop(row: row, enabled: enabled, atEnd: atEnd, editor: editor) { index, appID in
            guard enabled, panels.place(appID, in: panel.id, at: index) else { return false }
            editor.clearDrag()
            onPagesChanged()
            return true
        }
    }

    /// 左栏的放置代理：从右栏拖回来 = 从本页移除。
    private func catalogDrop(panel: OrbitPanel, enabled: Bool) -> AppCatalogDrop {
        AppCatalogDrop(enabled: enabled, editor: editor) { appID in
            guard enabled else { return false }
            panels.remove(appID, from: panel.id)
            editor.clearDrag()
            onPagesChanged()
            return true
        }
    }

    /// 页签的放置代理：本页签左半插到它之前、右半插到它之后；末尾落点放最后。
    private func panelTabDrop(row: Int, atEnd: Bool = false) -> PanelTabDrop {
        PanelTabDrop(row: row, atEnd: atEnd, halfWidth: panelTabWidth / 2, editor: editor) { index, panelID in
            guard panels.movePanel(panelID, to: index) else { return false }
            editor.clearDrag()
            onPagesChanged()
            return true
        }
    }

    /// 双击 app 名字后的就地改名提交：写入自定义名（空=恢复真名），退出编辑态。
    /// 拨盘通过 @ObservedObject catalog 观察到 customNames 变化会用新名重绘，
    /// 这里不用手动刷新拨盘。
    private func commitRename(_ app: RingItem) {
        catalog.setCustomName(editor.renamingText, for: app.id)
        editor.renamingID = nil
        editor.renamingText = ""
    }

    /// 页签双击改名提交：写页名、退出编辑态、刷新拨盘的页数/页名显示。
    private func commitPanelRename(_ panel: OrbitPanel) {
        panels.rename(id: panel.id, to: editor.renamingPanelText)
        editor.renamingPanelID = nil
        editor.renamingPanelText = ""
        onPagesChanged()
    }

    // MARK: 关于

    private var aboutPage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            sectionCard(spacing: 14, inset: 18) {
                HStack(spacing: 14) {
                    appBadge(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Sidle")
                            .font(.system(size: 17, weight: .semibold))
                        Text(L("贴边拨盘启动器"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("v\(version)")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                rowDivider
                HStack {
                    settingLabel(L("已收录应用"), size: 14)
                    Spacer()
                    Text("\(store.appCount)")
                        .font(.system(size: 14, weight: .medium))
                        .monospacedDigit()
                }
                rowDivider
                actionRow(L("使用指南"), icon: "book.closed", large: true) { onGuide() }
                rowDivider
                actionRow(L("预览一次"), icon: "play.circle", large: true) { onPreview() }
                rowDivider
                actionRow(L("重新扫描应用"), icon: "arrow.clockwise", large: true) { onRescan() }
                rowDivider
                actionRow(L("导出配置备份…"), icon: "square.and.arrow.up", large: true) { onExportConfig() }
                rowDivider
                actionRow(L("导入配置备份…"), icon: "square.and.arrow.down", large: true) { onImportConfig() }
                rowDivider
                actionRow(L("邮件反馈"), icon: "envelope", large: true) { openFeedbackMail() }
                rowDivider
                actionRow(L("GitHub 反馈"), icon: "bubble.left.and.bubble.right", large: true) { openGitHubIssues() }
                rowDivider
                actionRow(L("请我喝杯咖啡"), icon: "cup.and.saucer", large: true) { showDonateQR() }
            }
            .frame(maxWidth: 860)
            .fixedSize(horizontal: false, vertical: true)
            Text(L("PolyForm Noncommercial 1.0.0 · 个人使用免费，商业使用需授权 · © 2026 小夭"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.bottom, 20)
    }

    /// 邮件反馈：拉起系统邮件 App，收件人和主题都填好，用户补正文即可。
    private func openFeedbackMail() {
        let subject = L("Sidle 反馈").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "Sidle"
        guard let url = URL(string: "mailto:195864606@qq.com?subject=\(subject)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// GitHub 反馈：打开仓库 Issues 列表，能看到已有问题、避免重复提。
    private func openGitHubIssues() {
        guard let url = URL(string: "https://github.com/liaooabc/Sidle/issues") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 弹出微信 / 支付宝收款码：扫码后金额由对方自填，不锁任何功能。
    /// 两张方卡并排，整体比原来一张还紧凑。
    private func showDonateQR() {
        let names = ["QR-WeChat", "QR-Alipay"]
        let images = names.compactMap {
            Bundle.main.url(forResource: $0, withExtension: "png").flatMap { NSImage(contentsOf: $0) }
        }
        guard images.count == 2 else { return }

        let alert = NSAlert()
        alert.messageText = L("请我喝杯咖啡")
        alert.informativeText = L("微信或支付宝扫码，金额随意。感谢你的支持！")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("好的"))

        let side: CGFloat = 150
        let gap: CGFloat = 10
        let panel = NSView(frame: NSRect(x: 0, y: 0,
                                         width: side * 2 + gap, height: side + 16))
        for (i, image) in images.enumerated() {
            let picture = NSImageView(frame: NSRect(x: CGFloat(i) * (side + gap), y: 16,
                                                    width: side, height: side))
            picture.image = image
            picture.imageScaling = .scaleProportionallyUpOrDown
            panel.addSubview(picture)
        }
        alert.accessoryView = panel
        alert.runModal()
    }

    private func appBadge(size: CGFloat) -> some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

// MARK: - 双栏拖放代理

/// payload 就是 app 的 bundle id（NSString），UTType.text。两个栏共用。
private let appDragType: [UTType] = [.text]

private func draggedAppID(_ info: DropInfo, completion: @escaping (String?) -> Void) {
    guard let provider = info.itemProviders(for: appDragType).first else {
        completion(nil); return
    }
    _ = provider.loadObject(ofClass: NSString.self) { object, _ in
        let id = object as? String
        DispatchQueue.main.async { completion(id) }
    }
}

/// 右栏一行：指针在上半插到它之前（row），下半插到它之后（row+1）。
/// 悬停时把落点写进 editor.dropInsertAt 画指示线；离开清掉。
final class AppRowDrop: DropDelegate {
    let row: Int
    let enabled: Bool
    let atEnd: Bool
    let editor: PanelEditor
    let commit: (Int, String) -> Bool

    init(row: Int, enabled: Bool, atEnd: Bool = false, editor: PanelEditor,
         commit: @escaping (Int, String) -> Bool) {
        self.row = row; self.enabled = enabled; self.atEnd = atEnd
        self.editor = editor; self.commit = commit
    }

    func dropEntered(info: DropInfo) { hover(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        hover(info)
        return enabled ? DropProposal(operation: .move) : DropProposal(operation: .forbidden)
    }
    func dropExited(info: DropInfo) {
        if editor.dropInsertAt == row || editor.dropInsertAt == row + 1 {
            editor.dropInsertAt = nil
        }
    }
    /// 拖放结束兜底：无论成功 / 取消，都把指示线和「正在拖」的半透明清掉，
    /// 否则拖到一半又拖走时那一行会一直半透明。
    func dropEnded(info: DropInfo) {
        editor.dropInsertAt = nil
        editor.draggingID = nil
    }
    func performDrop(info: DropInfo) -> Bool {
        guard enabled else { return false }
        // 用松手那一刻的实际位置再算一次，不信任最后一次 hover（可能没触发）。
        let at = slot(info)
        draggedAppID(info) { appID in
            if let appID { _ = self.commit(at, appID) }
            self.editor.dropInsertAt = nil
        }
        return true
    }

    private func slot(_ info: DropInfo) -> Int {
        atEnd ? row : row + (info.location.y > 15 ? 1 : 0)
    }
    private func hover(_ info: DropInfo) {
        guard enabled else { return }
        let at = slot(info)
        if editor.dropInsertAt != at { editor.dropInsertAt = at }
    }
}

/// 左栏整片：把 app 从本页拖回来 = 移除。悬停时整栏高亮。
final class AppCatalogDrop: DropDelegate {
    let enabled: Bool
    let editor: PanelEditor
    let commit: (String) -> Bool

    init(enabled: Bool, editor: PanelEditor, commit: @escaping (String) -> Bool) {
        self.enabled = enabled; self.editor = editor; self.commit = commit
    }

    func dropEntered(info: DropInfo) { if enabled { editor.hoverCatalog = true } }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        if enabled { editor.hoverCatalog = true }
        return enabled ? DropProposal(operation: .move) : DropProposal(operation: .forbidden)
    }
    func dropExited(info: DropInfo) { editor.hoverCatalog = false }
    func dropEnded(info: DropInfo) {
        editor.hoverCatalog = false
        editor.draggingID = nil
    }
    func performDrop(info: DropInfo) -> Bool {
        guard enabled else { return false }
        draggedAppID(info) { appID in
            if let appID { _ = self.commit(appID) }
            self.editor.hoverCatalog = false
        }
        return true
    }
}

/// 页签排序：落在页签左半插到它之前、右半插到它之后；末尾落点固定放最后。
final class PanelTabDrop: DropDelegate {
    let row: Int
    let atEnd: Bool
    let halfWidth: CGFloat
    let editor: PanelEditor
    let commit: (Int, String) -> Bool

    init(row: Int, atEnd: Bool, halfWidth: CGFloat, editor: PanelEditor,
         commit: @escaping (Int, String) -> Bool) {
        self.row = row; self.atEnd = atEnd; self.halfWidth = halfWidth
        self.editor = editor; self.commit = commit
    }

    func dropEntered(info: DropInfo) { hover(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        hover(info)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) {
        if editor.panelDropInsertAt == row || editor.panelDropInsertAt == row + 1 {
            editor.panelDropInsertAt = nil
        }
    }
    func dropEnded(info: DropInfo) {
        editor.panelDropInsertAt = nil
        editor.draggingPanelID = nil
    }
    func performDrop(info: DropInfo) -> Bool {
        let at = slot(info)
        draggedAppID(info) { panelID in
            if let panelID { _ = self.commit(at, panelID) }
            self.editor.panelDropInsertAt = nil
            self.editor.draggingPanelID = nil
        }
        return true
    }

    private func slot(_ info: DropInfo) -> Int {
        atEnd ? row : row + (info.location.x > halfWidth ? 1 : 0)
    }
    private func hover(_ info: DropInfo) {
        let at = slot(info)
        if editor.panelDropInsertAt != at { editor.panelDropInsertAt = at }
    }
}

// MARK: - 吸附位置选择器（无系统对应物，保留自绘）

struct AnchorPicker: View {
    @Binding var selection: Anchor

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color.primary.opacity(0.055),
                                                  Color.primary.opacity(0.012)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                Text(L("屏 幕"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.26))
                ForEach(Anchor.sideAnchors) { anchor in marker(anchor, in: geo.size) }
            }
        }
    }

    private func point(_ anchor: Anchor, in size: CGSize) -> CGPoint {
        let x: CGFloat = anchor.edge == .left ? 7 : size.width - 7
        let top: CGFloat = 26
        let y = top + (size.height - top * 2) * (1 - anchor.along)
        return CGPoint(x: x, y: y)
    }

    private func marker(_ anchor: Anchor, in size: CGSize) -> some View {
        let active = selection == anchor
        return Button { selection = anchor } label: {
            // 胶囊竖条：两端全圆弧，跟统一按钮语言一致。
            Capsule()
                .fill(active
                      ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor,
                                                              Color.accentColor.opacity(0.72)],
                                                     startPoint: .top, endPoint: .bottom))
                      : AnyShapeStyle(Color.primary.opacity(0.16)))
                .frame(width: active ? 9 : 5, height: active ? 52 : 24)
                .overlay(Capsule()
                    .strokeBorder(Color.white.opacity(active ? 0.4 : 0), lineWidth: 0.8))
                .shadow(color: active ? Color.accentColor.opacity(0.5) : .clear, radius: 5)
                .frame(width: 28, height: 64)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.15), value: active)
        }
        .buttonStyle(.plain)
        .position(point(anchor, in: size))
        .help(anchor.title)
    }
}

// MARK: - 窗口

/// 独立的设置窗口。accessory app 的菜单栏不可靠，自己开窗口才能保证弹出。
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: SettingsStore
    private let controller: RingController
    /// 关于页「使用指南」的回调，由 App 注入（打开引导窗）。
    private let onGuide: () -> Void
    private let editor = PanelEditor()
    private let nav = SettingsNav()
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var configObserver: NSObjectProtocol?
    /// 最大化前记住用户拖出来的尺寸，再点绿按钮还原。
    private var restoreFrame: NSRect?

    init(store: SettingsStore, controller: RingController, onGuide: @escaping () -> Void) {
        self.store = store
        self.controller = controller
        self.onGuide = onGuide
        super.init()
        // 导入配置后重新把偏好读回设置面板（外观、音效、玻璃开关等）。
        configObserver = NotificationCenter.default.addObserver(
            forName: .sidleConfigImported, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.store.bind(self.controller)
            self.store.refreshCount()
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    /// - Parameter section: 打开时定位到哪个分区；nil 保持上次停留的分区。
    ///   空页提示点「去设置添加 app」时传 .panels，直接落到面板编辑页。
    func show(section: SettingsSection? = nil) {
        if let section { nav.section = section }
        store.refreshCount()
        if controller.panels.panel(id: editor.selectedID) == nil {
            editor.selectedID = controller.panels.panels.first?.id
        }

        if let window {
            // accessory app 没有 Dock 图标：最小化后必须在这里解最小化，
            // 否则 Cmd+, / 菜单「设置」只能把窗口叫到前面，却仍是最小化态，看起来像丢了。
            if window.isMiniaturized { window.deminiaturize(nil) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsView(store: store,
                                panels: controller.panels,
                                catalog: controller.catalog,
                                recents: controller.recents,
                                editor: editor,
                                nav: nav,
                                onPreview: { [weak self] in self?.controller.flashPreview() },
                                onTogglePreview: { [weak self] in self?.controller.togglePreview() },
                                onRescan: { [weak self] in
                                    self?.controller.reloadApps(force: true)
                                    self?.store.refreshCount()
                                },
                                onPagesChanged: { [weak self] in
                                    self?.controller.refreshPage()
                                },
                                onExportConfig: { [weak self] in
                                    guard let self else { return }
                                    ConfigTransfer.export(from: self.controller)
                                },
                                onImportConfig: { [weak self] in
                                    guard let self else { return }
                                    ConfigTransfer.importConfig(into: self.controller)
                                    if self.controller.panels.panel(id: self.editor.selectedID) == nil {
                                        self.editor.selectedID = self.controller.panels.panels.first?.id
                                    }
                                },
                                onGuide: { [weak self] in self?.onGuide() })
        let hosting = NSHostingController(rootView: view)
        // 不让 SwiftUI 内容高度反推窗口尺寸。默认 900×640 按通用页两列卡片的
        // 实际内容高度给足，打开即铺平、不用滚动。
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = L("Sidle 设置")
        // 补齐交通灯三键：红关闭 / 黄最小化 / 绿缩放。原来只开了 .closable，
        // 所以没有最小化和最大化按钮。
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.delegate = self
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.level = .normal
        switch ProcessInfo.processInfo.environment["ORBIT_APPEARANCE"] {
        case "light": window.appearance = NSAppearance(named: .aqua)
        case "dark": window.appearance = NSAppearance(named: .darkAqua)
        default: window.appearance = nil
        }
        // 默认高度按通用页两列卡片的实际内容高度给足（约 620），打开即铺平、无需滚动；
        // 给多了窗口底下就是一整片空白，反而显得没做完。最小尺寸仍保留 480，
        // 用户手动缩小窗口时才回退到滚动。
        window.setContentSize(NSSize(width: 900, height: 640))
        window.contentMinSize = NSSize(width: 780, height: 480)
        window.center()
        self.window = window

        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow,
                      event.modifierFlags.contains(.command) else { return event }
                switch event.charactersIgnoringModifiers?.lowercased() {
                case ",": self.show(); return nil
                case "w": window.performClose(nil); return nil
                default: return event
                }
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // 开局不把焦点交给首个控件，避免 SwiftUI 顺手把内容滚到中间。
        DispatchQueue.main.async {
            window.makeFirstResponder(nil)
        }
    }

    // MARK: NSWindowDelegate

    /// 绿按钮「最大化」：铺满当前屏幕可用区（避开菜单栏 / Dock），再点还原到用户拖出的尺寸。
    /// 系统默认 zoom 只按内容理想尺寸放大，对固定布局的窗口效果不明确，这里自己接管。
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        guard let screen = window.screen ?? NSScreen.main else { return true }
        let visible = screen.visibleFrame
        let f = window.frame
        let isMax = abs(f.origin.x - visible.origin.x) < 2 &&
                    abs(f.origin.y - visible.origin.y) < 2 &&
                    abs(f.width - visible.width) < 2 &&
                    abs(f.height - visible.height) < 2
        if isMax {
            if let restoreFrame { window.setFrame(restoreFrame, display: true, animate: true) }
        } else {
            restoreFrame = f
            window.setFrame(visible, display: true, animate: true)
        }
        return false
    }
}
