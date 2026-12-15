# Slide 架构说明

> 面向改代码的人。产品说明和用法在 [README](../README.md)，逐版本变化在 [CHANGELOG](../CHANGELOG.md)。

## 1. 运行形态

- `LSUIElement = true`，accessory app：没有 Dock 图标、没有主窗口，常驻的是 `NSStatusItem`
- 单进程、单模块（`-module-name Orbit`，16 个文件，约 12.1k 行 Swift + 一套 114 条断言的纯函数测试），没有 SPM 依赖、也没有第三方库
- 全部 UI 是 SwiftUI，宿主在自建的 `NSPanel` 里（`RingPanel` / `NativeGlassWindow`），不是 `WindowGroup`
- bundle id 仍是内部名 `com.hushixiong.Orbit`（历史原因，见 §10），偏好键一律 `orbit.*`

## 2. 时间与线程

| 时间源 | 频率 | 用途 |
| --- | --- | --- |
| `pollTimer`（`Timer`，`.common` mode，tolerance 8 ms） | 30 Hz | 读 `NSEvent.mouseLocation`，判断贴边停留 / 离开收起 / 常驻模式下的指针位置 |
| `frameTimer`（面板展开期间才存在） | 120 Hz 屏 60 Hz，其余 120 Hz 上限 | 推进滚动物理与指针跟随；收起时随面板一起停 |

设计约定：**事件回调只累积目标值**（`Wheel`），真正的推进在 `frameTimer` 里按固定步长做。这样滚动、拖拽、换边动画都不受事件投递频率影响，慢机器上也不会一顿一顿。

## 3. 窗口层

拨盘、拖拽引导、右键菜单、加 App 选择器都是独立 `NSPanel`，配置基本一致：

- `styleMask: [.borderless, .nonactivatingPanel]` — 展开时**不抢焦点**，不打断当前正在用的 App
- `level = .popUpMenu`（101）— 台前调度开启时左侧缩略图带高于 `.floating`，不提层级会把拨盘压住一半
- `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]` — 全空间可见、全屏 App 之上、不参与 ⌘` 循环
- `backgroundColor = .clear` + `isOpaque = false` + `hasShadow = false` — 矩形底色在浅色壁纸上会露出发暗的方块，改为 SwiftUI 沿弧线铺一层肉眼不可见但像素存在的底衬
- `canBecomeKey` 按用途覆写：搜索、拖拽时才需要键盘

## 4. 拨盘主题

`DialTheme`（定义在 `Settings.swift`）有原生 / 霓虹 / 樱花 / 春节·烟花 / 春节·剪纸 / 马卡龙 / 星空七套，各自给强调色、盘底 tint 与是否浅底盘。0.2.0 起「页面配色」可以在主题之上给单页指定主题色（刻度选中段跟着走），总开关关掉时整块收起。刻度有紧凑 / 经典两套样式，圆盘背景在透明 / 刻度玻璃 / 整盘磨砂里三选一（互斥只生效一层）。

粒子类效果（烟花、窗花、泡泡、星点、流星）都在 `RingView.swift` 里用 `TimelineView(.animation)` 逐帧算，没有粒子引擎；拨盘收起后这些视图不再存在，也就不会继续计时。

## 5. 模块拆分

`RingController` 原来一个文件包办，0.1.6 起按职责拆开（行为不变，靠 114 条断言兜底）：

| 模块 | 职责 |
| --- | --- |
| `PanelViews.swift` | `RingPanel` / `RingHostingView` 与拖出依赖 |
| `ItemActions.swift` | 药丸右键菜单、双击改名 |
| `SearchCoordinator.swift` | 搜索态：键盘捕获、输入框、结果投影 |
| `DropCoordinator.swift` | 拖入 / 拖出判定、落点模式与指示 |
| `Migration.swift` | 改名迁移（旧名 Sidle → Slide）：偏好 suite、收藏目录、改名表 key |

纯函数（滚动物理、聚焦位置、URL 解析、配置类型还原、落点计算）抽在 `Geometry.swift` / `ConfigTransfer.swift` / `App.swift` 里，由 `Tests/main.swift` 直接断言，`./Tests/run.sh` 或 `./build.sh --test` 运行。

## 6. 本地化

`L("…")` 在 `Localization.swift` 里按系统首选语言选中文原文或 `Resources/en.lproj/Localizable.strings` 的英文；查不到表就返回中文原文，不会出现空串。`tools/check_localization.py` 在构建时比对两边的 key，缺译只告警。

## 7. 玻璃

`Sources/NativeGlass.swift` 封装 macOS 26 的 `NSGlassEffectView`：

- 公开 API（`NSGlassEffectView` 默认 style、SwiftUI `.glassEffect`）只有一档通用材质；原生 Dock 用的是私有 variant 3
- 通过 `NSClassFromString("NSGlassEffectView")` + 运行时 `setVariant:` 取到 variant 3，取不到就回退 `NSVisualEffectView`
- 用了 variant 之后**不要再手绘** tint / 顶部反光 / 描边，会叠成双层白边
- 失焦变白磨砂与「只透不雾」是两个独立问题，分别处理（见文件头注释）
- 图标侧同理：`Resources/SidleIcon.icon` 编译成 `Assets.car` 后只装 `Assets.car`，不装 actool 顺带产出的 `.icns`（只有浅色一套，会在外观切换时顶上来）

## 8. 输入路径

- **贴边**：30 Hz 轮询指针位置，命中「贴着屏幕边的窄带 × 沿边中段」后在 `dwell` 内不移开就展开。触发区两个维度独立可调（进深统一、沿边长度取面板中段）
- **滚轮**：本地监听（`addLocalMonitorForEvents`）+ 全局监听（`addGlobalMonitorForEvents`）双路。本地那条解决 SwiftUI 命中测试偶尔吃掉事件的问题，用事件对象本身去重；全局那条只在指针落在面板矩形内时处理。两者都**不吞事件**（原样放行）
- **热键**：Carbon `RegisterEventHotKey`，不申请辅助功能权限，不弹系统授权窗
- **搜索键盘**：accessory app 拿不到系统键盘焦点，搜索态用一个 `CGEventTap`（`.defaultTap`，keyDown）抓按键，Esc / 回车 / 方向键自己处理，其余字符直接喂给药丸里嵌的 `NSTextField`（`NSViewRepresentable` 挂进 SwiftUI 树，输入法组合完整）。`tapCreate` 返回 nil（缺辅助功能权限）时置 `keyboardBlocked`，药丸改显提示 + 跳「系统设置 › 隐私与安全性 › 辅助功能」，并挂 `didBecomeActive` 观察者，切回来自动重试安装
- **URL scheme**：`sidle://open|page/<id|名>|launch/<bundleID|名>`，在 `App.swift` 里路由，找不到目标静默
- **拖放**：`NSDraggingSource` / `NSDraggingDestination` 组合，App、文件、文件夹三类载荷分别处理

## 9. 数据模型与持久化

| 位置 | 内容 |
| --- | --- |
| `UserDefaults["orbit.panels"]` | 页模型 JSON（顺序、类型、成员、名称） |
| `UserDefaults["orbit.customNames"]` | 药丸显示名覆盖表 |
| `UserDefaults["orbit.recentSeeded"]` / `["orbit.recentMovedToFront"]` | 最近使用页的一次性状态 |
| `UserDefaults["orbit.anchor"/"size"/"dwell"/"appearance"/"soundEnabled"/"soundVolume"/"dialBackdrop"/"dialTickGlass"/"themeColor"/"hotKey"/"persistent"]` | 各类偏好，键名集中在 `PrefKey` |
| `~/Slide 收藏/` | 拖进拨盘的文件真身（不按页套 UUID 子目录，访达里只进一层；0.7.x 以前的子目录结构有一次迁移） |

页 ID 约定：自动页 `orbit.panel.all` / `.recent` / `.frequent`；文件夹页 `orbit.panel.folder.<id>`；文件页 `orbit.panel.files.<id>`。

改名迁移：v0.2.1 起 bundle id 换为 `com.hushixiong.Slide`，`Migration.runIfNeeded()` 在 `AppDelegate` 创建前跑一次，把旧 suite（`com.hushixiong.Orbit`）的 `orbit.*` 键搬到新 standard、把 `~/Sidle 收藏/` 复制到 `~/Slide 收藏/`（旧目录留底），并把存档与 `orbit.customNames` 里的旧路径前缀换新。

配置备份 `.sidleconfig` 是 JSON（`Sources/ConfigTransfer.swift`）：`format = "SlideConfig"`（导入也认旧 `SidleConfig`）、`version = 1`，打包含页模型、改名表、使用记录与全部偏好；导入前校验 format 与 version，未知字段忽略，`~/Slide 收藏/` 里的实体文件不进备份包。

## 10. 应用扫描

`Catalog.scan()` 扫 `/Applications`、`/System/Applications`、`~/Applications`，每个目录再看一层子目录（Google / Adobe 这类装在同名子文件夹里的 App）。读的是 `Bundle` 的名字、bundle id 与图标，30 秒内不重复扫；只读本地，不上报。

## 11. 构建管线

`build.sh` → `package.sh`，顺序固定：

1. `swiftc -swift-version 5 -O -whole-module-optimization -target arm64-apple-macos14.0`，`Sources/*.swift` 一次编成单二进制，先写临时文件再 `mv` 覆盖（不删包，见下）
2. `actool --compile … --platform macosx --minimum-deployment-target 26.0 --app-icon SlideIcon` 编 `.icon` → `Assets.car`。**输出目录必须 `mktemp -d`**：写在「文稿」下会被 BOMStorageCompact 拦，留下半成品
3. `codesign --force --sign - --timestamp=none`（ad-hoc）+ `codesign --verify --strict`
4. `hdiutil create -format UDZO -fs HFS+` 组装 dmg（App + `Applications` 软链 + 安装说明），顺手出 `.sha256`

三个已知坑，都写在脚本注释里：不删旧包目录（删目录会被系统权限拦，中途失败还会留下 `.BC*` / `cstemp` 污染签名，导致 `codesign` 报 "code object is not signed at all"）；不装 actool 顺带产出的 icns；装完清掉同 bundle id 的旧包（`/Applications/Orbit.app`），否则两个包互踢。

## 12. 签名与分发

- ad-hoc 签名、无 notarization，所以首次打开要「右键 › 打开」或 `xattr -dr com.apple.quarantine`
- 非沙盒，文件中转站直接 `moveItem` 到真实路径；沙盒下这条路走不通
- 分发只在 GitHub Releases，`Slide-<版本>-arm64.dmg` + `.sha256`

## 13. 技术债与后续

- **偏好键仍叫 `orbit.*`**（bundle id 已在 0.2.1 换成 `com.hushixiong.Slide`）：键名保留是为了迁移时不用改名，不再对用户可见
- **测试只覆盖纯函数**：交互路径（拖拽、搜索键盘、切页）仍靠 `ORBIT_*` 环境变量钩子手工验，没有自动化
- **搜索依赖 `CGEventTap`**：没权限时靠药丸提示引导授权，但没有「纯原生键盘」降级路径——`NSApp.activate` 那条路能不能收到字符尚未验证
- **`RingController` 仍 2.1k 行**：拖放、右键、搜索已拆出，剩下的贴边轮询与滚动物理还值得再分一层
- **更新检查只比 tag 字符串**（`releases/latest` + 数值比较），没有签名校验、也不做增量，只给一个「去看看」按钮
- `LSMinimumSystemVersion` 写 14.0，玻璃分支需要 26.0，靠运行时可用来回退
