import Foundation

/// 一次性迁移：Sidle → Slide。
///
/// bundle id 从 com.hushixiong.Orbit 换成 com.hushixiong.Slide 后，UserDefaults.standard
/// 指向新 plist，旧偏好全部读不到；收藏目录从 ~/Sidle 收藏 换成 ~/Slide 收藏，
/// 页面存档里的绝对路径也要跟着换。这些都在 AppDelegate 创建之前做完，
/// 后面所有 store 初始化时读到的就已是迁移后的数据。
///
/// 全部幂等：用标记位判定，只跑一次；旧目录只搬不删（留底），失败不阻断启动。
enum Migration {

    /// 一次性标记：写在新 bundle id 的 standard 里。
    static let doneKey = "orbit.slideMigrationDone"
    /// 旧 bundle id：用它建 UserDefaults suite 读旧偏好。
    static let legacyBundleID = "com.hushixiong.Orbit"
    /// 新旧收藏目录名。
    static let legacyShelfName = "Sidle 收藏"
    static let shelfName = "Slide 收藏"

    /// 入口：在 OrbitApp.main() 里创建 AppDelegate 之前调用。
    /// 顺序有讲究——先搬目录（要改旧存档里的路径），再拷偏好（把改好的存档带过去）。
    static func runIfNeeded() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: doneKey) else { return }
        guard let legacy = UserDefaults(suiteName: legacyBundleID) else {
            // 拿不到旧 suite（首次安装）也要打标记，否则每次启动都重试。
            current.set(true, forKey: doneKey)
            return
        }

        migrateShelf(in: legacy)
        copyPreferences(from: legacy, to: current)
        current.set(true, forKey: doneKey)
    }

    /// 偏好迁移：把旧 suite 里所有 orbit.* key 原样搬到新 standard。
    /// 只搬新库里没有的 key——万一用户已经在新版设过值，不覆盖。
    static func copyPreferences(from legacy: UserDefaults, to current: UserDefaults) {
        for (key, value) in legacy.dictionaryRepresentation() where key.hasPrefix("orbit.") {
            if current.object(forKey: key) == nil {
                current.set(value, forKey: key)
            }
        }
    }

    /// 收藏目录迁移：
    ///   1) ~/Sidle 收藏 整体搬到 ~/Slide 收藏（用 move，保留原目录名记录在内层无影响）
    ///   2) 把 panels / recents 存档 JSON 里所有旧路径前缀换成新的
    /// 只做一次。旧目录用 copy 而非 move：真文件留底，万一出问题还能找回来。
    static func migrateShelf(in legacy: UserDefaults) {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let oldDir = home.appendingPathComponent(legacyShelfName, isDirectory: true)
        let newDir = home.appendingPathComponent(shelfName, isDirectory: true)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: oldDir.path, isDirectory: &isDir), isDir.boolValue,
              !fm.fileExists(atPath: newDir.path) else { return }

        // 先复制到新目录（旧目录留底不删），再改存档路径。
        guard (try? fm.copyItem(at: oldDir, to: newDir)) != nil else { return }

        let oldPrefix = legacyShelfName
        let newPrefix = shelfName
        for key in ["orbit.panels", "orbit.recentUsage"] {
            guard let data = legacy.data(forKey: key),
                  let text = String(data: data, encoding: .utf8),
                  text.contains(oldPrefix) else { continue }
            let replaced = text.replacingOccurrences(of: oldPrefix, with: newPrefix)
            legacy.set(replaced.data(using: .utf8), forKey: key)
        }

        // 改名表的 key 是药丸 id；文件 / 文件夹药丸的 id 就是绝对路径，
        // 里面带着旧目录名。不跟着换，这些药丸改过的名字到新目录下就对不上了。
        if let names = legacy.dictionary(forKey: "orbit.customNames") as? [String: String] {
            legacy.set(rewriteCustomNameKeys(names), forKey: "orbit.customNames")
        }
    }

    /// 纯函数：把改名表里含旧目录名的 key 换成新目录名，其余原样保留。
    static func rewriteCustomNameKeys(_ names: [String: String]) -> [String: String] {
        var next: [String: String] = [:]
        for (key, value) in names {
            next[rewriteShelfPath(key)] = value
        }
        return next
    }

    /// 纯函数：把存档 JSON 文本里的旧目录名换成新目录名。供测试，逻辑与 migrateShelf 一致。
    static func rewriteShelfPath(_ json: String) -> String {
        json.replacingOccurrences(of: legacyShelfName, with: shelfName)
    }
}
