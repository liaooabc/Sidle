import AppKit
import Combine
import SwiftUI

// MARK: - 面板模型

/// 拨盘上的一页。`appIDs == nil` 表示自动页——内容由扫描结果或使用记录决定，
/// 不需编辑；但用户可以删掉它，和别的页一样（首次安装 / 首次升级时默认放一页）。
struct OrbitPanel: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var appIDs: [String]?
    /// 文件夹页的根路径（旧版单文件夹字段）。新页不再用它，仅用于兼容旧存档。
    var folderPath: String? = nil
    /// 文件夹页收录的多个根文件夹（收纳盘）。可选字段，旧存档解码为 nil。
    var folderPaths: [String]? = nil
    /// 文件收藏页收录的文件路径。可选字段，旧存档解码为 nil。
    var filePaths: [String]? = nil

    /// 这一页实际要显示的根文件夹。优先新字段；旧存档只有 folderPath 时退回单元素。
    var effectivePaths: [String] {
        if let paths = folderPaths, !paths.isEmpty { return paths }
        if let one = folderPath { return [one] }
        return []
    }

    /// 自动页 = 内容由系统决定、不可编辑的页。文件夹页 / 文件页虽然 appIDs 也是 nil，
    /// 但它们是用户收录的内容、可改名，必须排除在外（否则设置里不让改名、逻辑全乱）。
    var automatic: Bool { appIDs == nil && !isFolder && !isFilePage }
    /// 文件夹页：收纳盘，收录若干文件夹，顶层是这些文件夹的入口。
    /// 用固定前缀 id 识别，跟自动页、自定义页区分开。
    var isFolder: Bool { id.hasPrefix(Self.folderIDPrefix) }
    static let folderIDPrefix = "orbit.panel.folder."
    /// 文件收藏页：收录若干文件，每颗药丸点一下用默认程序打开。
    var isFilePage: Bool { id.hasPrefix(Self.fileIDPrefix) }
    static let fileIDPrefix = "orbit.panel.files."
    static func files(id: String, name: String, paths: [String]) -> OrbitPanel {
        OrbitPanel(id: id, name: name, appIDs: nil, filePaths: paths)
    }
    static func folder(id: String, name: String, paths: [String]) -> OrbitPanel {
        OrbitPanel(id: id, name: name, appIDs: nil, folderPaths: paths)
    }
    /// 旧版兼容工厂：单文件夹建页。
    static func folder(id: String, name: String, path: String) -> OrbitPanel {
        folder(id: id, name: name, paths: [path])
    }
    /// 「最近使用」自动页：内容来自 RecentStore，按最近启动排序。
    /// 用固定 id 识别，老存档里没有这个字段也不需要迁移。
    var isRecent: Bool { id == Self.recentID }
    /// 「常用」自动页：内容来自 RecentStore，按启动次数排序。
    var isFrequent: Bool { id == Self.frequentID }
    var appCount: Int { appIDs?.count ?? 0 }

    static let allID = "orbit.panel.all"
    static let recentID = "orbit.panel.recent"
    static let frequentID = "orbit.panel.frequent"
    static var all: OrbitPanel { OrbitPanel(id: allID, name: L("全部"), appIDs: nil) }
    static var recent: OrbitPanel { OrbitPanel(id: recentID, name: L("最近使用"), appIDs: nil) }
    static var frequent: OrbitPanel { OrbitPanel(id: frequentID, name: L("常用"), appIDs: nil) }
}

/// 收纳盘的中转目录：拖进来的文件/文件夹真移动到这里，药丸指向新位置。
/// 不再按页分 UUID 子目录——所有内容直接放在 ~/Sidle 收藏/ 根下，
/// 从访达打开只进一层就能看到。多页同名靠 sidleImportFiles 自动加序号区分。
/// 参数保留是为了兼容调用点，语义上已忽略。
func sidleShelfDirectory(for panelID: String) -> URL {
    let dir = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Sidle 收藏", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// 整个「容器」级目录不能作为导入源：真移动会把系统或整个用户目录搬走。
/// 同时挡住源/目标互为祖先的情况（把收藏目录套进自己，移动必然半途损坏）。
private func sidleUnsafeImportSource(_ url: URL, into dir: URL) -> Bool {
    let fm = FileManager.default
    let src = url.resolvingSymlinksInPath().standardizedFileURL.path
    let dst = dir.resolvingSymlinksInPath().standardizedFileURL.path
    let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path
    // 只精确拒绝这些根容器本身，不拒绝它们的普通子目录
    // （比如 /Applications 里的某个 app 子目录仍是合法来源）。
    let roots = ["/", "/System", "/Applications", "/Library", "/Users",
                 "/Volumes", "/private", "/usr", "/bin", "/sbin", "/etc", "/var", "/opt", home]
    if roots.contains(where: { src == $0 }) { return true }
    // 源就是目标本身：把收藏目录整个搬进自己。
    if src == dst { return true }
    // 目标在源里面：把父目录搬进自己的子目录。
    if dst.hasPrefix(src + "/") { return true }
    // 源在目标里面：把中转目录里的东西再搬回中转目录，纯套娃。
    if src.hasPrefix(dst + "/") { return true }
    return false
}

/// 把文件移动/复制进目标目录，同名自动加序号，不覆盖已有文件。
/// 返回实际落地的 URL（同名加过序号后路径会变），供调用方记录新路径。
/// 拨盘和设置面板共用：拖进来的文件一律真移动，不靠路径引用。
func sidleImportFiles(_ urls: [URL], into dir: URL, move: Bool) -> [URL] {
    let fm = FileManager.default
    var landed: [URL] = []
    for url in urls {
        guard !sidleUnsafeImportSource(url, into: dir) else {
            Debug.log("import skipped unsafe source: \(url.path)")
            continue
        }
        let name = url.lastPathComponent
        var dest = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var n = 2
            while true {
                let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                let path = dir.appendingPathComponent(candidate).path
                if !fm.fileExists(atPath: path) {
                    dest = dir.appendingPathComponent(candidate)
                    break
                }
                n += 1
            }
        }
        do {
            if move {
                try fm.moveItem(at: url, to: dest)
            } else {
                try fm.copyItem(at: url, to: dest)
            }
            landed.append(dest)
        } catch {
            Debug.log("import failed \(name): \(error.localizedDescription)")
        }
    }
    return landed
}

// MARK: - 页库

/// 页面的唯一真相：设置面板改它，拨盘读它，改完立刻落盘。
///
/// 存成 JSON 而不是「每页一个 key」：页名和顺序都是用户自己排的，
/// 拆成多个 key 之后增删一页要动好几处，容易和内存里的顺序对不上。
final class PanelStore: ObservableObject {
    static let defaultsKey = "orbit.panels"
    /// 页点最多画几个；再多就换成「3/7」这种文字。8 页够用了。
    static let maxPages = 8

    @Published private(set) var panels: [OrbitPanel]

    /// 调试：ORBIT_EMPTY_APPS=1 时只在本进程内存里放一页空页，用来预览「空页提示」。
    /// save() 在演示态直接返回，绝不写盘——用户的真实页面不受影响。
    private var demoEmpty = false

    /// 只插一次「最近使用」页：老用户升级后也能直接看到这个功能，
    /// 但用户手动删掉之后不会再被塞回来。
    private static let recentSeedKey = "orbit.recentSeeded"
    /// 旧版本把这页插在第二位，升级后一次性挪到最前；之后用户自己排的序不再动。
    private static let recentFirstKey = "orbit.recentMovedToFront"
    /// 「常用」页同样只自动插一次，位置紧跟在「最近使用」后面。
    private static let frequentSeedKey = "orbit.frequentSeeded"

    init() {
        panels = Self.load()
        if ProcessInfo.processInfo.environment["ORBIT_EMPTY_APPS"] == "1" {
            demoEmpty = true
            panels = [OrbitPanel(id: "demo-empty", name: L("空页预览"), appIDs: [])]
        } else {
            let defaults = UserDefaults.standard
            // 0.7.x 以前每页把文件放在 ~/Sidle 收藏/<页ID>/ 子目录，访达里要多点一层。
            // 一次性拍平到根目录：搬文件 + 改存档路径，只做一次。
            flattenShelfIfNeeded()
            // 文件夹功能已移除：清掉旧存档里的组数据，以及页面里残留的 group token，
            // 否则它们会作为无效条目一直留在页面数据里（虽然界面上看不到）。
            defaults.removeObject(forKey: "orbit.groups")
            if panels.contains(where: { panel in
                panel.appIDs?.contains { $0.hasPrefix("group:") } ?? false
            }) {
                for i in panels.indices {
                    panels[i].appIDs?.removeAll { $0.hasPrefix("group:") }
                }
                save()
            }
            if !defaults.bool(forKey: Self.recentSeedKey) {
                defaults.set(true, forKey: Self.recentSeedKey)
                if !panels.contains(where: { $0.isRecent }), panels.count < Self.maxPages {
                    panels.insert(.recent, at: 0)
                    save()
                }
            }
            if !defaults.bool(forKey: Self.recentFirstKey) {
                defaults.set(true, forKey: Self.recentFirstKey)
                if let at = panels.firstIndex(where: { $0.isRecent }), at != 0 {
                    let moved = panels.remove(at: at)
                    panels.insert(moved, at: 0)
                    save()
                }
            }
            if !defaults.bool(forKey: Self.frequentSeedKey) {
                defaults.set(true, forKey: Self.frequentSeedKey)
                if !panels.contains(where: { $0.isFrequent }), panels.count < Self.maxPages {
                    let at = panels.firstIndex(where: { $0.isRecent }).map { $0 + 1 } ?? 0
                    panels.insert(.frequent, at: min(at, panels.count))
                    save()
                }
            }
        }
    }

    /// 一次性迁移：0.7.x 以前每页把文件放在 ~/Sidle 收藏/<页ID>/ 子目录，
    /// 访达里要点两层才能看到内容。现在统一拍平到根目录，只做一次。
    private static let shelfFlattenedKey = "orbit.shelfFlattened"
    private func flattenShelfIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.shelfFlattenedKey) else { return }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Sidle 收藏", isDirectory: true)
        var mapping: [String: String] = [:]   // 旧绝对路径 -> 新绝对路径

        if let subs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                  options: .skipsHiddenFiles) {
            for sub in subs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: sub.path, isDirectory: &isDir), isDir.boolValue else { continue }
                guard let children = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles) else { continue }
                for child in children {
                    let name = child.lastPathComponent
                    var dest = root.appendingPathComponent(name)
                    if fm.fileExists(atPath: dest.path) {
                        let base = (name as NSString).deletingPathExtension
                        let ext = (name as NSString).pathExtension
                        var n = 2
                        while true {
                            let cand = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                            let p = root.appendingPathComponent(cand)
                            if !fm.fileExists(atPath: p.path) { dest = p; break }
                            n += 1
                        }
                    }
                    if (try? fm.moveItem(at: child, to: dest)) != nil {
                        mapping[child.standardizedFileURL.path] = dest.standardizedFileURL.path
                    }
                }
                // 搬空后删掉旧的 UUID 子目录（.DS_Store 一起清）。
                if let rest = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil),
                   rest.allSatisfy({ $0.lastPathComponent.hasPrefix(".") }) {
                    for dot in rest { try? fm.removeItem(at: dot) }
                    try? fm.removeItem(at: sub)
                }
            }
        }
        guard !mapping.isEmpty else {
            defaults.set(true, forKey: Self.shelfFlattenedKey)
            return
        }

        // 所有页里指向旧路径的引用改成新路径；带子目录前缀的（文件夹内部项）也接上。
        func rewrite(_ path: String) -> String {
            let std = (path as NSString).standardizingPath
            if let hit = mapping[std] { return hit }
            for (old, new) in mapping where std.hasPrefix(old + "/") {
                return new + std.dropFirst(old.count)
            }
            return path
        }
        for i in panels.indices {
            panels[i].filePaths = panels[i].filePaths?.map(rewrite)
            panels[i].folderPaths = panels[i].folderPaths?.map(rewrite)
            panels[i].folderPath = panels[i].folderPath.map(rewrite)
        }
        save()
        defaults.set(true, forKey: Self.shelfFlattenedKey)
    }

    // MARK: 读

    var automaticIndex: Int {
        panels.firstIndex(where: { $0.automatic }) ?? 0
    }

    func panel(id: String?) -> OrbitPanel? {
        guard let id else { return nil }
        return panels.first { $0.id == id }
    }

    func contains(_ appID: String, in panelID: String) -> Bool {
        panel(id: panelID)?.appIDs?.contains(appID) ?? false
    }

    // MARK: 写

    @discardableResult
    func addPanel(named raw: String? = nil) -> String? {
        guard panels.count < Self.maxPages else { return nil }
        let name = uniqueName(raw ?? String(format: L("面板 %d"), panels.count + 1))
        let created = OrbitPanel(id: UUID().uuidString, name: name, appIDs: [])
        panels.append(created)
        save()
        return created.id
    }

    /// 从 Finder 拖一个文件夹进来：新建一页文件夹页并选中它。
    /// 同名文件夹允许重复（用户可能想用不同名字看同一目录），id 用 UUID 区分。
    @discardableResult
    func addFolderPanel(path: String, name: String? = nil) -> String? {
        guard panels.count < Self.maxPages else { return nil }
        let derived = (path as NSString).lastPathComponent
        let folderName = name ?? (derived.isEmpty ? L("文件夹") : derived)
        let paths = path.isEmpty ? [] : [path]
        let created = OrbitPanel.folder(id: OrbitPanel.folderIDPrefix + UUID().uuidString,
                                        name: uniqueName(folderName), paths: paths)
        panels.append(created)
        save()
        return created.id
    }

    /// 从 Finder 拖文件进来：建一页「文件收藏页」，文件变成药丸。
    /// 跟文件夹页一样允许重复路径（用户可能想分两页收藏），id 用 UUID 区分。
    @discardableResult
    func addFilePage(paths: [String], name: String? = nil) -> String? {
        guard panels.count < Self.maxPages else { return nil }
        let first = paths.first.map { ($0 as NSString).lastPathComponent } ?? ""
        let created = OrbitPanel.files(id: OrbitPanel.fileIDPrefix + UUID().uuidString,
                                       name: uniqueName(name ?? (first.isEmpty ? L("文件") : first)),
                                       paths: paths)
        panels.append(created)
        save()
        return created.id
    }

    /// 往一个文件收藏页里追加文件。已存在的不重复加。
    @discardableResult
    func addFiles(to panelID: String, paths: [String]) -> Bool {
        guard let at = panels.firstIndex(where: { $0.id == panelID }) else { return false }
        var list = panels[at].filePaths ?? []
        var changed = false
        for path in paths {
            let std = (path as NSString).standardizingPath
            guard !list.contains(std) else { continue }
            list.append(std)
            changed = true
        }
        guard changed else { return false }
        panels[at].filePaths = list
        save()
        return true
    }

    /// 在混合页专属目录里新建一个空文件并收录。返回实际落地的 URL。
    /// 没有扩展名时补 .txt，保证默认程序能打开；同名自动加序号，不覆盖。
    @discardableResult
    func createEmptyFile(in panelID: String, named raw: String) -> URL? {
        let dir = sidleShelfDirectory(for: panelID)
        let fm = FileManager.default
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if base.isEmpty { base = L("未命名") }
        if (base as NSString).pathExtension.isEmpty { base += ".txt" }
        var dest = dir.appendingPathComponent(base)
        var suffix = 2
        while fm.fileExists(atPath: dest.path) {
            let stem = (base as NSString).deletingPathExtension
            let ext = (base as NSString).pathExtension
            dest = dir.appendingPathComponent("\(stem) \(suffix).\(ext)")
            suffix += 1
        }
        guard fm.createFile(atPath: dest.path, contents: nil) else { return nil }
        _ = addFiles(to: panelID, paths: [dest.standardizedFileURL.path])
        return dest.standardizedFileURL
    }

    /// 从文件收藏页移除一个文件（只取消收录，不碰磁盘文件）。
    func removeFile(from panelID: String, path: String) {
        guard let at = panels.firstIndex(where: { $0.id == panelID }) else { return }
        var list = panels[at].filePaths ?? []
        list.removeAll { $0 == (path as NSString).standardizingPath }
        panels[at].filePaths = list
        save()
    }

    /// 往一个文件夹页（收纳盘）里加根文件夹。已存在的不重复加。
    @discardableResult
    func addFolder(to panelID: String, path: String) -> Bool {
        guard let at = panels.firstIndex(where: { $0.id == panelID }) else { return false }
        let std = (path as NSString).standardizingPath
        var paths = panels[at].effectivePaths
        guard !paths.contains(std) else { return false }
        paths.append(std)
        panels[at].folderPaths = paths
        panels[at].folderPath = nil      // 迁移到新字段，旧字段留着只会让 effectivePaths 混乱
        save()
        return true
    }

    /// 从收纳盘里移除一个根文件夹（只移除这一项，不碰磁盘文件）。
    func removeFolder(from panelID: String, path: String) {
        guard let at = panels.firstIndex(where: { $0.id == panelID }) else { return }
        var paths = panels[at].effectivePaths
        paths.removeAll { $0 == (path as NSString).standardizingPath }
        panels[at].folderPaths = paths
        panels[at].folderPath = nil
        save()
    }

    /// 用户删掉「最近使用」后，从设置里手动加回来。
    /// 固定 id 让 RecentStore / 拨盘的识别保持简单；同一时间只允许一页。
    @discardableResult
    func addRecentPanel() -> String? {
        guard panels.count < Self.maxPages,
              !panels.contains(where: { $0.isRecent }) else { return nil }
        panels.insert(.recent, at: 0)
        save()
        return OrbitPanel.recentID
    }

    /// 用户删掉「常用」后，从设置里手动加回来（紧跟在「最近使用」后面）。
    @discardableResult
    func addFrequentPanel() -> String? {
        guard panels.count < Self.maxPages,
              !panels.contains(where: { $0.isFrequent }) else { return nil }
        let at = panels.firstIndex(where: { $0.isRecent }).map { $0 + 1 } ?? 0
        panels.insert(.frequent, at: min(at, panels.count))
        save()
        return OrbitPanel.frequentID
    }

    func removePanel(id: String) {
        guard let index = panels.firstIndex(where: { $0.id == id }) else { return }
        // 保护页：最后一页不允许删，始终留一页兜底（里面可以没有 app）。
        guard panels.count > 1 else { return }
        panels.remove(at: index)
        save()
    }

    func rename(id: String, to raw: String) {
        guard let index = panels.firstIndex(where: { $0.id == id }),
              !panels[index].automatic else { return }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        panels[index].name = name
        save()
    }

    /// 把整页挪到第 index 位之前（0...count，count=末尾）。
    /// index 按「拖动前的顺序」解释，源页在目标之前时摘掉后目标左移一位。
    @discardableResult
    func movePanel(_ id: String, to index: Int) -> Bool {
        guard let from = panels.firstIndex(where: { $0.id == id }) else { return false }
        var at = index
        if from < index { at -= 1 }
        at = min(max(at, 0), panels.count - 1)
        guard from != at else { return false }
        let moved = panels.remove(at: from)
        panels.insert(moved, at: at)
        save()
        return true
    }

    func toggle(_ appID: String, in panelID: String) {
        guard let index = panels.firstIndex(where: { $0.id == panelID }),
              var ids = panels[index].appIDs else { return }
        if let at = ids.firstIndex(of: appID) {
            ids.remove(at: at)
        } else {
            ids.append(appID)
        }
        panels[index].appIDs = ids
        save()
    }

    /// 把 app 放到本页的「第 index 个位置之前」（0...count，count=末尾）。
    /// 同时用于两种拖放：从左边「全部应用」拖进来 = 插入；在本页列表里拖动 = 重排。
    /// index 按「拖放前的数组」解释（用户看到的那一行之前）；重排时源行会被先摘掉，
    /// 若源行在目标之前，目标要左移一位，否则会往后错一格。
    @discardableResult
    func place(_ appID: String, in panelID: String, at index: Int) -> Bool {
        guard let p = panels.firstIndex(where: { $0.id == panelID }),
              var ids = panels[p].appIDs else { return false }
        let from = ids.firstIndex(of: appID)
        ids.removeAll { $0 == appID }
        var at = index
        if let from, from < index { at -= 1 }   // 重排：源在目标之前，摘掉后目标左移
        at = min(max(at, 0), ids.count)
        ids.insert(appID, at: at)
        panels[p].appIDs = ids
        save()
        return true
    }

    /// 从本页移除 app（拖回左栏 / 点 ×）。不在页里就什么都不做。
    func remove(_ appID: String, from panelID: String) {
        guard let p = panels.firstIndex(where: { $0.id == panelID }),
              var ids = panels[p].appIDs else { return }
        guard ids.contains(appID) else { return }
        ids.removeAll { $0 == appID }
        panels[p].appIDs = ids
        save()
    }

    func clear(_ panelID: String) {
        guard let index = panels.firstIndex(where: { $0.id == panelID }),
              panels[index].appIDs != nil else { return }
        panels[index].appIDs = []
        save()
    }

    private func uniqueName(_ base: String) -> String {
        let existing = Set(panels.map { $0.name })
        guard existing.contains(base) else { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: 持久化

    private func save() {
        guard !demoEmpty else { return }
        guard let data = try? JSONEncoder().encode(panels) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    private static func load() -> [OrbitPanel] {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([OrbitPanel].self, from: data) else {
            // 首次安装：一页默认「全部」。
            return [.all]
        }
        // 保护页：老版本可能存过空数组，读回来也补一页兜底，绝不让页数为 0。
        if decoded.isEmpty { return [.all] }
        return Array(decoded.prefix(maxPages))
    }

    /// 从 UserDefaults 重新载入（导入配置后调用）。演示态不动。
    func reloadFromDefaults() {
        guard !demoEmpty else { return }
        panels = Self.load()
    }
}

// MARK: - 使用记录

/// 「最近使用」页的数据源：监听系统里的 app 激活事件，记下 id、时间、次数。
///
/// 直接听 NSWorkspace 而不是只在拨盘里点启动时记账：从 Dock / Spotlight 打开
/// 的 app 也算「最近使用」，这页才有意义。拨盘自己不是普通 app，激活不到，
/// 再按 bundle id 排掉自己，不会污染记录。
final class RecentStore: ObservableObject {
    private struct Entry: Codable {
        var id: String
        var lastUsed: Date
        var count: Int
    }

    static let defaultsKey = "orbit.recentUsage"
    /// 页上最多显示多少颗：再长就失去「最近」的意义，也让拨盘滚半天。
    static let pageLimit = 15
    /// 存档上限：常用 app 之外留些余量，旧记录自动淘汰。
    static let storeLimit = 40

    /// 已按最近使用排好序的 id（新 → 旧）。视图只读它，不直接碰 Entry。
    @Published private(set) var orderedIDs: [String] = []
    /// 「常用」页：按启动次数从多到少排，次数相同再按最近使用。
    @Published private(set) var frequentIDs: [String] = []

    private var entries: [Entry] = []
    private var observer: NSObjectProtocol?
    /// 同一颗 app 连续激活（启动时会连发两条通知）只记一次，避免次数虚高。
    private var lastRecord: (id: String, at: Date)?

    init() {
        entries = Self.load()
        publish()
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier ?? app.bundleURL?.path,
                  id != Bundle.main.bundleIdentifier
            else { return }
            self.record(id)
        }
    }

    private func record(_ id: String) {
        let now = Date()
        if let last = lastRecord, last.id == id, now.timeIntervalSince(last.at) < 1 {
            return
        }
        lastRecord = (id, now)

        if let at = entries.firstIndex(where: { $0.id == id }) {
            entries[at].lastUsed = now
            entries[at].count += 1
        } else {
            entries.append(Entry(id: id, lastUsed: now, count: 1))
        }
        entries.sort { lhs, rhs in
            if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
            return lhs.count > rhs.count
        }
        if entries.count > Self.storeLimit {
            entries.removeLast(entries.count - Self.storeLimit)
        }
        publish()
        save()
    }

    private func publish() {
        // 交给目录层先按扫描结果过滤，再截到 pageLimit。
        // 这里如果先截断，常用终端 / 系统工具会占掉名额却显示不出来。
        orderedIDs = entries.map(\.id)
        frequentIDs = entries
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.lastUsed > rhs.lastUsed
            }
            .map(\.id)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    private static func load() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data)
        else { return [] }
        return decoded.sorted { lhs, rhs in
                if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
                return lhs.count > rhs.count
            }
            .prefix(storeLimit).map { $0 }
    }

    /// 从 UserDefaults 重新载入并重算排序（导入配置后调用）。
    func reloadFromDefaults() {
        entries = Self.load()
        publish()
    }
}

// MARK: - app 目录

/// 扫描结果的缓存：页面按 bundle id 查 app，拨盘按当前页取列表。
final class AppCatalog: ObservableObject {
    @Published private(set) var all: [RingItem] = []
    private(set) var byID: [String: RingItem] = [:]

    /// 用户自定义的显示名：bundle id → 短名。只作用于拨盘药丸；
    /// 设置面板始终显示扫描出来的真名，方便认 app。
    /// 按 id 存（不按名字）：app 换版本改名也不会丢自定义名。
    private static let namesKey = "orbit.customNames"
    @Published private(set) var customNames: [String: String] = {
        UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]
    }()

    /// 拨盘上该 app 该显示的名字：有自定义短名就用它，否则用系统真名。
    func displayName(for item: RingItem) -> String {
        customNames[item.id] ?? item.name
    }

    /// 从 UserDefaults 重新载入别名（导入配置后调用）。
    func reloadCustomNames() {
        customNames = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
    }

    /// 设置/清除自定义名。空串或纯空白 = 清除（恢复系统真名）。
    /// 清掉空名而不是存空串，免得目录里堆一堆没用的键。
    func setCustomName(_ raw: String, for id: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = customNames
        if name.isEmpty { next.removeValue(forKey: id) }
        else { next[id] = name }
        customNames = next
        UserDefaults.standard.set(next, forKey: Self.namesKey)
    }

    func update(_ items: [RingItem]) {
        all = items
        var map: [String: RingItem] = [:]
        map.reserveCapacity(items.count)
        for item in items { map[item.id] = item }
        byID = map
    }

    /// 一页真正要显示的 app。自定义页按用户勾选的顺序排；
    /// 「最近使用」按启动时间、「常用」按启动次数排；
    /// 已经卸载掉的 app 直接跳过，不占位也不报错。
    /// 收纳盘顶层：显示已收录的根文件夹 + 入口药丸。
    /// `browsing` 表示当前是否正处在某个文件夹内部（顶层时才有添加入口）。
    /// `filePaths` 非 nil 时这一页是混合收纳页：`文件夹（按名字）→ 添加文件 → 文件（按名字）`。
    /// 传 nil 则是普通文件夹页，入口是「添加文件夹 / 新建文件夹」，行为照旧。
    func folderTopItems(paths: [String], browsing: Bool, filePaths: [String]? = nil) -> [RingItem] {
        let fm = FileManager.default
        var folders: [RingItem] = []
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            folders.append(RingItem(id: url.path, name: url.lastPathComponent,
                                    url: url, hue: Catalog.hue(for: url.path),
                                    icon: nil, kind: .folder))
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let files = filePaths.map { favoriteFileItems(paths: $0) } ?? []   // 已按名字排好
        guard !browsing else { return folders + files }

        // 混合页顶层：不再常驻「添加文件」入口——直接把文件拖进拨盘即可收录，
        // 拖入时盘上会临时摆一颗同款药丸当落点。文件夹页仍保留自己的两个入口。
        let entries: [RingItem]
        if filePaths != nil {
            entries = []
        } else {
            // 纯文件夹页顶层：「添加文件夹」+「新建文件夹」入口。
            entries = [
                RingItem(id: "__folder_add__", name: L("添加文件夹"),
                         url: URL(fileURLWithPath: NSHomeDirectory()),
                         hue: 0.55, icon: nil, kind: .addFolder),
                RingItem(id: "__folder_new__", name: L("新建文件夹"),
                         url: URL(fileURLWithPath: NSHomeDirectory()),
                         hue: 0.42, icon: nil, kind: .newFolder)
            ]
        }
        return folders + entries + files
    }

    /// 文件收藏页：把收录的文件路径变成药丸。文件已从磁盘上删掉的跳过，不占位。
    func favoriteFileItems(paths: [String]) -> [RingItem] {
        let fm = FileManager.default
        var items: [RingItem] = []
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
            items.append(RingItem(id: url.path, name: url.lastPathComponent,
                                  url: url, hue: Catalog.hue(for: url.path),
                                  icon: nil, kind: .file))
        }
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return items
    }

    /// 一页文件夹页在当前浏览目录下要显示的条目（直接子项：文件 + 子文件夹）。
    /// 隐藏文件跳过；每项 id 用绝对路径 —— 天然唯一，切页判断只按 id 就够。
    func folderItems(root: String, subPath: String = "") -> [RingItem] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true)
        let dir = subPath.isEmpty ? rootURL : rootURL.appendingPathComponent(subPath, isDirectory: true)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        var items: [RingItem] = []
        for name in names where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            // 不设系统图标：系统文件夹/文件图标是圆角方形，塞进圆形药丸会被裁成
            // 一块没辨识度的色块（尤其清一色蓝文件夹）。交给 RingView 按类型自绘，
            // 颜色按路径 hash 生成，天然互相区分。
            items.append(RingItem(id: url.standardizedFileURL.path,
                                  name: name,
                                  url: url.standardizedFileURL,
                                  hue: Catalog.hue(for: url.path),
                                  icon: nil,
                                  kind: isDir.boolValue ? .folder : .file))
        }
        var sorted = items.sorted { lhs, rhs in
            // 文件夹排前面，同类按名字。跟访达的默认观感一致。
            if (lhs.kind == .folder) != (rhs.kind == .folder) { return lhs.kind == .folder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        // 当前目录里也能直接新建子文件夹：给它一颗入口，url 指向「要建在哪」的目录。
        sorted.append(RingItem(id: "__folder_new__", name: L("新建文件夹"),
                               url: dir.standardizedFileURL, hue: 0.42,
                               icon: nil, kind: .newFolder))
        // 浏览子目录时最前面插「返回上级」；根目录时由 pageItemsFor 补一颗回收纳盘的。
        if !subPath.isEmpty {
            let up = RingItem(id: "__folder_go_up__", name: L("返回上级"),
                              url: rootURL, hue: 0.6, icon: nil, kind: .goUp)
            return [up] + sorted
        }
        return sorted
    }

    func items(for panel: OrbitPanel,
               recentIDs: [String] = [],
               frequentIDs: [String] = []) -> [RingItem] {
        if panel.isRecent {
            // 第一颗固定为「搜索」入口：点它进拨盘内全局搜索（所有面板的 app）。
            // 先按目录过滤掉系统工具 / 已卸载 app，再截到一页长度。
            let recents = Array(recentIDs.compactMap { byID[$0] }.prefix(RecentStore.pageLimit))
            return [RingItem.searchEntry] + recents
        }
        if panel.isFrequent {
            return Array(frequentIDs.compactMap { byID[$0] }.prefix(RecentStore.pageLimit))
        }
        guard let appIDs = panel.appIDs else { return all }
        return appIDs.compactMap { byID[$0] }
    }
}

// MARK: - 页状态

/// 拨盘当前的页 + 切页过渡量。
///
/// `shift` 是沿屏幕边方向（左/右侧面板就是竖直方向）的位移，单位 pt；
/// `opacity` 跟着位移一起淡出淡入。两者都由 RingController 的动画驱动，
/// RingView 只负责渲染。
///
/// 翻页滚动：`stripItems` 非空时药丸层改渲染这条「翻过的页依次拼接」的带子，
/// 焦点取 `stripFocus`（带子索引坐标）。焦点沿带子连续移动，药丸就沿弧滚过去，
/// 而不是瞬间换内容。动画到终点清掉带子，正式态的焦点与终点对齐，不会跳。
final class PageState: ObservableObject {
    @Published var items: [RingItem] = []
    @Published var index = 0
    @Published var total = 1
    @Published var opacity: Double = 1
    @Published var shift: CGFloat = 0
    /// 翻页过渡带子；nil = 渲染正式 items。
    @Published var stripItems: [RingItem]? = nil
    /// 过渡焦点（带子索引坐标），由 RingController 逐帧推进。
    @Published var stripFocus: CGFloat = 0
    /// 带子里「当前选中项」的索引，过渡期也保持高亮连续。
    @Published var stripSelected: Int = 0
    /// 带子里两页之间的空白区间（占位元素，不渲染）。零重叠的关键：
    /// 旧页药丸完全滚出可见窗口之后，焦点才走过这段空档，新页才从另一端进来。
    @Published var stripGapRange: ClosedRange<Int>? = nil
    /// 当前页是不是「最近使用」：空页提示要按类型换文案。
    @Published var isRecent = false
    /// 当前页是不是「常用」。
    @Published var isFrequent = false
    /// 当前页是不是文件夹页。
    @Published var isFolder = false
    /// 当前页是不是文件收藏页。
    @Published var isFilePage = false
    /// 文件夹页当前浏览的子目录名（相对根）；空串 = 根目录。
    /// 非空时在拨盘上显示一颗「返回上级」药丸。
    @Published var folderSubPath = ""
    /// 文件夹页当前是否处在「收纳盘顶层」（显示各文件夹入口），而非某个文件夹内部。
    @Published var folderAtTop = true
    /// 文件拖放悬停命中的药丸序号，高亮落点目标。
    @Published var dropTargetIndex: Int? = nil
    /// 混合页上有东西正拖进来悬停：盘上只显示「添加文件」提示卡，藏起已有药丸。
    @Published var dropHovering = false
    /// 拨盘内搜索态：显示搜索框（文字 + 光标），盘上是过滤结果。
    @Published var searchActive = false
    /// 搜索框占位提示：一次搜全部 app + 收藏文件。
    @Published var searchHint = L("搜索…")
}

// MARK: - 设置面板的临时状态

/// 设置里「面板」那一段的界面状态（当前看哪一页、搜索词）。
/// 用 ObservableObject 而不是 @State：本机 swiftc 直接编宏那套起不来。
final class PanelEditor: ObservableObject {
    @Published var selectedID: String?
    @Published var query = ""
    /// 双击 app 名字就地编辑时，正在改的 bundle id + 输入框内容。
    /// nil = 没有在改名。用 ObservableObject 而非 @State（本机 swiftc 编宏那套起不来）。
    @Published var renamingID: String?
    @Published var renamingText = ""
    /// 页签双击就地改名时，正在改的页 id + 输入框内容。与 app 改名分开。
    @Published var renamingPanelID: String?
    @Published var renamingPanelText = ""

    // 拖放态（普通 ObservableObject，不用 @State：本机裸 swiftc 编宏那套起不来）
    /// 右栏拖动时，插入指示线画在第几位之前（0...count）；nil=不画。
    @Published var dropInsertAt: Int?
    /// 正在拖的 app id —— 右栏里这行半透明，给「我要把它挪走」的反馈。
    @Published var draggingID: String?
    /// 指针是否悬在左栏（「拖到这里移除」）；左栏据此高亮。
    @Published var hoverCatalog = false

    // 页签排序拖放态
    /// 页签拖动时，插入指示线画在第几页之前（0...count）；nil=不画。
    @Published var panelDropInsertAt: Int?
    /// 正在拖的页 id —— 该页签半透明。
    @Published var draggingPanelID: String?

    /// 清掉一切拖放瞬时状态。切页 / 拖放结束都调。
    func clearDrag() {
        dropInsertAt = nil
        draggingID = nil
        hoverCatalog = false
        panelDropInsertAt = nil
        draggingPanelID = nil
    }

    func select(_ id: String) {
        selectedID = id
        query = ""
        renamingID = nil
        renamingPanelID = nil
        clearDrag()
    }
}
