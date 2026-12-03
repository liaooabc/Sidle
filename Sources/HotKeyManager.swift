import AppKit
import Carbon.HIToolbox
import Foundation

/// 全局热键预设。用 Carbon `RegisterEventHotKey` 注册，不申请辅助功能权限——
/// 正好符合 Sidle「不弹任何授权」的设计。代价是必须是「修饰键 + 主键」组合，
/// 不能只监听单个修饰键（那种要 flagsChanged 全局监听，必须辅助功能权限）。
enum HotKeyPreset: String, CaseIterable, Identifiable {
    case off
    case optionSpace
    case controlOptionSpace
    case controlSpace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off:                 return L("关闭")
        case .optionSpace:         return L("⌥ 空格")
        case .controlOptionSpace:  return L("⌃⌥ 空格")
        case .controlSpace:        return L("⌃ 空格")
        }
    }

    /// Carbon 修饰键掩码。注意用 Carbon 的旧式 mask（optionKey / controlKey），
    /// 不是 NSEvent.modifierFlags 那套。
    var carbonModifiers: UInt32 {
        switch self {
        case .off:                 return 0
        case .optionSpace:         return UInt32(optionKey)
        case .controlOptionSpace:  return UInt32(controlKey | optionKey)
        case .controlSpace:        return UInt32(controlKey)
        }
    }

    var keyCode: UInt32 { UInt32(kVK_Space) }
}

/// 系统级热键：注册一次，全局生效，触发后回到主线程回调。
/// Carbon 事件回调不在主线程，也不在 Swift 的坐标系里——统一 dispatch 回主线程再动 UI。
final class HotKeyManager {
    static let shared = HotKeyManager()

    /// 热键触发时调用，由 AppDelegate 注入（拨盘 toggle）。
    var onTrigger: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var current: HotKeyPreset = .off

    /// Carbon 回调是 C 函数指针，不能捕获 self——通过 userData 拿回实例，
    /// 再切回主线程执行真正的动作。用 lazy 存 typed 指针，避免内联闭包诊断失败。
    private lazy var handler: EventHandlerProcPtr = { _, _, userData in
        guard let userData else { return noErr }
        let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        DispatchQueue.main.async { manager.onTrigger?() }
        return noErr
    }

    private init() {}

    /// 切换预设：先注销旧的，再注册新的。重复设置同一档不动，
    /// 免得设置面板反复 bind 时把热键注了又注。
    func configure(_ preset: HotKeyPreset) {
        guard preset != current || (preset != .off && hotKeyRef == nil) else { return }
        unregister()
        current = preset
        guard preset != .off else { return }

        // 事件处理器只装一次：它对「我们注册的那一类热键」统一响应，
        // 具体哪一个由 hotKeyID 区分（这里只有拨盘一个）。
        if handlerRef == nil {
            var spec = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            let ud = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(
                GetApplicationEventTarget(), handler, 1, &spec, ud, &handlerRef
            )
            if status != noErr { NSLog("Sidle 热键：事件处理器安装失败 \(status)") }
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x5349444C), id: 1)  // "SIDL"
        let status = RegisterEventHotKey(
            preset.keyCode, preset.carbonModifiers, hotKeyID,
            GetApplicationEventTarget(), 0, &hotKeyRef
        )
        if status != noErr {
            // 常见的失败原因：⌃空格被系统输入法占用。换一档就好。
            NSLog("Sidle 热键：注册 \(preset.title) 失败 \(status)")
        }
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let ref = handlerRef {
            RemoveEventHandler(ref)
            handlerRef = nil
        }
    }

    deinit { unregister() }
}
