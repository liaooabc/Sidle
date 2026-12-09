import AppKit
import SwiftUI

// MARK: - 药丸带（Core Animation 图层驱动）
//
// 滚动物理（Wheel）、事件入口、RingController 的帧循环都不在这里，也一行没动。
// 这里只负责「画」：原来 RingView.chips 每帧随 `cur` 整棵 SwiftUI 子树重建
// （十几颗 Button + 玻璃底 + 阴影 + 各自的 TimelineView），现在换成：
//
//   ChipBandView（NSViewRepresentable，盖住整盘、坐标系与 SwiftUI 一致）
//     └─ ChipCell × 可见颗数（复用池）
//          ├─ NSHostingView<ChipCellView>   药丸本体，只在换了药丸 / 选中态变了时才重画
//          └─ ChipMotionView                呼吸 / 流光，Core Animation 动画，系统合成器驱动
//
// 滚动时每帧只改 cell 的位置、缩放旋转、透明度、层序——纯图层属性，
// 不触发 SwiftUI 重建，也不触发布局。

// MARK: 可见范围 / 摆放（纯函数，帧循环与测试共用）

enum ChipBandMath {
    /// 本帧要出药的索引（升序）。公式与原 RingView.chips 的 ForEach 逐字对应：
    /// 焦点两侧各多取一圈，空档区不出药，超出半程的不出药。
    static func visibleIndices(focus: CGFloat, count: Int, span: CGFloat, fade: CGFloat,
                               step: CGFloat, gap: ClosedRange<Int>?) -> [Int] {
        guard focus.isFinite, count > 0, span > 0, step > 0 else { return [] }
        let reach = Int(ceil(span / step)) + 1
        let low = max(0, Int(floor(focus)) - reach)
        let high = min(count - 1, Int(ceil(focus)) + reach)
        guard low <= high else { return [] }
        var result: [Int] = []
        result.reserveCapacity(high - low + 1)
        if let gap {
            for idx in low...high where !gap.contains(idx) {
                if abs((CGFloat(idx) - focus) * step) < span { result.append(idx) }
            }
        } else {
            for idx in low...high where abs((CGFloat(idx) - focus) * step) < span {
                result.append(idx)
            }
        }
        return result
    }

    /// 一颗药丸相对焦点的弧偏移、不透明度、是否选中。与原 chip() 里的算法一致：
    /// 选中项永不淡；其余进了淡出区按线性收。
    struct Placement {
        let rel: CGFloat
        let vis: CGFloat
        let selected: Bool
        /// 层序：离焦点越近越在上，与原 zIndex(100 - ratio / span * 100) 同值。
        let z: CGFloat
    }

    static func placement(index: Int, focus: CGFloat, cursor: CGFloat,
                          span: CGFloat, fade: CGFloat, step: CGFloat) -> Placement {
        let rel = (CGFloat(index) - focus) * step
        let ratio = abs(rel)
        let tail = max(0, (ratio - fade) / max(span - fade, 0.0001))
        let selected = abs(CGFloat(index) - cursor) < 0.5
        let vis: CGFloat = selected ? 1 : (ratio <= fade ? 1 : 1 - tail)
        let z = 100 - ratio / max(span, 0.001) * 100
        return Placement(rel: rel, vis: vis, selected: selected, z: z)
    }

    /// 绕视图中心旋转 + 等比缩放的变换。不依赖 layer 的 anchorPoint 取值
    /// （AppKit 的 layer-backed 视图 anchorPoint 不保证是中心）：先按实际 anchorPoint
    /// 把中心挪到原点，变换完再挪回去。rotation 的正负由调用方按坐标系是否翻转决定。
    /// 注意 CATransform3D 的拼接是「后接的先作用」：先写最后生效的平移回位，
    /// 最后才写最先作用的平移到原点。
    static func centeredTransform(rotation: CGFloat, scale: CGFloat, size: CGSize,
                                  anchor: CGPoint) -> CATransform3D {
        let cx = (0.5 - anchor.x) * size.width
        let cy = (0.5 - anchor.y) * size.height
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        if scale != 1 { t = CATransform3DScale(t, scale, scale, 1) }
        if rotation != 0 { t = CATransform3DRotate(t, rotation, 0, 0, 1) }
        return CATransform3DTranslate(t, -cx, -cy, 0)
    }
}

// MARK: 单颗药丸的内容

/// 一颗药丸「长什么样」。只在换了药丸 / 选中态 / 外观变了才不同——
/// 滚动每帧都在变的位置、缩放、透明度不在里面，所以比较相等就不重画。
struct ChipCellState: Equatable {
    var item: RingItem
    /// 拨盘显示名（有短名用短名）。
    var shownName: String
    /// 药丸本体宽。
    var width: CGFloat
    var isSelected: Bool
    var isDropTarget: Bool
    var isSearchField: Bool
    var searchHint: String
    /// 右侧贴边时文字从右往左排（图标在右），跟版面方向一致。
    var rightToLeft: Bool
    var theme: DialTheme
    var scheme: ColorScheme
    var pageIndex: Int
    var themeColor: Bool
    var motionStyle: MotionStyle

    /// 药丸宽度：量一次进缓存（见 ChipWidthCache）。
    /// 量宽度必须用实际渲染的字号 + 字重：文字 14.5pt，选中项是 medium。
    static func width(for name: String, metrics: RingMetrics) -> CGFloat {
        let key = ChipWidthCache.Key(name: name,
                                     minWidth: metrics.chipMinWidth,
                                     maxWidth: metrics.chipWidth,
                                     height: metrics.chipHeight)
        if let cached = ChipWidthCache.shared.widths[key] { return cached }
        let font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        let text = (name as NSString).size(withAttributes: [.font: font]).width
        // 左边距 + 圆标 + 两个 HStack 间距 10×2 + 右边距 12，再留 2pt 抗锯齿余量。
        let icon = metrics.chipHeight - ChipCellView.iconInset * 2
        let chrome = ChipCellView.iconInset + icon + 10 + 10 + 12
        let width = min(max(text + chrome + 2, metrics.chipMinWidth), metrics.chipWidth)
        ChipWidthCache.shared.widths[key] = width
        return width
    }

    // RingItem.== 只认 id；图标、名字、种类在同一个 id 下换了也要重画，这里比全。
    static func == (lhs: ChipCellState, rhs: ChipCellState) -> Bool {
        guard lhs.item.id == rhs.item.id,
              lhs.item.name == rhs.item.name,
              lhs.item.kind == rhs.item.kind,
              lhs.item.url == rhs.item.url,
              lhs.item.hue == rhs.item.hue,
              lhs.item.icon === rhs.item.icon else { return false }
        return lhs.shownName == rhs.shownName
            && lhs.width == rhs.width
            && lhs.isSelected == rhs.isSelected
            && lhs.isDropTarget == rhs.isDropTarget
            && lhs.isSearchField == rhs.isSearchField
            && lhs.searchHint == rhs.searchHint
            && lhs.rightToLeft == rhs.rightToLeft
            && lhs.theme == rhs.theme
            && lhs.scheme == rhs.scheme
            && lhs.pageIndex == rhs.pageIndex
            && lhs.themeColor == rhs.themeColor
            && lhs.motionStyle == rhs.motionStyle
    }
}

/// 药丸本体（图标 + 名字 + 玻璃底 + 阴影 + 拖放高亮）。内容照原 RingView.chip 搬过来；
/// 位置 / 旋转 / 缩放 / 透明度 / 层序不在这里，由 ChipCell 的图层承担。
struct ChipCellView: View {
    let state: ChipCellState?
    let metrics: RingMetrics
    let searchField: NSTextField
    let onLaunch: (RingItem) -> Void

    /// 图标上下各留的空隙。左边距取同一个值，图标圆心才会跟药丸端部的那段圆弧同心。
    static let iconInset: CGFloat = 3.5

    private var h: CGFloat { metrics.chipHeight }
    private var chipIconSize: CGFloat { metrics.chipHeight - Self.iconInset * 2 }
    private var ink: Color { (state?.scheme ?? .light) == .dark ? .white : .black }

    var body: some View {
        ZStack {
            if let s = state {
                pill(s)
                if s.isSearchField { searchBox(s) }
            }
        }
        .frame(width: (state?.width ?? 0) + ChipCell.pad * 2,
               height: h + ChipCell.pad * 2)
    }

    private func pill(_ s: ChipCellState) -> some View {
        let item = s.item
        let w = s.width
        return Button {
            onLaunch(item)
        } label: {
            HStack(spacing: 10) {
                chipIcon(item, size: chipIconSize, isSelected: s.isSelected)

                // 搜索态这颗药丸的文字交给覆盖在上面的 NSTextField，
                // SwiftUI 这里留空，避免同一段文字画两遍。
                if s.isSearchField {
                    Text("")
                } else {
                    Text(s.shownName)
                        .font(.system(size: 14.5, weight: s.isSelected ? .medium : .regular))
                        .foregroundStyle((s.theme == .native ? ink : s.theme.chipText)
                            .opacity(s.isSelected ? 1 : 0.82))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.leading, Self.iconInset)
            .padding(.trailing, 12)
            .frame(width: w, height: h)
            // 图标药丸的玻璃底：永远存在，不受整盘背景开关控制。
            .background {
                ChipBackdrop(radius: metrics.chipRadius, theme: s.theme, scheme: s.scheme)
                    .equatable()
            }
            .overlay {
                if s.isDropTarget {
                    // 文件正悬停在这一颗上：蓝色实环 + 淡蓝底，明确「松手存进这里」。
                    RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                        .fill(Color.accentColor.opacity(0.28))
                    RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2.6)
                }
            }
        }
        .buttonStyle(.plain)
        // 点过药丸后系统会给 Button 留键盘焦点圈，拨盘是纯指针交互，这圈没有价值。
        .focusEffectDisabled()
        .shadow(color: s.theme == .native
                    ? .black.opacity(s.scheme == .dark ? 0.26 : 0.14)
                    : s.theme.chipGlow.opacity(0.7), radius: 12, y: 4)
        .environment(\.layoutDirection, s.rightToLeft ? .rightToLeft : .leftToRight)
    }

    private func searchBox(_ s: ChipCellState) -> some View {
        let leftInset = Self.iconInset + chipIconSize + 10
        let rightInset: CGFloat = 12
        let textWidth = max(s.width - leftInset - rightInset, 20)
        return SearchFieldView(field: searchField, hint: s.searchHint, theme: s.theme)
            .frame(width: textWidth, height: h)
            // 内嵌后输入框按自身固有高度在 h 高的框里居中，文字天然落在药丸垂直中心。
            // 水平按 HStack 的 leading 图标 + 间距、trailing 12 对齐文字区。
            .offset(x: (leftInset - rightInset) / 2)
            .zIndex(2)
    }

    // MARK 图标

    /// 新增 / 动作入口的符号。隔空投送落点药丸（复用 .addFile kind）按 id 认，
    /// 给纸飞机图标，跟「添加文件」一眼区分。
    private func actionIcon(for item: RingItem) -> String {
        if RingController.isAirDropChip(item) { return "paperplane.fill" }
        switch item.kind {
        case .newFolder: return "folder.badge.plus"
        case .newFile: return "doc.badge.plus"
        default: return "plus"
        }
    }

    /// 药丸左边那枚圆形图标：app 用真实系统图标裁圆；文件夹 / 文件 / 虚拟入口自绘渐变圆底 + 符号。
    @ViewBuilder
    private func chipIcon(_ item: RingItem, size: CGFloat, isSelected: Bool) -> some View {
        if let s = state {
            ZStack {
                switch item.kind {
                case .goUp:
                    Circle()
                        .fill(Color.secondary.opacity(0.22))
                    Image(systemName: "arrow.up")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(chipInk(s).opacity(0.9))
                case .addFolder, .newFolder, .addFile, .newFile:
                    gradientDisc(itemIconColors(item), s)
                    Image(systemName: actionIcon(for: item))
                        .font(.system(size: size * (item.kind == .newFolder || item.kind == .newFile ? 0.44 : 0.5), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.97))
                case .folder, .file:
                    gradientDisc(itemIconColors(item), s)
                    Image(systemName: item.kind == .folder ? "folder.fill" : fileGlyph(for: item))
                        .font(.system(size: size * 0.46, weight: .medium))
                        .foregroundStyle(.white.opacity(0.97))
                case .appPage:
                    gradientDisc(itemIconColors(item), s)
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: size * 0.46, weight: .medium))
                        .foregroundStyle(.white.opacity(0.97))
                case .search:
                    gradientDisc([.blue, .cyan], s)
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
                        gradientDisc([item.color, item.deepColor], s)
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
                    // 预选框：套在圆形图标外沿的那圈环，用当前页主题色；关掉主题色则回墨环。
                    let ring: Color = s.theme == .native
                        ? (s.themeColor
                            ? PagePalette.color(for: s.pageIndex, scheme: s.scheme) : ink.opacity(0.9))
                        : s.theme.accent
                    ZStack {
                        if s.theme == .neon {
                            Circle().strokeBorder(ring.opacity(0.32), lineWidth: 5)
                        } else if s.theme == .sakura {
                            Circle().strokeBorder(ring.opacity(0.26), lineWidth: 4.5)
                        }
                        Circle().strokeBorder(ring, lineWidth: 2.2)
                    }
                } else {
                    Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                }
            }
        }
    }

    /// 拨盘内文字色：原生走系统墨色，非原生主题走主题文字色（暗底上才看得清）。
    private func chipInk(_ s: ChipCellState) -> Color {
        s.theme == .native ? ink : s.theme.chipText
    }

    /// 自绘图标的渐变圆底。深色模式下压暗、降饱和；浅色主题盘底是奶白，图标保持鲜亮。
    private func gradientDisc(_ colors: [Color], _ s: ChipCellState) -> some View {
        Circle()
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .brightness(s.scheme == .dark && !s.theme.isLight ? -0.38 : 0)
            .saturation(s.scheme == .dark && !s.theme.isLight ? 0.6 : 1)
            .overlay {
                if s.theme != .native {
                    Circle().strokeBorder(s.theme.chipStroke.opacity(0.45), lineWidth: 1)
                }
            }
    }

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
}

// MARK: 复用的药丸 cell

/// 一颗可见药丸。frame 中心 = 药丸中心；四周留 pad 给阴影。
/// 滚动时每帧只动 place() 里的四样：位置、变换、透明度、层序。
final class ChipCell: NSView {
    static let pad: CGFloat = 30
    /// 隐形底衬比药丸本体多出来的量：宽 +10、高取相邻两颗的间距 +4，
    /// 正好把药丸之间的缝盖住，滚轮落在缝里不会漏到桌面（与原实现相同）。
    static let hitPadX: CGFloat = 10
    static let hitPadY: CGFloat = 4

    let content: NSHostingView<ChipCellView>
    let motion = ChipMotionView()
    private(set) var state: ChipCellState?
    private(set) var chipWidth: CGFloat = 0
    private(set) var chipHeight: CGFloat = 0
    private(set) var hitPitch: CGFloat = 0
    private(set) var center = CGPoint.zero
    private(set) var rotation: CGFloat = 0
    private(set) var scale: CGFloat = 1
    var onLaunch: (RingItem) -> Void = { _ in }

    init() {
        content = NSHostingView(rootView: ChipCellView(state: nil, metrics: RingMetrics(),
                                                        searchField: NSTextField(), onLaunch: { _ in }))
        super.init(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
        content.sizingOptions = [.intrinsicContentSize]
        wantsLayer = true
        motion.wantsLayer = true
        addSubview(content)
        addSubview(motion)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// 换内容 / 换选中态 / 换外观。调用方保证 state 确实变了才调，滚动中不会每帧进来。
    func apply(_ s: ChipCellState, metrics: RingMetrics, searchField: NSTextField) {
        let resized = s.width != state?.width || metrics.chipHeight != chipHeight
        state = s
        chipWidth = s.width
        chipHeight = metrics.chipHeight
        hitPitch = metrics.chipPitch
        if resized {
            setFrameSize(NSSize(width: s.width + Self.pad * 2, height: metrics.chipHeight + Self.pad * 2))
            content.frame = bounds
            motion.frame = CGRect(x: Self.pad, y: Self.pad, width: s.width, height: metrics.chipHeight)
        }
        content.rootView = ChipCellView(state: s, metrics: metrics,
                                        searchField: searchField, onLaunch: onLaunch)
        motion.update(ChipMotionSpec(style: s.motionStyle,
                                     active: s.isSelected,
                                     radius: metrics.chipRadius,
                                     light: s.theme == .native
                                        ? (s.themeColor
                                            ? PagePalette.color(for: s.pageIndex, scheme: s.scheme)
                                            : Color.white)
                                        : s.theme.accent,
                                     themeOn: s.theme == .native ? s.themeColor : true,
                                     scheme: s.scheme,
                                     size: CGSize(width: s.width, height: metrics.chipHeight)))
    }

    /// 每帧摆位。center 是药丸中心（SwiftUI 坐标，y 向下）；
    /// rotation 是 SwiftUI rotationEffect 的语义（正 = 视觉顺时针）。
    func place(center: CGPoint, rotation: CGFloat, scale: CGFloat, alpha: CGFloat, z: CGFloat) {
        self.center = center
        self.scale = scale
        // CATransform3D 的 z 轴正角：坐标系 y 向下（翻转）时是视觉顺时针，y 向上时是逆时针。
        let clockwise: CGFloat = (layer?.isGeometryFlipped ?? false) ? 1 : -1
        self.rotation = rotation * clockwise
        setFrameOrigin(NSPoint(x: center.x - frame.width / 2, y: center.y - frame.height / 2))
        layer?.transform = ChipBandMath.centeredTransform(
            rotation: self.rotation, scale: scale, size: bounds.size,
            anchor: layer?.anchorPoint ?? CGPoint(x: 0.5, y: 0.5))
        alphaValue = alpha
        layer?.zPosition = z
    }

    /// 点是否落在这颗药丸上。body=true 只算药丸本体（点击启动用）；
    /// false 连底衬一起算（滚轮 / 拖放悬停的事件归属）。
    func contains(_ p: CGPoint, body: Bool) -> Bool {
        guard state != nil, !isHidden, scale > 0.001 else { return false }
        let m = CGAffineTransform.identity
            .translatedBy(x: center.x, y: center.y)
            .rotated(by: rotation)
            .scaledBy(x: scale, y: scale)
        let inv = m.inverted()
        let l = p.applying(inv)
        let hw = (chipWidth + (body ? 0 : Self.hitPadX)) / 2
        let hh = body ? chipHeight / 2 : (hitPitch + Self.hitPadY) / 2
        return abs(l.x) <= hw && abs(l.y) <= hh
    }
}

// MARK: 药丸动效（呼吸 / 流光）—— Core Animation

struct ChipMotionSpec: Equatable {
    let style: MotionStyle
    let active: Bool
    let radius: CGFloat
    let light: Color
    let themeOn: Bool
    let scheme: ColorScheme
    let size: CGSize
}

/// 选中药丸的动效层。动画加在 CALayer 上，由系统合成器逐帧推进，
/// 主线程零参与——原来是 TimelineView(.animation) 在 SwiftUI 里每帧重算。
final class ChipMotionView: NSView {
    private var spec: ChipMotionSpec?
    /// 呼吸周期（秒），与原实现一致。
    private static let breathPeriod: Double = 2.4
    /// 流光角速度（度/秒），与原实现一致。
    private static let flowDegreesPerSecond: Double = 90

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ s: ChipMotionSpec) {
        guard s != spec else { return }
        spec = s
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        isHidden = !(s.active && s.style != .off)
        guard !isHidden, let layer, s.size.width > 0, s.size.height > 0 else { return }
        switch s.style {
        case .flow: buildFlow(s, on: layer)
        case .breath: buildBreath(s, on: layer)
        case .off: break
        }
    }

    private func pillPath(_ s: ChipMotionSpec) -> CGPath {
        RoundedRectangle(cornerRadius: s.radius, style: .continuous)
            .path(in: CGRect(origin: .zero, size: s.size))
            .cgPath
    }

    /// 呼吸：白色 / 黑色两层圆角蒙版交替明暗（正弦，2.4s 一周），关键帧动画无限循环。
    /// 相位对齐墙钟：每颗药丸同相，跟原 TimelineView 取时间的方式一致。
    private func buildBreath(_ s: ChipMotionSpec, on layer: CALayer) {
        let period = Self.breathPeriod
        let n = 16
        var times: [NSNumber] = []
        var white: [NSNumber] = []
        var black: [NSNumber] = []
        for k in 0...n {
            let t = Double(k) / Double(n)
            let delta = sin(2 * .pi * t)
            times.append(NSNumber(value: t))
            white.append(NSNumber(value: max(delta, 0) * 0.15))
            black.append(NSNumber(value: max(-delta, 0) * 0.13))
        }
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        for (color, values) in [(NSColor.white, white), (NSColor.black, black)] {
            let shape = CAShapeLayer()
            shape.path = pillPath(s)
            shape.fillColor = color.cgColor
            shape.opacity = 0
            let anim = CAKeyframeAnimation(keyPath: "opacity")
            anim.values = values
            anim.keyTimes = times
            anim.duration = period
            anim.repeatCount = .infinity
            anim.timeOffset = phase
            anim.isRemovedOnCompletion = false
            shape.add(anim, forKey: "breath")
            layer.addSublayer(shape)
        }
    }

    /// 流光：一道亮光沿圆角边框绕圈。三层叠出来——
    ///   root（投影 = 亮段辉光）→ masked（mask = 连续圆角描边）→ beam（角向渐变位图，绕中心旋转）。
    private func buildFlow(_ s: ChipMotionSpec, on layer: CALayer) {
        let light = s.scheme == .light
        let beam: NSColor
        if light && !s.themeOn {
            beam = NSColor(white: 0.14, alpha: 1)
        } else {
            beam = NSColor(s.light).usingColorSpace(.sRGB) ?? .white
        }
        let lineWidth: CGFloat = light ? 2.8 : 2.4
        let bounds = CGRect(origin: .zero, size: s.size)
        let side = Int(ceil(hypot(s.size.width, s.size.height))) + 8

        let root = CALayer()
        root.shadowColor = beam.cgColor
        root.shadowOpacity = light ? 0.35 : 0.5
        root.shadowRadius = light ? 4 : 6
        root.shadowOffset = .zero

        let masked = CALayer()
        masked.frame = bounds

        let ring = CAShapeLayer()
        ring.path = RoundedRectangle(cornerRadius: s.radius, style: .continuous)
            .path(in: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)).cgPath
        ring.fillColor = nil
        ring.strokeColor = NSColor.black.cgColor
        ring.lineWidth = lineWidth
        masked.mask = ring

        let beamLayer = CALayer()
        beamLayer.frame = CGRect(x: (bounds.width - CGFloat(side)) / 2,
                                 y: (bounds.height - CGFloat(side)) / 2,
                                 width: CGFloat(side), height: CGFloat(side))
        beamLayer.contentsGravity = .resize
        if let image = ChipBeamImage.image(beam: beam, light: light, side: side) {
            beamLayer.contents = image
            // 视觉顺时针。坐标系 y 向下时 CATransform3D 的正角才是顺时针，y 向上要取反。
            let turn = 2 * Double.pi * Double(layer.isGeometryFlipped ? 1 : -1)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = turn
            spin.duration = 360 / Self.flowDegreesPerSecond
            spin.repeatCount = .infinity
            spin.timeOffset = Date().timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: spin.duration)
            spin.isRemovedOnCompletion = false
            beamLayer.add(spin, forKey: "spin")
        }
        masked.addSublayer(beamLayer)
        root.addSublayer(masked)
        layer.addSublayer(root)
    }
}

/// 流光的角向渐变位图：中心为圆心，从正上方起顺时针，按原 AngularGradient 的分段给透明度。
/// 只跟「亮段颜色 + 深浅色 + 尺寸」有关，生成一次进缓存——滚动中选中项换来换去也不重算。
enum ChipBeamImage {
    private static var cache: [Key: CGImage] = [:]
    private struct Key: Hashable {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let light: Bool
        let side: Int
    }

    /// 原流光的分段（位置 → 不透明度）。浅色底白玻璃上亮段放宽，深色窄亮段。
    private static let lightStops: [(loc: CGFloat, alpha: CGFloat)] = [
        (0.00, 0), (0.80, 0), (0.89, 0.5), (0.955, 1), (1.00, 0),
    ]
    private static let darkStops: [(loc: CGFloat, alpha: CGFloat)] = [
        (0.00, 0), (0.86, 0), (0.93, 0.55), (0.975, 1), (1.00, 0),
    ]

    static func image(beam: NSColor, light: Bool, side: Int) -> CGImage? {
        let c = (beam.usingColorSpace(.sRGB) ?? beam).withAlphaComponent(1)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = Key(r: UInt8((r * 255).rounded()), g: UInt8((g * 255).rounded()),
                      b: UInt8((b * 255).rounded()), light: light, side: side)
        if let hit = cache[key] { return hit }
        guard let made = render(r: r, g: g, b: b, light: light, px: side * 2) else { return nil }
        cache[key] = made
        return made
    }

    private static func alpha(at loc: CGFloat, stops: [(loc: CGFloat, alpha: CGFloat)]) -> CGFloat {
        guard loc > stops[0].loc else { return stops[0].alpha }
        for i in 1..<stops.count where loc <= stops[i].loc {
            let p0 = stops[i - 1], p1 = stops[i]
            let t = (loc - p0.loc) / max(p1.loc - p0.loc, 0.000001)
            return p0.alpha + (p1.alpha - p0.alpha) * t
        }
        return stops[stops.count - 1].alpha
    }

    private static func render(r: CGFloat, g: CGFloat, b: CGFloat, light: Bool, px: Int) -> CGImage? {
        let steps = 720
        let table: [CGFloat] = (0..<steps).map { i in
            alpha(at: (CGFloat(i) + 0.5) / CGFloat(steps), stops: light ? lightStops : darkStops)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                                  bytesPerRow: px * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = ctx.data
        else { return nil }
        let out = base.assumingMemoryBound(to: UInt8.self)
        let half = CGFloat(px) / 2
        let scale = CGFloat(steps) / (2 * CGFloat.pi)
        var p = 0
        // 位图内存第 0 行是图像顶部：顶部 = 角度 0（正上方），向右顺时针。
        for y in 0..<px {
            let dy = half - (CGFloat(y) + 0.5)
            for x in 0..<px {
                let dx = CGFloat(x) + 0.5 - half
                var theta = CGFloat.pi / 2 - atan2(dy, dx)
                if theta < 0 { theta += 2 * .pi }
                let al = table[min(Int(theta * scale), steps - 1)]
                out[p] = UInt8(min(255, (r * al * 255).rounded()))
                out[p + 1] = UInt8(min(255, (g * al * 255).rounded()))
                out[p + 2] = UInt8(min(255, (b * al * 255).rounded()))
                out[p + 3] = UInt8((al * 255).rounded())
                p += 4
            }
        }
        return ctx.makeImage()
    }
}

// MARK: 药丸带视图

/// 宿主视图标记：药丸带把事件交还给实现了它的祖先（RingHostingView）。
protocol ChipEventRouting: AnyObject {}

/// 药丸带整帧的输入。focus / cursor 每帧变；其余变了才会触发 cell 重画。
struct ChipBandInput: Equatable {
    var items: [RingItem]
    var displayNames: [String: String]
    /// 焦点（格）：静止时是视点槽位，翻页过渡时是带子坐标。
    var focus: CGFloat
    /// 选中判定用的游标（格）：静止时是 wheel.cur，翻页过渡时是带子里的选中序号。
    var cursor: CGFloat
    var gap: ClosedRange<Int>?
    var dropTarget: Int?
    var layout: BandLayout
    var metrics: RingMetrics
    var theme: DialTheme
    var scheme: ColorScheme
    var pageIndex: Int
    var themeColor: Bool
    var motionStyle: MotionStyle
    var searchActive: Bool
    var searchHint: String
}

/// 当前在用的药丸带。宿主视图靠它把「点到了哪颗药丸」问回来（单面板，同时只有一条）。
final class ChipBandView: NSView {
    static weak var active: ChipBandView?

    private var cells: [Int: ChipCell] = [:]
    private var pool: [ChipCell] = []
    private(set) var input: ChipBandInput?

    var onLaunch: (RingItem) -> Void = { _ in }
    var searchField = NSTextField()

    init() {
        super.init(frame: .zero)
        Self.active = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 坐标系与 SwiftUI 一致（y 向下）：frame 由 SwiftUI 摆在盘面原点、铺满整盘。
    override var isFlipped: Bool { true }

    // MARK 每帧更新

    func update(_ input: ChipBandInput) {
        self.input = input
        let m = input.metrics
        let visible = ChipBandMath.visibleIndices(focus: input.focus, count: input.items.count,
                                                  span: m.chipSpan, fade: m.chipFade,
                                                  step: m.chipStep, gap: input.gap)
        // 滚出可见区的 cell 收回池里；刚滚进来的从池里取一个换内容。
        let wanted = Set(visible)
        for idx in cells.keys.filter({ !wanted.contains($0) }) {
            if let cell = cells.removeValue(forKey: idx) {
                cell.isHidden = true
                pool.append(cell)
            }
        }
        for idx in visible {
            let cell = cells[idx] ?? acquire()
            cells[idx] = cell
            cell.onLaunch = onLaunch
            let pl = ChipBandMath.placement(index: idx, focus: input.focus, cursor: input.cursor,
                                            span: m.chipSpan, fade: m.chipFade, step: m.chipStep)
            let state = makeState(idx: idx, placement: pl)
            if cell.state != state {
                cell.apply(state, metrics: m, searchField: searchField)
            }
            // 贴左/右边时药丸水平、整颗沿法线往屏幕内挪半个身位；
            // 贴上/下边时弧点沿水平方向按 chipPitch 排开，药丸转 90° 竖起来，中心落在弧点。
            let a = input.layout.arcAngle(for: pl.rel)
            let arc = CGPoint(x: input.layout.center.x + cos(a) * m.arcRadius,
                              y: input.layout.center.y + sin(a) * m.arcRadius)
            let half = state.width / 2
            let pos: CGPoint
            switch input.layout.edge {
            case .left: pos = CGPoint(x: arc.x + half, y: arc.y)
            case .right: pos = CGPoint(x: arc.x - half, y: arc.y)
            case .bottom, .top: pos = arc
            }
            cell.place(center: pos,
                       rotation: input.layout.edge == .top ? .pi / 2
                           : input.layout.edge == .bottom ? -.pi / 2 : 0,
                       scale: pl.selected ? 1.02 : 0.90 + 0.08 * pl.vis,
                       alpha: pl.vis,
                       z: pl.z)
        }
    }

    private func acquire() -> ChipCell {
        if let reused = pool.popLast() {
            reused.isHidden = false
            return reused
        }
        let cell = ChipCell()
        cell.isHidden = false
        addSubview(cell)
        return cell
    }

    private func makeState(idx: Int, placement pl: ChipBandMath.Placement) -> ChipCellState {
        let input = self.input!
        let item = input.items[idx]
        let shownName = input.displayNames[item.id] ?? item.name
        return ChipCellState(item: item,
                             shownName: shownName,
                             width: item.kind == .search ? input.metrics.searchWidth
                                 : ChipCellState.width(for: shownName, metrics: input.metrics),
                             isSelected: pl.selected,
                             isDropTarget: input.dropTarget == idx,
                             isSearchField: input.searchActive && item.kind == .search,
                             searchHint: input.searchHint,
                             rightToLeft: input.layout.edge == .right,
                             theme: input.theme,
                             scheme: input.scheme,
                             pageIndex: input.pageIndex,
                             themeColor: input.themeColor,
                             motionStyle: input.motionStyle)
    }

    // MARK 命中

    /// 点下是哪颗药丸（见 ChipCell.contains 的两种范围）。重叠时取中心最近的。
    func hitIndex(at p: CGPoint, body: Bool) -> Int? {
        var best: (idx: Int, d: CGFloat)?
        for (idx, cell) in cells where cell.contains(p, body: body) {
            let d = hypot(p.x - cell.center.x, p.y - cell.center.y)
            if best == nil || d < best!.d { best = (idx, d) }
        }
        return best?.idx
    }

    /// 点下药丸本体对应的条目；没点在药丸上返回 nil。
    func item(at p: CGPoint) -> RingItem? {
        guard let input, let idx = hitIndex(at: p, body: true), input.items.indices.contains(idx) else {
            return nil
        }
        return input.items[idx]
    }

    private var eventTarget: NSView? {
        var v = superview
        while let cur = v {
            if cur is ChipEventRouting { return cur }
            v = cur.superview
        }
        return nil
    }

    /// 事件归属：搜索输入框（含编辑时的 field editor）照常自己收；
    /// 药丸及其底衬交给宿主视图（换边 / 拖出 / 双击 / 点击 / 滚轮全在那边）；
    /// 其余返回 nil，穿透到下层 SwiftUI 内容或再由宿主兜底。
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point), hit is NSTextField || hit is NSTextView { return hit }
        guard hitIndex(at: point, body: false) != nil else { return nil }
        return eventTarget ?? superview
    }

    // SwiftUI 偶尔会把事件再转给平台视图。这里一律吞掉、不往上转：
    // 往上转（nextResponder）会回到宿主的 mouseDown，形成递归。真正的事件入口只有宿主。
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

/// 把药丸带嵌进 SwiftUI 树的落点（原来 RingView.chips 的位置）。
struct ChipBand: NSViewRepresentable {
    let input: ChipBandInput
    let searchField: NSTextField
    let onLaunch: (RingItem) -> Void

    func makeNSView(context: Context) -> ChipBandView {
        let view = ChipBandView()
        view.onLaunch = onLaunch
        view.searchField = searchField
        return view
    }

    func updateNSView(_ view: ChipBandView, context: Context) {
        view.onLaunch = onLaunch
        view.searchField = searchField
        view.update(input)
    }
}
