import AppKit
import Foundation
import QuickLook

// MARK: - 预览状态

/// 按住空格预览的瞬时状态。只存「当前预览哪一项 + 生成好的缩略图 / 元信息」，
/// 不持有键盘监听（那是控制器的活），也不碰滚动 / 翻页。
/// 用 ObservableObject 是为了让 RingView 的预览分支在按下 / 松开时各重建一次；
/// 预览态之外这个对象没有任何订阅者，不进滚动每帧的更新路径。
final class FilePreviewState: ObservableObject {
    /// nil = 不在预览。非 nil 时 RingView body 挂预览分支。
    @Published var item: RingItem? = nil
    @Published var thumbnail: NSImage? = nil
    @Published var detail: String = ""

    var isShowing: Bool { item != nil }

    /// 按下空格：同步生成缩略图和元信息。图片走 NSImage 直读、文档走 QuickLook，
    /// 都失败就退回文件图标——绝不因为拿不到缩略图就不弹预览。
    func show(_ item: RingItem) {
        self.item = item
        let url = item.url.standardizedFileURL
        self.thumbnail = FilePreview.thumbnail(for: url, kind: item.kind, fallback: item.icon)
        self.detail = FilePreview.detail(for: url, kind: item.kind)
    }

    func hide() {
        item = nil
        thumbnail = nil
        detail = ""
    }
}

// MARK: - 纯函数（可测）

/// 按住空格预览的取色 / 取图 / 元信息。全部无副作用，便于单测。
enum FilePreview {
    /// 空格键的虚拟键码（ANSI 键盘 kVK_Space，所有布局通用）。
    static let spaceKeyCode: Int64 = 49

    /// 判断一条按键事件是否是我们关心的「无修饰键空格」。
    /// 修饰键必须全清：⌥空格 / ⌃空格是呼出拨盘的热键，不能被当成预览。
    /// - Parameters:
    ///   - keyCode: CGEvent 的 keyboardEventKeycode
    ///   - modifiers: 事件里的修饰键标志
    ///   - isRepeat: 长按产生的自动重复；只认第一次按下
    static func isPreviewKey(keyCode: Int64, modifiers: UInt64, isRepeat: Bool) -> Bool {
        guard keyCode == spaceKeyCode, !isRepeat else { return false }
        let blocked = UInt64(NSEvent.ModifierFlags.command.rawValue
            | NSEvent.ModifierFlags.option.rawValue
            | NSEvent.ModifierFlags.control.rawValue
            | NSEvent.ModifierFlags.shift.rawValue
            | NSEvent.ModifierFlags.capsLock.rawValue
            | NSEvent.ModifierFlags.function.rawValue)
        return modifiers & blocked == 0
    }

    /// 哪些项可以预览：真实存在的文件 / 文件夹。虚拟入口（搜索、添加文件、
    /// 返回上级、app）和已经不存在的路径都不弹。
    static func isPreviewable(_ item: RingItem) -> Bool {
        guard item.kind == .file || item.kind == .folder else { return false }
        return FileManager.default.fileExists(atPath: item.url.standardizedFileURL.path)
    }

    /// 缩略图。图片 / 矢量用 NSImage 直读（QuickLook 对 PNG 常返回 nil），
    /// 其它类型走 QuickLook 首页缩略图，最后退回调用方给的文件图标。
    static func thumbnail(for url: URL, kind: RingItem.Kind, fallback: NSImage?) -> NSImage? {
        let path = url.standardizedFileURL.path
        if kind == .file, let direct = NSImage(contentsOfFile: path), direct.size.width > 0 {
            return direct
        }
        let opts = [kQLThumbnailOptionIconModeKey: false] as CFDictionary
        if let cg = QLThumbnailImageCreate(kCFAllocatorDefault, url as CFURL,
                                           CGSize(width: 240, height: 180), opts) {
            return NSImage(cgImage: cg.takeRetainedValue(), size: NSSize(width: 240, height: 180))
        }
        return fallback ?? NSWorkspace.shared.icon(forFile: path)
    }

    /// 卡片第二行：文件给「大小 · 修改日期」，文件夹给「N 个项目 / N 个文件夹 · N 个文件」。
    static func detail(for url: URL, kind: RingItem.Kind) -> String {
        let path = url.standardizedFileURL.path
        let fm = FileManager.default
        if kind == .folder {
            let (folders, files) = countEntries(at: path)
            if folders > 0 && files > 0 {
                return String(format: L("%d 个文件夹 · %d 个文件"), folders, files)
            }
            return String(format: L("%d 个项目"), folders + files)
        }
        guard let attrs = try? fm.attributesOfItem(atPath: path) else { return "" }
        let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        var parts: [String] = [formatBytes(bytes)]
        if let date = attrs[.modificationDate] as? Date {
            parts.append(formatDate(date))
        }
        return parts.joined(separator: " · ")
    }

    /// 目录统计：返回 (文件夹数, 文件数)。读不到就都是 0，不让预览卡显示假数据。
    static func countEntries(at path: String) -> (folders: Int, files: Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return (0, 0)
        }
        var folders = 0
        var files = 0
        let fm = FileManager.default
        for name in names where !name.hasPrefix(".") {
            let child = (path as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: child, isDirectory: &isDir) {
                if isDir.boolValue { folders += 1 } else { files += 1 }
            }
        }
        return (folders, files)
    }

    /// 字节数格式化：1024 进制、最多一位小数，0 字节显示「0 B」。
    static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var i = 0
        while value >= 1024 && i < units.count - 1 {
            value /= 1024
            i += 1
        }
        if i == 0 { return "\(bytes) B" }
        return String(format: "%.1f %@", value, units[i])
    }

    /// 修改日期：当年不显示年份（跟 Finder 列表一致），跨年补上。
    static func formatDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt.string(from: date)
    }

    /// 长路径压成「…/末级/文件名」，卡片只有 240pt，放不下全路径。
    static func shortPath(_ path: String, limit: Int = 46) -> String {
        if path.count <= limit { return path }
        return "…" + String(path.suffix(limit - 1))
    }
}
