import AppKit
import SwiftUI

// MARK: - 吸附位置

/// 面板贴哪条屏幕边。四个角 = 贴着那条边的靠角位置。
enum Edge: Equatable {
    case left, right, bottom, top
}

/// 屏幕上的吸附点。
enum Anchor: String, CaseIterable, Identifiable {
    case leftBottom, leftCenter, leftTop
    case rightBottom, rightCenter, rightTop
    case bottomCenter, topCenter

    var id: String { rawValue }

    /// 目前只开放左右两侧（上/中/下三个位置）。上下两边先留着，
    /// 等两侧手感定下来再放出来。
    static let sideAnchors: [Anchor] = [.leftTop, .leftCenter, .leftBottom,
                                        .rightTop, .rightCenter, .rightBottom]

    var title: String {
        switch self {
        case .leftBottom: return L("左下角")
        case .leftCenter: return L("左侧中间")
        case .leftTop: return L("左上角")
        case .rightBottom: return L("右下角")
        case .rightCenter: return L("右侧中间")
        case .rightTop: return L("右上角")
        case .bottomCenter: return L("底部中间")
        case .topCenter: return L("顶部中间")
        }
    }

    var edge: Edge {
        switch self {
        case .leftBottom, .leftCenter, .leftTop: return .left
        case .rightBottom, .rightCenter, .rightTop: return .right
        case .bottomCenter: return .bottom
        case .topCenter: return .top
        }
    }

    /// 沿边的位置：0 = 边起点，0.5 = 中点，1 = 边终点（左/右边：起点在下）。
    var along: CGFloat {
        switch self {
        case .leftBottom, .rightBottom: return 0
        case .leftCenter, .rightCenter, .bottomCenter, .topCenter: return 0.5
        case .leftTop, .rightTop: return 1
        }
    }

    /// 指向屏幕内侧的单位向量（AppKit 坐标，y 向上）。
    var inward: CGVector {
        switch edge {
        case .left: return CGVector(dx: 1, dy: 0)
        case .right: return CGVector(dx: -1, dy: 0)
        case .bottom: return CGVector(dx: 0, dy: 1)
        case .top: return CGVector(dx: 0, dy: -1)
        }
    }

    /// 热区：角上是 26×26 的方块，边上是 7pt 宽、居中的六成带。
    func hotZone(in screen: CGRect) -> CGRect {
        switch self {
        case .leftBottom:
            return CGRect(x: screen.minX, y: screen.minY, width: 26, height: 26)
        case .leftTop:
            return CGRect(x: screen.minX, y: screen.maxY - 26, width: 26, height: 26)
        case .rightBottom:
            return CGRect(x: screen.maxX - 26, y: screen.minY, width: 26, height: 26)
        case .rightTop:
            return CGRect(x: screen.maxX - 26, y: screen.maxY - 26, width: 26, height: 26)
        case .leftCenter:
            return CGRect(x: screen.minX, y: screen.midY - screen.height * 0.30,
                          width: 7, height: screen.height * 0.60)
        case .rightCenter:
            return CGRect(x: screen.maxX - 7, y: screen.midY - screen.height * 0.30,
                          width: 7, height: screen.height * 0.60)
        case .bottomCenter:
            return CGRect(x: screen.midX - screen.width * 0.30, y: screen.minY,
                          width: screen.width * 0.60, height: 7)
        case .topCenter:
            return CGRect(x: screen.midX - screen.width * 0.30, y: screen.maxY - 7,
                          width: screen.width * 0.60, height: 7)
        }
    }
}

// MARK: - 尺寸

/// 全部尺寸都从参考视频量出来的比例换算：刻度弧半径 701 / 面板宽 1045 = 0.67，
/// 药丸弧半径 884 / 刻度弧 701 = 1.26，刻度角跨度 ±32°，药丸角间距约 6°。
struct RingMetrics: Equatable {
    /// 药丸最大宽度（真实宽度按名字长度自适应，够放图标 + 名字即可，别拖一长条）。
    var chipWidth: CGFloat = 178
    var chipMinWidth: CGFloat = 100
    var chipHeight: CGFloat = 43
    var chipRadius: CGFloat = 21
    /// 搜索药丸的固定宽度：静息态和输入态共用同一个值，点击时不会突然变长。
    /// 比满宽短一截，又留得下「搜索…」占位文字 + 几个汉字的输入区。
    /// 由 chipWidth 派生，三档尺寸自动跟着缩放。
    var searchWidth: CGFloat { chipWidth * 0.79 }

    /// 刻度弧半径（弦长决定卡片高度）。
    var tickRadius: CGFloat = 400
    /// 一根刻度沿半径方向的长度。
    var tickLength: CGFloat = 16
    /// 相邻两根刻度的角间距。取药丸间距的一半（动态算，不写死）——这样每颗 app
    /// 对应 2 根刻度，停稳在任意一颗时正中必有一根刻度，和固定中心刻度完全重合。
    /// 写死 0.06 时和药丸间距 0.1001 不是整数倍，只有第一颗对得齐，其余都错开。
    var tickStep: CGFloat { chipStep / 2 }
    /// 刻度可见半角。别只跟药丸一起缩：刻度的半径比药丸弧小 16%，
    /// 收同样的角度，刻度带会比药丸带短，弧就框不住两头。
    /// 0.60：配合 chipSpan 0.50 把窗口沿边加长，装得下 9 颗药丸。
    var tickSpan: CGFloat = 0.60

    /// 指针红条 / 滚动条蓝线的统一粗细，两处一定同宽。
    var pointerWeight: CGFloat = 4

    /// 药丸可见半角（含淡出区间）。弧跨度决定一次能看到几个图标，
    /// 太小只能看到 4~5 个，显得空。
    /// 0.50：可见 9 颗（原 0.41 只有 7 颗）。淡出同步外移，两端仍自然收尾。
    var chipSpan: CGFloat = 0.50
    /// 从这个角开始淡出。随 chipSpan 一起放大，保证中间 7 颗全实、两端渐隐。
    var chipFade: CGFloat = 0.35
    /// 滚到第一个 / 最后一个时，整盘还能往外滑的槽位数（单位：颗）。
    ///
    /// 选中项永远吊在弧顶的话，滚到头就是「中间一颗、下面填满、上面空四格」，
    /// 滚到尾反过来。允许越过两端滑出几格，选中那颗就能贴住弧的端头，
    /// 两头都不留空。取 3：正好在淡出区之前，再多一格选中那颗就淡到看不清了。
    var edgePad: CGFloat = 3

    /// 刻度弧顶点距卡片内边缘的距离。
    /// 弧的弓高（r·(1-cos tickSpan) ≈ 61~70pt）比这个值大，弧两端本来就越出窗口
    /// 约 12pt，靠刻度两端渐短渐淡掩盖。
    /// 58 → 50：小夭要求整条带子（刻度 / 滚动条 / 药丸）再往屏幕外挪 8pt，
    /// 代价是两端再多裁 8pt。药丸不受影响（窗口深度同步收窄，相对位置不变）。
    var apexInset: CGFloat = 50
    /// 刻度弧顶点到药丸贴弧边的距离（中间放指针）。
    /// 48：让药丸这一组整体贴近刻度带，别留出一大截空白（旧值 64 显得离刻度远）。
    var gap: CGFloat = 48

    /// 卡片离窗口边缘的留白。
    var cardInset: CGFloat = 8
    /// 卡片内部留白。
    var cardPadding: CGFloat = 16

    var arcRadius: CGFloat { tickRadius + gap }
    /// 相邻药丸的角间距：药丸高度 + 一点缝，缝不能太大否则看到的太少。
    var chipStep: CGFloat { 1.08 * chipHeight / arcRadius }
    /// 一颗药丸在弧上占的长度（pt）。滚动换算的基准：
    /// 手指在触控板上走这么多点，就正好翻一颗——这才是 Apple 那种 1:1 跟手。
    var chipPitch: CGFloat { chipStep * arcRadius }

    /// 卡片深度（从屏幕边往里长多少）。
    var depth: CGFloat { apexInset + gap + chipWidth + cardPadding }
    /// 卡片长度（沿屏幕边多长）。
    var length: CGFloat { 2 * tickRadius * sin(tickSpan) + cardPadding * 2 }

    func scaled(_ f: CGFloat) -> RingMetrics {
        RingMetrics(chipWidth: chipWidth * f,
                    chipMinWidth: chipMinWidth * f,
                    chipHeight: chipHeight * f,
                    chipRadius: chipRadius * f,
                    tickRadius: tickRadius * f,
                    tickLength: tickLength * f,
                    tickSpan: tickSpan,
                    chipSpan: chipSpan,
                    chipFade: chipFade,
                    edgePad: edgePad,
                    apexInset: apexInset * f,
                    gap: gap * f,
                    cardInset: cardInset,
                    cardPadding: cardPadding * f)
    }

    static let small = RingMetrics().scaled(0.88)
    static let medium = RingMetrics()
    static let large = RingMetrics().scaled(1.14)

    /// 设置面板 / 偏好里用字符串存尺寸。
    static func preset(_ name: String) -> RingMetrics {
        switch name {
        case "small": return .small
        case "large": return .large
        default: return .medium
        }
    }

    /// 视点槽位：`cur` 在两端被夹住，夹住的那一截就是整盘外滑的量；rubber 是
    /// 纯视觉拉伸，不改选中。原在 RingView.focusPosition / RingController.dropFocus
    /// 各写一遍，抽到这里避免两处公式漂移（Tier 3 纯函数测试也覆盖它）。
    func focusPosition(cur: CGFloat, rubber: CGFloat, count: Int) -> CGFloat {
        let last = CGFloat(count - 1)
        guard last > edgePad * 2 else { return cur + rubber }
        return min(max(cur, edgePad), last - edgePad) + rubber
    }

    /// 反查：当前尺寸离哪一档最近（用来在设置面板里回显选中态）。
    var presetName: String {
        let candidates: [(String, CGFloat)] = [("small", Self.small.tickRadius),
                                              ("medium", Self.medium.tickRadius),
                                              ("large", Self.large.tickRadius)]
        let nearest = candidates.min { abs($0.1 - tickRadius) < abs($1.1 - tickRadius) }
        return nearest?.0 ?? "medium"
    }
}

// MARK: - 版面

/// 一块贴在屏幕边上的「浅弧刻度带」。
///
/// 弧心在屏幕外侧：刻度弧顶点贴着屏幕边，药丸从弧线往里长，
/// 弧度很浅（弓高只有几十 pt），所以看起来是一条带子而不是一个半圆。
struct BandLayout: Equatable {
    let edge: Edge
    let size: CGSize
    /// 弧心（视图坐标，y 向下）。
    let center: CGPoint
    /// 指向屏幕内侧的角（视图坐标）。
    let angle: CGFloat

    init(edge: Edge, metrics: RingMetrics) {
        self.edge = edge
        let depth = metrics.depth + metrics.cardInset * 2
        let length = metrics.length + metrics.cardInset * 2
        switch edge {
        case .left, .right:
            size = CGSize(width: depth, height: length)
        case .bottom, .top:
            size = CGSize(width: length, height: depth)
        }

        let inset = metrics.cardInset + metrics.apexInset
        let apex: CGPoint
        switch edge {
        case .left:
            apex = CGPoint(x: inset, y: size.height / 2)
            angle = 0
        case .right:
            apex = CGPoint(x: size.width - inset, y: size.height / 2)
            angle = .pi
        case .bottom:
            apex = CGPoint(x: size.width / 2, y: size.height - inset)
            angle = -.pi / 2
        case .top:
            apex = CGPoint(x: size.width / 2, y: inset)
            angle = .pi / 2
        }
        center = CGPoint(x: apex.x - cos(angle) * metrics.tickRadius,
                         y: apex.y - sin(angle) * metrics.tickRadius)
    }

    /// 把「相对弧顶的角偏移」换算成视图里的实际角度。
    ///
    /// 贴左边时基准角是 0、贴右边是 π，y 分量恰好反号（`sin(π+x) = -sin x`）。
    /// 若两处都用 `angle + offset`，同一份 app 列表在左边从上到下是正序、
    /// 到右边就会倒过来，滚动方向也跟着反。右侧把偏移取反，两边顺序就一致。
    /// 上下边沿用原来的正向（拖动换边只在左右之间，上下是设置里选的）。
    func arcAngle(for offset: CGFloat) -> CGFloat {
        edge == .right ? angle - offset : angle + offset
    }

    /// 窗口在屏幕坐标系里的位置（AppKit，原点左下）。
    func frame(on screen: CGRect, anchor: Anchor) -> CGRect {
        let margin: CGFloat = 0
        var origin = CGPoint.zero
        switch edge {
        case .left:
            origin.x = screen.minX + margin
            origin.y = alongOrigin(screen.minY, screen.maxY, anchor.along)
        case .right:
            origin.x = screen.maxX - size.width - margin
            origin.y = alongOrigin(screen.minY, screen.maxY, anchor.along)
        case .bottom:
            origin.y = screen.minY + margin
            origin.x = alongOrigin(screen.minX, screen.maxX, anchor.along)
        case .top:
            origin.y = screen.maxY - size.height - margin
            origin.x = alongOrigin(screen.minX, screen.maxX, anchor.along)
        }

        let rect = CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height)
        // 夹在屏幕内，避免贴角时溢出。
        let x = min(max(rect.minX, screen.minX), max(screen.minX, screen.maxX - size.width))
        let y = min(max(rect.minY, screen.minY), max(screen.minY, screen.maxY - size.height))
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private func alongOrigin(_ low: CGFloat, _ high: CGFloat, _ along: CGFloat) -> CGFloat {
        let room = high - low - (edge == .left || edge == .right ? size.height : size.width)
        if along <= 0 { return low + 12 }
        if along >= 1 { return low + room - 12 }
        return low + room / 2
    }
}

// MARK: - 应用目录

struct RingItem: Identifiable, Equatable {
    /// 这一类条目是什么。默认 app，保证所有老代码构造点无需改动。
    enum Kind: Equatable {
        case app
        /// 文件夹页里的文件：点击用系统默认程序打开。
        case file
        /// 文件夹页里的子文件夹 / 收纳盘顶层收录的文件夹：点击进入浏览。
        case folder
        /// 文件夹页里「返回上级」的虚拟项，只在子目录里出现。
        case goUp
        /// 收纳盘顶层的「添加文件夹」按钮：点它弹选择器收录新文件夹。
        case addFolder
        /// 文件夹页里的「新建文件夹」按钮：点它弹命名窗口，在当前位置真的 mkdir。
        case newFolder
        /// 混合收纳页顶层的「添加文件」按钮：选已有文件，真移动到这一页专属目录。
        case addFile
        /// 混合收纳页顶层的「新建文件」按钮：弹命名窗口建一个空文件并收录。
        case newFile
        /// 拖 .app 进来时临时出现的「可编辑 app 页」药丸：拖到哪页就加进哪页。
        /// 渲染走跟普通 app 完全同一套 chip，形状和圆角一模一样。
        case appPage
        /// 最近使用页排在第一颗的「搜索」入口：点它进入拨盘内全局搜索。
        case search
    }

    let id: String
    let name: String
    let url: URL
    let hue: Double
    /// 真实 app / 文件图标。取不到时退回「彩色圆底 + 首字母」。
    let icon: NSImage?
    /// 条目种类。默认 app——app 目录构造时不传即可。
    var kind: Kind = .app
    /// 属于哪个文件夹页（用页 id 认，click 时据此定位当前浏览目录）。
    /// app 条目为 nil。
    var folderPageID: String? = nil

    /// 图标是 NSImage，不能直接参与比较；列表本身只按 id 认身份。
    static func == (lhs: RingItem, rhs: RingItem) -> Bool { lhs.id == rhs.id }

    /// 全局搜索入口药丸：每页（除文件子目录）第一颗共用，id 固定，
    /// 一次搜全部 app + 收藏文件；点击由 RingController 按 kind == .search 分发到 enterSearchMode。
    static let searchEntry = RingItem(id: "__search_entry__", name: L("搜索…"),
                                      url: URL(fileURLWithPath: "/"), hue: 0.58,
                                      icon: nil, kind: .search)

    var glyph: String { String(name.prefix(1)).uppercased() }

    /// app 兜底圆底用 Apple 强调色，文件夹/文件图标走同一套（见 AccentPalette）。
    var color: Color { AccentPalette.pair(for: hue).0 }
    var deepColor: Color { AccentPalette.pair(for: hue).1 }
}

/// Apple 系统强调色板，给文件/文件夹/app 兜底圆底用。
///
/// 每项是 [亮, 暗] 两档：渐变从亮到暗，白色符号才压得住。颜色取 Apple HIG
/// 浅色模式标准 system color（不随深浅模式变，玻璃上两档都稳）。
/// 之前用连续 hue + 固定饱和度/亮度，拍出来全是相近的灰绿/黄褐，分辨不出；
/// 换成离散的强调色后，相邻条目也能跳到明显不同的色系。
enum AccentPalette {
    private static let pairs: [(Color, Color)] = [
        (Color(red: 1.00, green: 0.23, blue: 0.19), Color(red: 0.72, green: 0.11, blue: 0.09)), // systemRed
        (Color(red: 1.00, green: 0.58, blue: 0.00), Color(red: 0.72, green: 0.38, blue: 0.00)), // systemOrange
        (Color(red: 1.00, green: 0.80, blue: 0.00), Color(red: 0.72, green: 0.56, blue: 0.00)), // systemYellow
        (Color(red: 0.20, green: 0.78, blue: 0.35), Color(red: 0.09, green: 0.55, blue: 0.23)), // systemGreen
        (Color(red: 0.00, green: 0.78, blue: 0.75), Color(red: 0.00, green: 0.54, blue: 0.52)), // systemMint
        (Color(red: 0.19, green: 0.69, blue: 0.78), Color(red: 0.08, green: 0.47, blue: 0.55)), // systemTeal
        (Color(red: 0.20, green: 0.68, blue: 0.90), Color(red: 0.08, green: 0.45, blue: 0.66)), // systemCyan
        (Color(red: 0.00, green: 0.48, blue: 1.00), Color(red: 0.00, green: 0.31, blue: 0.70)), // systemBlue
        (Color(red: 0.35, green: 0.34, blue: 0.84), Color(red: 0.22, green: 0.21, blue: 0.60)), // systemIndigo
        (Color(red: 0.69, green: 0.32, blue: 0.87), Color(red: 0.48, green: 0.19, blue: 0.63)), // systemPurple
        (Color(red: 1.00, green: 0.18, blue: 0.33), Color(red: 0.72, green: 0.09, blue: 0.21)), // systemPink
        (Color(red: 0.64, green: 0.52, blue: 0.37), Color(red: 0.44, green: 0.34, blue: 0.23)), // systemBrown
    ]

    /// hue（0..1，来自路径 hash）映射到一组强调色。用低位索引，
    /// 相近文件名也能分散到不同色系（配合 hue(for:) 的雪崩混合）。
    static func pair(for hue: Double) -> (Color, Color) {
        let raw = Int((hue * 1_000_000).rounded())
        return pairs[raw % pairs.count]
    }
}

enum Catalog {

    static func scan() -> [RingItem] {
        let fm = FileManager.default
        // 只扫应用主目录，不扫 Utilities（实用工具）——里面的系统/终端类小工具
        // 不进拨盘，也不出现在设置面板的候选里。自动页取全部、自定义页按 id 查，
        // 都基于这份结果，所以去掉扫描源一处即可，已保存的面板里也不会残留。
        var roots = ["/Applications",
                     "/System/Applications"]
        let home = fm.homeDirectoryForCurrentUser
        roots.append(home.appendingPathComponent("Applications").path)

        var seen = Set<String>()
        var items: [RingItem] = []
        let selfPath = Bundle.main.bundleURL.standardizedFileURL.path

        /// 收一个 .app：路径去重、拿 bundle 真名，加进列表。
        func collect(_ url: URL) {
            let path = url.standardizedFileURL.path
            if path == selfPath { return }
            guard seen.insert(path).inserted else { return }
            guard let bundle = Bundle(url: url) else { return }
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let id = bundle.bundleIdentifier ?? path
            items.append(RingItem(id: id, name: name, url: url,
                                  hue: hue(for: id), icon: icon(for: url, path: path)))
        }

        for root in roots {
            let urls = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                    includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles])) ?? []
            for url in urls {
                if url.pathExtension == "app" {
                    // 顶层就是 app（绝大多数软件）。
                    collect(url)
                } else if let isDir = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory,
                          isDir {
                    // Adobe 这类软件装在同名子文件夹里（/Applications/Adobe Photoshop 2027/
                    // → Adobe Photoshop .app），再往下一层才拿得到。只下一层、且只认 .app：
                    // 不递归进 .app 包内部（里面是数不清的嵌套 framework/helper）。
                    let sub = (try? fm.contentsOfDirectory(at: url,
                                                           includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])) ?? []
                    for child in sub where child.pathExtension == "app" {
                        collect(child)
                    }
                }
            }
        }
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return items
    }

    /// 取 app 的真实图标（Big Sur 之后的圆角方形）。
    ///
    /// `icon(forFile:)` 返回的是 NSWorkspace 的共享缓存对象，直接改 size 会污染
    /// 其它调用方，所以先 copy 一份。图标本身给 64pt，2x 屏幕上按 32pt 显示刚好。
    static func icon(for url: URL, path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let image = NSWorkspace.shared.icon(forFile: path).copy() as? NSImage else { return nil }
        image.size = NSSize(width: 64, height: 64)
        return image
    }

    static func hue(for seed: String) -> Double {
        var hash: UInt64 = 14695981039346656037 // FNV-1a offset basis
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        // murmur3 finalizer：让「截屏 2026-11-24 11.00.01.png」这种只差几个字符的
        // 文件名也落到完全不同的色系，不再挤在同一段绿黄褐里。
        hash ^= hash >> 33
        hash = hash &* 0xff51afd7ed558ccd
        hash ^= hash >> 33
        return Double(hash % 1_000_000) / 1_000_000
    }
}

/// 每页一个主题色：页面小点、滚动条、选中药丸描边三处共用，
/// 保证「同一页三处同色、不同页颜色不同」。按页序号固定分配，改名不会乱变。
enum PagePalette {
    /// 用户自定义覆盖：页序号 -> "#RRGGBB"。设置面板写、拨盘每帧读。
    /// 存 UserDefaults（而不是内存单例），这样导入导出配置、重启都能跟着走。
    static let overrideKey = "orbit.pageColors"

    /// 8 页各一色，深浅模式各一套，保证在玻璃底上够明显、彼此好区分。
    private static let light: [Color] = [
        Color(red: 0.00, green: 0.48, blue: 1.00),  // 蓝
        Color(red: 0.13, green: 0.65, blue: 0.30),  // 绿
        Color(red: 0.95, green: 0.52, blue: 0.04),  // 橙
        Color(red: 0.58, green: 0.28, blue: 0.85),  // 紫
        Color(red: 0.90, green: 0.20, blue: 0.20),  // 红
        Color(red: 0.04, green: 0.58, blue: 0.70),  // 青
        Color(red: 0.90, green: 0.18, blue: 0.45),  // 粉
        Color(red: 0.72, green: 0.52, blue: 0.00),  // 黄
    ]
    private static let dark: [Color] = [
        Color(red: 0.20, green: 0.66, blue: 1.00),
        Color(red: 0.20, green: 0.86, blue: 0.38),
        Color(red: 1.00, green: 0.65, blue: 0.15),
        Color(red: 0.75, green: 0.40, blue: 0.95),
        Color(red: 1.00, green: 0.30, blue: 0.30),
        Color(red: 0.25, green: 0.81, blue: 0.95),
        Color(red: 1.00, green: 0.30, blue: 0.55),
        Color(red: 1.00, green: 0.82, blue: 0.10),
    ]

    /// 自定义色的内存缓存。拨盘渲染一帧要取好几次色，不能每次都去解
    /// UserDefaults 的字典；设置里改了颜色调 invalidateCustom() 让它重读。
    private static var customCache: [Int: Color]?

    private static func normalized(_ index: Int) -> Int {
        ((index % 8) + 8) % 8
    }

    private static func customColors() -> [Int: Color] {
        if let cache = customCache { return cache }
        let raw = UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String] ?? [:]
        var parsed: [Int: Color] = [:]
        for (key, hex) in raw {
            guard let index = Int(key), let color = Color(hexString: hex) else { continue }
            parsed[index] = color
        }
        customCache = parsed
        return parsed
    }

    /// 设置里改色后必须调一次，否则拨盘还会用旧缓存。
    static func invalidateCustom() {
        customCache = nil
    }

    /// 写入 / 清除某一页的自定义色。hex 传 nil = 恢复该页的内置色。
    static func setCustom(hex: String?, for index: Int) {
        var raw = UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String] ?? [:]
        let key = String(normalized(index))
        if let hex {
            raw[key] = hex
        } else {
            raw.removeValue(forKey: key)
        }
        UserDefaults.standard.set(raw, forKey: overrideKey)
        customCache = nil
    }

    /// 是否被用户改过（用来给「恢复默认」按钮置灰）。
    static func hasCustom(for index: Int) -> Bool {
        (UserDefaults.standard.dictionary(forKey: overrideKey) as? [String: String])?[String(normalized(index))] != nil
    }

    /// 清空全部自定义，回到内置 8 色。
    static func resetAll() {
        UserDefaults.standard.removeObject(forKey: overrideKey)
        customCache = nil
    }

    static func color(for index: Int, scheme: ColorScheme) -> Color {
        let n = normalized(index)
        if let custom = customColors()[n] { return custom }
        let palette = scheme == .dark ? dark : light
        return palette[n % palette.count]
    }
}

extension Color {
    /// "#RRGGBB" / "RRGGBB" → Color。非法格式返回 nil（调用方回落到内置色）。
    init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(.sRGB,
                  red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255,
                  opacity: 1)
    }

    /// Color → "#RRGGBB"。ColorPicker 拿到的可能是任意色彩空间，
    /// 统一转到 sRGB 再取分量，避免 P3 色存进去、下次读出来偏色。
    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.black
        return String(format: "#%02X%02X%02X",
                      Int((ns.redComponent * 255).rounded()),
                      Int((ns.greenComponent * 255).rounded()),
                      Int((ns.blueComponent * 255).rounded()))
    }
}

enum Debug {
    /// 默认关闭：滚动监听里的日志是逐事件打的，落盘 I/O 会直接拖慢滚动。
    /// 需要排查时用 `ORBIT_DEBUG=1` 启动。
    static let enabled = ProcessInfo.processInfo.environment["ORBIT_DEBUG"] == "1"

    static func log(_ message: String) {
        guard enabled else { return }
        let line = "[\(Date())] \(message)\n"
        let url = URL(fileURLWithPath: "/tmp/orbit-debug.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8) ?? Data())
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
