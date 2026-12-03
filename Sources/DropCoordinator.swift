import AppKit
import SwiftUI

/// 拖拽落点的全部瞬时状态（Tier 2④ 从 RingController 拆出）。
/// RingController 通过同名计算属性转发，故 poll/show/hide/hosting 回调的调用点不变。
/// weak controller 留给下一步搬进来的协调器方法用；单 module app，weak 避免循环引用。
final class DropCoordinator {
    weak var controller: RingController?

    /// 正在从桌面/访达拖动文件：poll 里靠 dragPboard 判定，用来让面板自动弹出。
    var fileDragActive = false
    /// 拖进来的是纯 .app：不切到文件收藏页，盘上摆出「各页」药丸当落点。
    var draggingAppOnly = false
    /// 盘面正处于「app 拖入选页落点」状态（pageItems 是页药丸）。
    var appPageDropMode = false
    var appPageDropSavedItems: [RingItem] = []
    var appPageDropSavedCursor: CGFloat = 0
    /// 拖 app 悬停时最后高亮的那颗药丸序号。松手时优先认它，保证「看着哪颗就进哪页」；
    /// 只有它失效（盘面变了 / 从没悬停过）才退回按落点坐标重算。
    var dragHoverTargetIndex: Int?
    /// 盘面正处于「文件拖入落点」状态（pageItems 是一颗「添加文件」药丸）。
    var fileDropMode = false
    var fileDropSavedItems: [RingItem] = []
    var fileDropSavedCursor: CGFloat = 0
    /// 下一次 show 时强制切到文件夹页（拖文件靠近屏幕边时置位）。
    var revealFolderOnShow = false
    /// 面板没展开时先钉一块「页码圆点条」当落点指示，
    /// 让用户一眼看到要拖去哪儿；指针进到面板范围再展开完整拨盘。
    var dropGuide: NSPanel?
    /// guide 的位置/页数签名，没变就不重建窗口。
    var dropGuideKey = ""
    /// 弹「加入哪一页」窗口用的状态和全局监视器。
    var appPicker: NSPanel?
    var appPickerMonitor: Any?
    var pendingApp: (id: String, name: String)?

    /// 左键按下瞬间的屏幕位置和 drag 剪贴板版本号。
    /// 用来把「真的在拖文件」跟「剪贴板残留 fileURL + 只是按了一下鼠标」区分开。
    var dragPressPoint: NSPoint?
    var dragPasteboardAtPress = -1

    deinit {
        // 控制器若在选页窗口开着时被释放，兜底摘掉全局监视器，
        // 避免监视器 block 捕获已释放的对象。
        if let monitor = appPickerMonitor { NSEvent.removeMonitor(monitor) }
    }
}
