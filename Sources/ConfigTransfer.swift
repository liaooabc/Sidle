import AppKit
import Foundation
import UniformTypeIdentifiers

extension Notification.Name {
    /// 配置导入完成后发出，设置面板据此把各项开关重新读回显示值。
    static let sidleConfigImported = Notification.Name("sidle.configImported")
}

/// 配置导出 / 导入：把 Sidle 的全部用户状态打成一个 JSON 文件，
/// 解决卸载重装丢页面收藏的问题（磁盘上的 `~/Sidle 收藏/` 文件本身不打包，
/// 重装后还在原处，导入配置即可重新对上）。
///
/// 用 base64 存三个 blob（面板 / 使用记录 / 别名），直接复用各 store 的
/// Codable 结果，导入时原样写回 UserDefaults，零精度损失、零模型改动。
enum ConfigTransfer {

    static let fileExtension = "sidleconfig"

    private struct Payload: Codable {
        var format: String
        var version: Int
        var exportedAt: Date
        var prefs: [String: String]
        var panelsBlob: String?
        var recentsBlob: String?
        var namesBlob: String?
        /// 页面自定义配色（页序号 -> hex）。可选字段：老配置文件没有它，
        /// 解码成 nil，导入时按「不覆盖」处理，不会把用户现有配色清掉。
        var pageColorsBlob: String?
    }

    /// 参与导出的偏好：只有字符串型。布尔 / 数值存成字符串，导入时按各 PrefKey 的类型还原。
    private static let prefKeys = [
        PrefKey.anchor, PrefKey.size, PrefKey.dwell, PrefKey.appearance,
        PrefKey.soundEnabled, PrefKey.soundVolume, PrefKey.soundName,
        PrefKey.dialBackdrop, PrefKey.dialTickGlass, PrefKey.hotKey,
        PrefKey.persistent, PrefKey.themeColor, PrefKey.motionStyle, PrefKey.dialTheme,
        PrefKey.tickStyle,
    ]

    /// 导出：弹保存面板写 JSON。返回是否真的写了文件（用户取消返回 false）。
    @discardableResult
    static func export(from controller: RingController) -> Bool {
        let defaults = UserDefaults.standard
        var prefs: [String: String] = [:]
        for key in prefKeys {
            if let value = defaults.string(forKey: key) {
                prefs[key] = value
            } else if let object = defaults.object(forKey: key) {
                // Bool / Float / Double 存成描述文本，导入时按 key 还原类型。
                prefs[key] = "\(object)"
            }
        }
        let payload = Payload(
            format: "SlideConfig",
            version: 1,
            exportedAt: Date(),
            prefs: prefs,
            panelsBlob: defaults.data(forKey: PanelStore.defaultsKey)?.base64EncodedString(),
            recentsBlob: defaults.data(forKey: RecentStore.defaultsKey)?.base64EncodedString(),
            namesBlob: (defaults.dictionary(forKey: "orbit.customNames") as? [String: String])
                .flatMap { try? JSONEncoder().encode($0) }?.base64EncodedString(),
            pageColorsBlob: (defaults.dictionary(forKey: PagePalette.overrideKey) as? [String: String])
                .flatMap { try? JSONEncoder().encode($0) }?.base64EncodedString()
        )
        guard let data = try? JSONEncoder().encode(payload) else { return false }

        let panel = NSSavePanel()
        panel.title = L("导出 Slide 配置")
        panel.nameFieldStringValue = String(format: L("Slide 配置备份.%@"), fileExtension)
        panel.allowedContentTypes = [UTType(filenameExtension: fileExtension) ?? .json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            showAlert(title: L("导出失败"), message: "\(error.localizedDescription)")
            return false
        }
    }

    /// 导入：弹打开面板读 JSON，校验后写回并让所有 store 从内存刷新。
    @discardableResult
    static func importConfig(into controller: RingController) -> Bool {
        let panel = NSOpenPanel()
        panel.title = L("导入 Slide 配置")
        panel.allowedContentTypes = [UTType(filenameExtension: fileExtension) ?? .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              (payload.format == "SlideConfig" || payload.format == "SidleConfig"),
              payload.version == 1 else {
            showAlert(title: L("导入失败"), message: L("这个文件不是有效的 Slide 配置备份。"))
            return false
        }

        apply(payload, to: controller)
        showAlert(title: L("导入成功"), message: L("页面收藏、使用记录和偏好已恢复。"))
        return true
    }

    /// 偏好文本 → Bool。导出时 Bool 存成 "true"/"1"/"yes" 三种文本，
    /// 导入统一还原；大小写不敏感。抽出来供 Tier 3 纯函数测试覆盖。
    static func restoredBool(_ text: String) -> Bool {
        ["true", "1", "yes"].contains(text.lowercased())
    }

    /// 偏好文本 → Double。数值型（dwell / soundVolume）非法文本回 0。
    static func restoredDouble(_ text: String) -> Double {
        Double(text) ?? 0
    }

    /// 把解析好的配置写回 UserDefaults + 刷新内存。抽出以便测试 / 复用。
    private static func apply(_ payload: Payload, to controller: RingController) {
        let defaults = UserDefaults.standard
        // 偏好：按各 key 的原始类型写回，不能一律存字符串（否则 bool(forKey:) 读不到）。
        for (key, text) in payload.prefs {
            switch key {
            case PrefKey.soundEnabled, PrefKey.dialBackdrop, PrefKey.dialTickGlass,
                 PrefKey.persistent, PrefKey.themeColor:
                defaults.set(Self.restoredBool(text), forKey: key)
            case PrefKey.dwell, PrefKey.soundVolume:
                defaults.set(Self.restoredDouble(text), forKey: key)
            default:
                defaults.set(text, forKey: key)
            }
        }
        if let blob = payload.panelsBlob, let data = Data(base64Encoded: blob) {
            defaults.set(data, forKey: PanelStore.defaultsKey)
        }
        if let blob = payload.recentsBlob, let data = Data(base64Encoded: blob) {
            defaults.set(data, forKey: RecentStore.defaultsKey)
        }
        if let blob = payload.namesBlob, let data = Data(base64Encoded: blob),
           let names = try? JSONDecoder().decode([String: String].self, from: data) {
            defaults.set(names, forKey: "orbit.customNames")
        }

        // 页面自定义配色：老配置没有这个字段（nil），保持用户现有配色不动。
        if let blob = payload.pageColorsBlob, let data = Data(base64Encoded: blob),
           let colors = try? JSONDecoder().decode([String: String].self, from: data) {
            if colors.isEmpty {
                defaults.removeObject(forKey: PagePalette.overrideKey)
            } else {
                defaults.set(colors, forKey: PagePalette.overrideKey)
            }
            // 颜色表刚被整体替换，内存缓存必须失效，否则拨盘还显示旧色。
            PagePalette.invalidateCustom()
            controller.dialAppearance.pageColorRevision += 1
        }

        // 让内存里三个 store 重新读盘；外观立刻生效。
        controller.panels.reloadFromDefaults()
        controller.recents.reloadFromDefaults()
        controller.catalog.reloadCustomNames()
        controller.dialAppearance.reloadFromDefaults()

        // 偏好回到 controller：直接在内存里设，免得等下次启动。
        let anchorRaw = defaults.string(forKey: PrefKey.anchor) ?? ""
        if let anchor = Anchor(rawValue: anchorRaw), Anchor.sideAnchors.contains(anchor) {
            controller.anchor = anchor
        }
        controller.metrics = RingMetrics.preset(defaults.string(forKey: PrefKey.size) ?? "medium")
        let dwell = defaults.double(forKey: PrefKey.dwell)
        controller.dwell = dwell > 0 ? dwell : 0.14
        if defaults.object(forKey: PrefKey.soundEnabled) != nil {
            controller.soundEnabled = defaults.bool(forKey: PrefKey.soundEnabled)
        }
        let vol = defaults.float(forKey: PrefKey.soundVolume)
        controller.soundVolume = vol > 0 ? vol : 0.5
        controller.soundName = ScrollSound.named(defaults.string(forKey: PrefKey.soundName) ?? "").rawValue
        if defaults.object(forKey: PrefKey.persistent) != nil {
            controller.persistent = defaults.bool(forKey: PrefKey.persistent)
        }
        if let mode = AppearanceMode(rawValue: defaults.string(forKey: PrefKey.appearance) ?? "") {
            applyAppearance(mode)
        }
        // 热键：导入后按新值重新注册（没存过就回默认 ⌥空格）。
        let hot = HotKeyPreset(rawValue: defaults.string(forKey: PrefKey.hotKey) ?? "") ?? .optionSpace
        HotKeyManager.shared.configure(hot)

        // 通知设置面板重新读显示值；重排当前页避免旧数据残留。
        NotificationCenter.default.post(name: .sidleConfigImported, object: nil)
        controller.refreshPage()
    }

    private static func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
