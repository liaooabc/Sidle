//
//  NativeGlass.swift
//  「和原生 Dock 一模一样」的玻璃 —— 可整文件拖入任意 macOS App 工程
//
//  2026-11-21 在 Docky 上验证通过（macOS 27.3），源头参考 Tungsten Edge。
//  一个文件、零依赖，同模块直接 copy 进 Sources 即可。
//
//  ─────────────────────────────────────────────────────────────
//  一、要解决的两个问题
//  ─────────────────────────────────────────────────────────────
//  1) 「像」vs「一模一样」
//     公开 API（NSGlassEffectView / SwiftUI .glassEffect）只开放了一档通用材质。
//     原生 Dock 用的是私有 variant 3：底板色、随背景明暗自动变化的 1px 亮边、
//     左侧那道厚度暗线、内折射，全由系统自己画。
//     用了 variant 之后 **绝对不要再手绘** tint / 顶部反光 / 描边 —— 会变成双层白边。
//
//  2) 失焦变白磨砂 / 只透不雾
//     这是两个独立的病，必须分别治：
//       · 失焦变白  = 窗口不是 key window，系统按「App 非活动」烘焙了降级材质。
//                     药：窗口自称永远活跃（NativeGlassPanel）+ SwiftUI 侧钉住 appearsActive。
//       · 只透不雾  = 窗口里没有 behindWindow 的订阅者，WindowServer 不持续喂背景数据，
//                     模糊停在某一帧。药：垫一层 alpha 只有 3/255 的 NSVisualEffectView。
//
//  ─────────────────────────────────────────────────────────────
//  二、三层结构（缺一层就出问题）
//  ─────────────────────────────────────────────────────────────
//     ┌ 内容（图标 / 文字 / 按钮）
//     ├ NativeGlass        ← variant 3 玻璃板（或公开回退）
//     ├ NativeBackdrop     ← 3/255 透明订阅层，看不见，只为维持模糊数据流
//     └ NativeGlassPanel   ← 窗口层：永远自称活跃
//
//  ─────────────────────────────────────────────────────────────
//  三、怎么用
//  ─────────────────────────────────────────────────────────────
//    // 1. 窗口必须继承 NativeGlassPanel（NSPanel 或 NSWindow 都行）
//    final class MyPanel: NativeGlassPanel {
//        override var canBecomeKey: Bool { true }
//    }
//
//    // 2. SwiftUI 里当背景铺上去，圆角给它，别再自己 clipShape 裁边
//    content
//        .background {
//            NativeGlass(cornerRadius: 28)
//        }
//
//    // 3. 如果背后是 NSView 层级（非 SwiftUI），直接
//    NativeGlassInstaller.install(in: someView, cornerRadius: 28)
//
//  ─────────────────────────────────────────────────────────────
//  四、代价与兜底
//  ─────────────────────────────────────────────────────────────
//    · 私有 selector：不能上架 App Store；系统升级可能改名。
//    · 所有调用点都先问 NativeGlassPrivate.isAvailable，
//      拿不到就整段回退到公开 .glassEffect / NSVisualEffectView。
//      最坏结果是「退回普通磨砂」，不会崩、不会白屏。
//

import AppKit
import SwiftUI

// MARK: - 私有 API 桥

enum NativeGlassPrivate {

    /// 原生 Dock 自己用的材质号。实测 3 = Dock 材质；其它值未系统验证。
    static let dockVariant = 3

    private static let setVariantSel = NSSelectorFromString("set_variant:")
    private static let windowStateSel = NSSelectorFromString("_windowChangedKeyState")

    /// 系统是否还认这套私有入口。整个方案的总开关。
    static let isAvailable: Bool = {
        guard let cls = NSClassFromString("NSGlassEffectView") else { return false }
        return cls.instancesRespond(to: setVariantSel)
    }()

    /// 塞 variant。返回 false 表示系统不认，调用方应回退。
    @discardableResult
    static func setVariant(_ view: NSView, _ variant: Int) -> Bool {
        guard view.responds(to: setVariantSel),
              let method = class_getInstanceMethod(type(of: view), setVariantSel)
        else { return false }
        typealias Call = @convention(c) (AnyObject, Selector, Int) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(view, setVariantSel, variant)
        return true
    }

    /// 让视图按「窗口当前是否活跃」重新采样材质。
    ///
    /// AppKit 只在视图入窗口那一刻烘焙一次活跃态，之后只有 key 状态变化才重采样。
    /// 贴边面板永远成不了 key window，也就永远收不到那次刷新 —— 所以必须手动调。
    @discardableResult
    static func refreshWindowState(_ view: NSView) -> Bool {
        guard view.responds(to: windowStateSel),
              let method = class_getInstanceMethod(type(of: view), windowStateSel)
        else { return false }
        typealias Call = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: Call.self)(view, windowStateSel)
        return true
    }
}

// MARK: - 窗口层：永远自称活跃

/// 让窗口把「是否活跃」的私有判定一律答 true。
///
/// 不加 override：父类没有公开声明，加了编译不过。系统哪天改了 selector 名，
/// 最坏结果就是退回原来「会变灰」，不会崩。
class NativeGlassPanel: NSPanel {
    @objc(_hasActiveAppearance) func ngActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func ngActiveAppearanceIgnoringKey() -> Bool { true }
    @objc(_hasKeyAppearance) func ngKeyAppearance() -> Bool { true }
    @objc(_hasMainAppearance) func ngMainAppearance() -> Bool { true }
    @objc(_hasActiveControls) func ngActiveControls() -> Bool { true }
}

/// 普通窗口版本（不想用 NSPanel 时）。
class NativeGlassWindow: NSWindow {
    @objc(_hasActiveAppearance) func ngActiveAppearance() -> Bool { true }
    @objc(_hasActiveAppearanceIgnoringKeyFocus) func ngActiveAppearanceIgnoringKey() -> Bool { true }
    @objc(_hasKeyAppearance) func ngKeyAppearance() -> Bool { true }
    @objc(_hasMainAppearance) func ngMainAppearance() -> Bool { true }
    @objc(_hasActiveControls) func ngActiveControls() -> Bool { true }
}

// MARK: - 玻璃视图本体

/// 承载 variant 3 的玻璃视图。
///
/// `contentView` 必须给一个：系统靠它把材质滤镜建起来，没有就只出边缘不出底。
@available(macOS 26.0, *)
final class NativeGlassPlateView: NSGlassEffectView {
    private var occlusionObserver: NSObjectProtocol?
    var variant: Int = NativeGlassPrivate.dockVariant

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = occlusionObserver {
            NotificationCenter.default.removeObserver(observer)
            occlusionObserver = nil
        }
        guard let window else { return }
        // 下一轮 RunLoop：此刻面板可能还没 order in。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NativeGlassPrivate.setVariant(self, self.variant)
            NativeGlassPrivate.refreshWindowState(self)
        }
        // 遮挡状态变化（首次出现 / 被盖住 / 重新露出）也会让系统重采样，跟着刷。
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            NativeGlassPrivate.refreshWindowState(self)
        }
        _ = window
    }

    deinit {
        if let observer = occlusionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

@available(macOS 26.0, *)
struct NativeGlassPlate: NSViewRepresentable {
    let cornerRadius: CGFloat
    let variant: Int

    func makeNSView(context: Context) -> NativeGlassPlateView {
        let view = NativeGlassPlateView()
        view.contentView = NSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: NativeGlassPlateView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: NativeGlassPlateView) {
        view.variant = variant
        view.cornerRadius = cornerRadius
        // 板感全靠材质本身，别用 alphaValue 削 —— 那会一起削掉模糊。
        view.alphaValue = 1
        // 注意：这里设 appearance **没用**。实测（2026-11-21 Orbit）玻璃不看
        // view.effectiveAppearance，只看「窗口是否 key / App 是否活跃」；两者都是 false 时
        // 会渲染成一块厚白磨砂（系统浅色模式下）。见文件末尾坑 9。
        NativeGlassPrivate.setVariant(view, variant)
        // 内部 contentView 没尺寸时玻璃可能按 0 尺寸建滤镜。
        view.contentView?.frame = view.bounds
        NativeGlassPrivate.refreshWindowState(view)
    }
}

// MARK: - 背景订阅层（「只透不雾」的解药）

/// alpha 只有 3/255，肉眼看不见，唯一作用是让 WindowServer 持续把窗口背后的
/// 内容模糊后喂上来。少了它，上层玻璃能看见建筑细节，却一点也不朦胧。
///
/// 用 `.underWindowBackground` 而不是 `.sidebar`：订阅层不参与观感，
/// 选最中性的那一档，免得它自己的材质色透出来污染底色。
struct NativeBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .underWindowBackground
        view.state = .active
        view.isEmphasized = false
        view.alphaValue = 3.0 / 255.0
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - SwiftUI 入口

/// 一块「原生 Dock 级」玻璃背景。
///
/// 用法：`content.background { NativeGlass(cornerRadius: 28) }`
/// 不要再外面套 `.clipShape` —— 会裁掉 variant 自带的边缘亮线。
///
/// 只支持圆角矩形：私有 variant 只认一个 cornerRadius 数值，拿不到任意形状。
/// 要胶囊 / 圆形就走公开回退路径（见 `fallback`）。
struct NativeGlass: View {

    var cornerRadius: CGFloat = 24
    var variant: Int = NativeGlassPrivate.dockVariant
    /// 仅公开回退路径生效：0 = 最实，1 = 最通透。
    var transparency: Double = 0

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if #available(macOS 26.0, *), NativeGlassPrivate.isAvailable {
            ZStack {
                NativeBackdrop()
                NativeGlassPlate(cornerRadius: cornerRadius, variant: variant)
            }
        } else {
            fallback
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    /// 公开回退：macOS 26 以前，或私有 selector 被系统收回。
    @ViewBuilder
    private var fallback: some View {
        if #available(macOS 26.0, *) {
            let level = min(max(transparency, 0), 1)
            shape
                .fill(.clear)
                .glassEffect(.regular
                                .tint(.white.opacity(colorScheme == .dark ? 0.02
                                                                         : 0.08 + (1 - level) * 0.18))
                                .interactive(false),
                             in: shape)
                // 这两句缺一不可：窗口层负责让系统认为面板活跃，
                // 这两句负责让 SwiftUI 侧的材质按活跃态取色。
                .materialActiveAppearance(.active)
                .environment(\.appearsActive, true)
        } else {
            NativeGlassLegacyBlur(alpha: 0.3 + (1 - min(max(transparency, 0), 1)) * 0.7)
                .clipShape(shape)
        }
    }
}

/// macOS 26 以前的兜底：传统毛玻璃。
struct NativeGlassLegacyBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var alpha: Double = 1

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = material
        view.state = .active
        view.isEmphasized = false
        view.alphaValue = alpha
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.alphaValue = alpha
    }
}

// MARK: - AppKit 层级（非 SwiftUI）的安装器

enum NativeGlassInstaller {

    /// 往 target 视图里铺一层原生玻璃，铺在最底层并跟着 target 尺寸走。
    /// 返回玻璃视图（可用于后续调 cornerRadius），失败返回 nil。
    @discardableResult
    static func install(in target: NSView,
                        cornerRadius: CGFloat,
                        variant: Int = NativeGlassPrivate.dockVariant) -> NSView? {
        var glass: NSView?

        if #available(macOS 26.0, *), NativeGlassPrivate.isAvailable {
            let plate = NativeGlassPlateView()
            plate.contentView = NSView()
            plate.cornerRadius = cornerRadius
            plate.variant = variant
            plate.translatesAutoresizingMaskIntoConstraints = false

            let backdrop = NSVisualEffectView()
            backdrop.blendingMode = .behindWindow
            backdrop.material = .underWindowBackground
            backdrop.state = .active
            backdrop.alphaValue = 3.0 / 255.0
            backdrop.translatesAutoresizingMaskIntoConstraints = false

            target.addSubview(plate, positioned: .below, relativeTo: nil)
            target.addSubview(backdrop, positioned: .below, relativeTo: plate)
            NSLayoutConstraint.activate([
                plate.leadingAnchor.constraint(equalTo: target.leadingAnchor),
                plate.trailingAnchor.constraint(equalTo: target.trailingAnchor),
                plate.topAnchor.constraint(equalTo: target.topAnchor),
                plate.bottomAnchor.constraint(equalTo: target.bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: target.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: target.trailingAnchor),
                backdrop.topAnchor.constraint(equalTo: target.topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: target.bottomAnchor),
            ])
            glass = plate
        } else {
            let blur = NativeGlassLegacyBlur()
            if let view = blur.makeNSViewSafely() {
                view.translatesAutoresizingMaskIntoConstraints = false
                target.addSubview(view, positioned: .below, relativeTo: nil)
                NSLayoutConstraint.activate([
                    view.leadingAnchor.constraint(equalTo: target.leadingAnchor),
                    view.trailingAnchor.constraint(equalTo: target.trailingAnchor),
                    view.topAnchor.constraint(equalTo: target.topAnchor),
                    view.bottomAnchor.constraint(equalTo: target.bottomAnchor),
                ])
                glass = view
            }
        }
        return glass
    }
}

private extension NativeGlassLegacyBlur {
    func makeNSViewSafely() -> NSVisualEffectView? {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = material
        view.state = .active
        view.alphaValue = alpha
        return view
    }
}

// ─────────────────────────────────────────────────────────────
//  五、坑清单（踩过的，别重复）
// ─────────────────────────────────────────────────────────────
//  1. `.materialActiveAppearance` 是 **SwiftUI View 修饰符**，
//     NSVisualEffectView 上根本没有这个成员。按属性写会直接编译报错。
//     纯 NSVisualEffectView 那条路只需 `state = .active`，不需要它。
//
//  2. 只有 SwiftUI 侧钉 appearsActive 不够，只有窗口 override 也不够 ——
//     两层一起上才稳（少一层：点别的窗口后照样变白）。
//
//  3. 用了 variant 3 之后**不要**再叠手绘 tint / 渐变高光 / 描边：
//     variant 自带亮边，叠加 = 双层白边 + 一层白雾，比原来更假。
//
//  4. 订阅层 alpha 必须极小（3/255）。调大到能看见，它自己的材质色就会污染底，
//     整块变灰白。
//
//  5. 不要用 `alphaValue` 做「通透度」：它连模糊一起削，最后只剩一张透明色片。
//     variant 不吃 tint，真通透度需要另想（Docky 目前放弃了这个滑块）。
//
//  6. 玻璃视图挂上窗口后要主动 `_windowChangedKeyState` 刷一次（下一轮 RunLoop），
//     否则永远是第一次采样到的非活跃材质。
//
//  7. 外面别再套 `.clipShape`：会把 variant 自带的边缘亮线裁掉。
//
//  8. 私有 API 不能上架 App Store；每次系统大版本升级后回来看一眼
//     `NativeGlassPrivate.isAvailable` 是否还是 true。
//
//  9. **贴边 / 非激活面板用不了私有 variant**（2026-11-21 在 Orbit 上实测）：
//     窗口不是 key（`isKeyWindow = false`）且 `NSApp.isActive = false` 时，variant 3 会
//     渲染成一块厚白磨砂，完全没有玻璃感。此时 `_variant` 仍是 3、`_subduedState = 0`、
//     `view.effectiveAppearance` 也已是 darkAqua —— 但它就是不看这些。
//     五 selector 窗口覆写 + `_windowChangedKeyState` 也救不回来（AppKit 层的答案骗过了，
//     WindowServer 那边仍按「非活跃」给材质）。
//     → 这种场景请直接走公开路径 `.glassEffect` + `.materialActiveAppearance(.active)`
//       + `.environment(\.appearsActive, true)`，这三句能真正钉住 SwiftUI 材质的活跃态。
//     → 桌面常驻、可点击成 key 的面板（Docky 那种）依然推荐私有 variant，更接近 Dock。
//     `view.appearance = .darkAqua` 在这条路上**无效**，别浪费时间去设。
//
// 10. **玻璃的明暗跟随窗口 appearance**：`.materialActiveAppearance` 只管「活跃/非活跃」，
//     不管深浅色。要做深浅色适配，别去钉窗口 appearance，让它跟随系统；
//     玻璃会按 SwiftUI 环境里的 colorScheme 自动换材质，容器里的文字/描边也要跟着换语义色。
//
