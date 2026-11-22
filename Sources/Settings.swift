import AppKit
import Combine
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 偏好

enum PrefKey {
    static let anchor = "orbit.anchor"
    static let size = "orbit.size"
    static let dwell = "orbit.dwell"
    static let appearance = "orbit.appearance"
    static let soundEnabled = "orbit.soundEnabled"
    static let soundVolume = "orbit.soundVolume"
    /// 拨盘玻璃背景开关。缺省=开；只有显式关掉才写 false。
    static let dialBackdrop = "orbit.dialBackdrop"
}

/// Orbit 的外观模式：跟随系统 / 浅色 / 深色。
/// 只作用于 Orbit 自己的窗口（拨盘 + 设置面板），不改系统外观。
enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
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
    /// 滚动音效：开关 + 音量（0...1），改了立刻传给拨盘并落盘。
    @Published var soundEnabled: Bool = true { didSet { push() } }
    @Published var soundVolume: Float = 0.5 { didSet { push() } }
    /// 拨盘玻璃背景：直接读写 controller 的 DialAppearance（它自己落盘），
    /// 拨盘视图观察同一个对象，改了即时生效。
    @Published var dialBackdrop: Bool = true {
        didSet {
            guard ready else { return }
            controller?.dialAppearance.backdrop = dialBackdrop
        }
    }

    private weak var controller: RingController?
    private var ready = false

    func bind(_ controller: RingController) {
        self.controller = controller
        ready = false
        anchor = controller.anchor
        sizeName = controller.metrics.presetName
        dwell = controller.dwell
        appCount = controller.appCount
        // 音效偏好：controller 已在 App.restorePreferences 里读过，这里取真值回填。
        soundEnabled = controller.soundEnabled
        soundVolume = controller.soundVolume
        // 玻璃背景：DialAppearance 自己从 UserDefaults 读过，这里取真值回填。
        dialBackdrop = controller.dialAppearance.backdrop
        // 外观在 bind 时应用一次（无动画、无需等设置面板打开）。
        let raw = UserDefaults.standard.string(forKey: PrefKey.appearance) ?? ""
        appearance = AppearanceMode(rawValue: raw) ?? .system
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
                         soundEnabled: soundEnabled, soundVolume: soundVolume)
        let defaults = UserDefaults.standard
        defaults.set(anchor.rawValue, forKey: PrefKey.anchor)
        defaults.set(sizeName, forKey: PrefKey.size)
        defaults.set(dwell, forKey: PrefKey.dwell)
        defaults.set(soundEnabled, forKey: PrefKey.soundEnabled)
        defaults.set(soundVolume, forKey: PrefKey.soundVolume)
    }
}

// MARK: - 分区导航

enum SettingsSection: String, CaseIterable, Hashable {
    case general, panels, about

    var title: String {
        switch self {
        case .general: return "通用"
        case .panels: return "面板"
        case .about: return "关于"
        }
    }

    var subtitle: String? {
        switch self {
        case .general: return "吸附位置、尺寸与触发方式"
        case .panels: return "触控板左右横扫，或按住 Option 滚轮，切换拨盘的页"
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
    var onRescan: () -> Void
    var onPagesChanged: () -> Void

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// 页签固定宽度：拖动时用「落在该页左半 / 右半」判断插到它前面还是后面，
    /// 宽度固定才能把落点换算成准确的位置。
    private let panelTabWidth: CGFloat = 96

    /// 本机裸 swiftc 下 @Environment 可用（NativeGlass / RingView 已在用），只有 @State 不行。
    @Environment(\.colorScheme) private var colorScheme

    /// 胶囊选中态：深色下白底黑字，浅色下黑底白字，跟 Qark 一致。
    private var pillSelectedBG: Color { colorScheme == .dark ? .white : .black }
    private var pillSelectedFG: Color { colorScheme == .dark ? .black : .white }

    var body: some View {
        VStack(spacing: 0) {
            // 顶栏：交通灯留白 + 居中胶囊分段 + 右侧预览入口
            ZStack {
                topPills
                HStack {
                    Spacer()
                    Button { onPreview() } label: {
                        Text("预览拨盘")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 30)   // 给浮在透明标题栏上的交通灯让位
            .padding(.bottom, 2)

            // 大标题 + 副标题
            VStack(spacing: 3) {
                Text(nav.section.title)
                    .font(.system(size: 26, weight: .bold))
                if let sub = nav.section.subtitle {
                    Text(sub)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 8)

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 系统材质铺底：深色下近黑、浅色下浅灰，跟随系统的浅/深/自动。
        // 用厚材质：有玻璃质感但不至于把窗后内容透得太乱（Qark 本体也是实底）。
        .background {
            RoundedRectangle(cornerRadius: 0, style: .continuous)
                .fill(.ultraThickMaterial)
                .ignoresSafeArea()
        }
    }

    /// 顶部居中胶囊分段导航，替代原来的左侧边栏。
    private var topPills: some View {
        HStack(spacing: 2) {
            ForEach(SettingsSection.allCases, id: \.self) { section in
                let on = nav.section == section
                Button { nav.section = section } label: {
                    Text(section.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(on ? pillSelectedFG : Color.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(on ? pillSelectedBG : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }

    @ViewBuilder
    private var detail: some View {
        switch nav.section {
        case .general: generalPage
        case .panels: panelsPage
        case .about: aboutPage
        }
    }

    // MARK: 通用

    private var generalPage: some View {
        Form {
            Section {
                Picker("外观", selection: $store.appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("整盘磨砂背景", isOn: $store.dialBackdrop)
            } header: {
                Text("外观")
            } footer: {
                Text("关掉后去掉整盘那圈磨砂，背景变透明；每个 app 图标自己的玻璃底始终保留。只作用于 Sidle，不改变系统外观。")
            }

            Section {
                Toggle("开机启动", isOn: $store.launchAtLogin)
            } header: {
                Text("启动")
            } footer: {
                Text("登录 Mac 时自动运行 Sidle。状态与系统设置 > 通用 > 登录项同步。")
            }

            Section {
                Toggle("滚动音效", isOn: $store.soundEnabled)
                HStack {
                    Text("音量").foregroundStyle(.secondary)
                    Slider(value: $store.soundVolume, in: 0...1, step: 0.05)
                        .disabled(!store.soundEnabled)
                    Text("\(Int(store.soundVolume * 100))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            } header: {
                Text("音效")
            } footer: {
                Text("竖向滚动经过每一颗 app 时播放提示音。")
            }

            Section {
                AnchorPicker(selection: $store.anchor)
                    .frame(height: 150)
            } header: {
                Text("吸附位置")
            } footer: {
                Text("鼠标甩到屏幕边缘，停一下就会展开。")
            }

            Section {
                Picker("尺寸", selection: $store.sizeName) {
                    Text("小").tag("small")
                    Text("中").tag("medium")
                    Text("大").tag("large")
                }
                .pickerStyle(.segmented)

                Slider(value: $store.dwell, in: 0...0.4, step: 0.02) {
                    Text("触发停留")
                }
                HStack {
                    Text("立即").foregroundStyle(.tertiary)
                    Spacer()
                    Text(String(format: "%.2f 秒", store.dwell))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Text("慢").foregroundStyle(.tertiary)
                }
                .font(.caption)
            } header: {
                Text("尺寸与触发")
            } footer: {
                Text("指针在边缘停这么久之后展开，太短容易误触。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("通用")
    }

    // MARK: 面板

    private var currentPanel: OrbitPanel? {
        panels.panel(id: editor.selectedID) ?? panels.panels.first
    }

    private var filteredApps: [RingItem] {
        let query = editor.query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return catalog.all }
        // 按拨盘显示名搜：改名后在设置里搜短名也能搜到，跟看到的名字一致。
        return catalog.all.filter { catalog.displayName(for: $0).localizedCaseInsensitiveContains(query) }
    }

    private var panelsPage: some View {
        Form {
            Section {
                // 自定义页签：单击切页、双击就地改名、按住拖动排序。
                // 段内选中态自己画，跟随强调色；自动页不能改名，但可以一起排序。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(panels.panels.enumerated()), id: \.element.id) { idx, panel in
                            let isCurrent = panel.id == editor.selectedID
                            ZStack {
                                if editor.renamingPanelID == panel.id {
                                    TextField("页名", text: $editor.renamingPanelText, onCommit: {
                                        commitPanelRename(panel)
                                    })
                                    .textFieldStyle(.roundedBorder)
                                    .frame(height: 22)
                                } else {
                                    Text(panel.name)
                                        .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                                        .lineLimit(1)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            let id = panel.id
                                            // 单击延迟一点，给双击留判定窗口；双击进了编辑就不切页。
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                                guard editor.renamingPanelID != id else { return }
                                                editor.select(id)
                                                onPagesChanged()
                                            }
                                        }
                                        .onTapGesture(count: 2) {
                                            guard !panel.automatic else { return }  // 自动页名不可改
                                            editor.renamingPanelID = panel.id
                                            editor.renamingPanelText = panel.name
                                        }
                                }
                            }
                            .frame(width: panelTabWidth, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.18)
                                                    : Color.primary.opacity(0.06))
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
                            Text("末尾").font(.caption2).foregroundStyle(.tertiary)
                                .frame(width: 36)
                        }
                        .onDrop(of: [.text],
                                delegate: panelTabDrop(row: panels.panels.count, atEnd: true))
                    }
                }
                .disabled(panels.panels.isEmpty)

                HStack {
                    Text("共 \(panels.panels.count) 页")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !panels.panels.contains(where: { $0.isRecent }) {
                        Button {
                            if let id = panels.addRecentPanel() {
                                editor.select(id)
                                onPagesChanged()
                            }
                        } label: {
                            Label("最近使用页", systemImage: "clock.arrow.circlepath")
                        }
                        .disabled(panels.panels.count >= PanelStore.maxPages)
                    }
                    Button {
                        if let id = panels.addPanel() {
                            editor.select(id)
                            onPagesChanged()
                        }
                    } label: {
                        Label("新建页", systemImage: "plus")
                    }
                    .disabled(panels.panels.count >= PanelStore.maxPages)
                }

                if let panel = currentPanel {
                    HStack {
                        if !panel.automatic {
                            Button("清空") {
                                panels.clear(panel.id)
                                onPagesChanged()
                            }
                        }
                        Button("删除", role: .destructive) {
                            panels.removePanel(id: panel.id)
                            editor.select(panels.panels.first?.id ?? "")
                            onPagesChanged()
                        }
                        // 保护页：始终保底一页，最后一页删不掉。
                        .disabled(panels.panels.count <= 1)
                    }
                }
            } header: {
                Text("页面")
            } footer: {
                Text("至少保留一页，最后一页不能删除；页里可以一个 app 都没有。页签双击改名、按住拖动可排序。左右横扫屏幕边缘可切页。")
            }

            Section {
                if let panel = currentPanel {
                    let editable = !panel.automatic
                    let pageApps = catalog.items(for: panel, recentIDs: recents.orderedIDs)
                    HStack(spacing: 0) {
                        // 左栏：全部应用（可搜索、可拖出；拖回到这里 = 从本页移除）
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("搜索应用", text: $editor.query)
                                .textFieldStyle(.roundedBorder)
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(filteredApps) { app in
                                    appListRow(app,
                                               marked: panels.contains(app.id, in: panel.id))
                                        .frame(height: 30)
                                        .onDrag {
                                            if editable { editor.draggingID = app.id }
                                            return NSItemProvider(object: app.id as NSString)
                                        }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onDrop(of: [.text], delegate: catalogDrop(panel: panel, enabled: editable))
                    .background(editor.hoverCatalog && editable
                                ? Color.accentColor.opacity(0.08) : Color.clear)
                    .cornerRadius(6)

                        Divider().frame(height: 300)

                        // 右栏：本页应用（拖进来、拖动排序、× 或拖回左边移除）
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(editable ? "本页应用"
                                              : (panel.isRecent ? "本页应用 · 最近使用" : "本页应用 · 自动收录"))
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(pageApps.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    if panel.isRecent, pageApps.isEmpty {
                                        Text("还没有使用记录。用拨盘（或任意方式）启动应用后，这里会按最近顺序自动收录。")
                                            .font(.caption2).foregroundStyle(.tertiary)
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
                                                       trailing: editable ? "xmark.circle" : nil) {
                                                panels.remove(app.id, from: panel.id)
                                                onPagesChanged()
                                            }
                                            .frame(height: 30)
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
                                            Text("拖到这里加到末尾")
                                                .font(.caption2).foregroundStyle(.tertiary)
                                                .frame(maxWidth: .infinity, minHeight: 22)
                                        }
                                    }
                                    .onDrop(of: [.text],
                                            delegate: rowDrop(row: pageApps.count, panel: panel,
                                                              enabled: editable, atEnd: true))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: 300)
                    if !editable {
                        Text(panel.isRecent
                             ? "这一页自动收录最近使用的应用，按启动时间排序，不能编辑。想固定顺序就用自定义页。"
                             : "这一页自动收录全部应用，不能编辑。想自己排就新建一个页面。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("还没有面板。点「新建页」开始搭一页。")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("应用")
            } footer: {
                Text("左边是全部应用，右边是当前页面。把 app 从左边拖进右边添加，在右边拖动可排序；拖回左边或点 × 移除。双击名字可改名。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("面板")
    }

    @ViewBuilder
    private func appIcon(_ app: RingItem) -> some View {
        if let icon = app.icon {
            Image(nsImage: icon)
                .resizable().interpolation(.high)
                .frame(width: 18, height: 18)
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(app.color)
                .frame(width: 18, height: 18)
        }
    }

    /// 双栏共用的一行：图标 + 显示名（双击改名）+ 可选尾标（左栏的「已加入」勾 /
    /// 右栏的 × 移除）。单击不再有动作——添加/移除全走拖放，避免和双击改名抢手势。
    @ViewBuilder
    private func appListRow(_ app: RingItem, marked: Bool,
                            trailing: String? = nil,
                            onTrailing: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            appIcon(app)
            if editor.renamingID == app.id {
                TextField("显示名", text: $editor.renamingText, onCommit: {
                    commitRename(app)
                })
                .textFieldStyle(.roundedBorder)
                .frame(height: 22)
            } else {
                Text(catalog.displayName(for: app))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        editor.renamingID = app.id
                        editor.renamingText = catalog.customNames[app.id] ?? app.name
                    }
            }
            Spacer(minLength: 4)
            if marked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(Color.accentColor)
            }
            if let trailing, let onTrailing {
                Button(action: onTrailing) {
                    Image(systemName: trailing)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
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
        Form {
            Section {
                HStack(spacing: 11) {
                    appBadge(size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sidle").font(.headline)
                        Text("贴边拨盘启动器").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("v\(version)").foregroundStyle(.tertiary)
                }
                LabeledContent("已收录应用", value: "\(store.appCount)")
            } header: {
                Text("Sidle")
            }

            Section {
                Button("预览一次") { onPreview() }
                Button("重新扫描应用") { onRescan() }
            } header: {
                Text("操作")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("关于")
    }

    private func appBadge(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.47, blue: 0.98),
                                              Color(red: 0.36, green: 0.22, blue: 0.86)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "circle.hexagongrid")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
        }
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
                Text("屏 幕")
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
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(active
                      ? AnyShapeStyle(LinearGradient(colors: [Color.accentColor,
                                                              Color.accentColor.opacity(0.72)],
                                                     startPoint: .top, endPoint: .bottom))
                      : AnyShapeStyle(Color.primary.opacity(0.16)))
                .frame(width: active ? 9 : 5, height: active ? 52 : 24)
                .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous)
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
final class SettingsWindowController {
    private let store: SettingsStore
    private let controller: RingController
    private let editor = PanelEditor()
    private let nav = SettingsNav()
    private var window: NSWindow?
    private var keyMonitor: Any?

    init(store: SettingsStore, controller: RingController) {
        self.store = store
        self.controller = controller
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
                                onRescan: { [weak self] in
                                    self?.controller.reloadApps(force: true)
                                    self?.store.refreshCount()
                                },
                                onPagesChanged: { [weak self] in
                                    self?.controller.refreshPage()
                                })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Sidle 设置"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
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
        window.setContentSize(NSSize(width: 720, height: 560))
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
    }
}
