<div align="center">

<img src="docs/icon.png" alt="Slide" width="132" height="132" />

# Slide

**贴边拨盘启动器 · 12,000 行纯原生 SwiftUI · 零第三方依赖**

鼠标甩到屏幕边缘停一下，拨盘从边上滑出来，滚一下就切 App。

macOS 26 Liquid Glass · Apple 芯片 · 免费 · 无广告 · 不采集数据

</div>

> 🧊 **Slide 免费且完整**：没有广告、没有内购、不锁任何功能、不做任何上报。
> 唯一的联网动作是你主动点「检测更新」时向 GitHub 取一次最新 tag；不点就不联网。

## 特性

**贴边即出** — 指针撞到屏幕边缘的窄带并停留（默认 0.14 s，可调）就展开，离开即收。触发区沿边只取中间一段，边角留给系统的热区，不抢手势。

**1:1 跟手** — 竖向滚动按物理位移换算，不是一档一跳；选中的那枚药丸始终钉在指针下方，滚过头有橡皮筋回弹。面板只累积目标值，真正的推进放在帧定时器里，120 Hz 屏上每两个 vsync 更新一次，动画不会被事件频率带歪。

**横扫切页** — 触控板横向滑动或按住 ⌥ 滚轮换页，带横向阈值，纵向滚动里的手抖不会误切。

**三种入口** — 贴边、⌥ 空格、菜单栏图标（左键呼出 / 右键菜单）。热键走 Carbon `RegisterEventHotKey`，不需要辅助功能授权。另有 `slide://`（旧的 `sidle://` 仍兼容），可从快捷指令 / Raycast / Alfred 触发。

**盘内搜索** — 每页第一颗是搜索药丸，点开即变成输入框：一次搜全部 App + 全部收藏文件，App 在前、文件在后，组内按名字排。输入由药丸里真正的 `NSTextField` 接管，输入法的组合与候选完整保留。

**文件中转站** — 拖进拨盘即**移动**到 `~/Slide 收藏/`（不按页套 UUID 子目录），拖出即移动到落点，拖空原地回来；同名自动加序号，不覆盖。

**七套拨盘主题** — 原生之外还有霓虹、樱花、春节·烟花、春节·剪纸、马卡龙、星空六套：各自的强调色、盘底色调与逐帧光效（烟花、窗花、泡泡、星点与流星）。马卡龙是唯一的浅底盘，图标不跟随深色模式压暗。

**中英双语界面** — 跟随系统首选语言：中文系统用中文，其余走 `en.lproj` 的英文表；构建时检查缺译，漏一条就告警。

**原生玻璃** — macOS 26 上走 `NSGlassEffectView` 的 dock variant，底板色、明暗自动的 1 px 亮边、内折射全由系统绘制，不叠任何手绘 tint / 描边；低版本回退到 `NSVisualEffectView` 材质。

## 下载

到 [Releases](https://github.com/liaooabc/Sidle/releases/latest) 下载 `Slide-<版本>-arm64.dmg`，打开后把 App 拖进「应用程序」。

首次打开请**右键 › 打开**（没有开发者签名，双击会被系统拦）。

## 用法

- 首次启动会有四页引导；之后在 设置 › 关于 › 使用指南 里可以重看

### 呼出与收起

- 指针贴到屏幕边缘（默认左边）停一下，拨盘滑出；移开即收。触发区是贴着屏幕边的一条窄带，沿边只取中间一小段
- 菜单栏图标：**左键**点一下呼出、再点一下收起；**右键**出「关于 / 设置 / 重新扫描 / 检测更新 / 退出」。图标里的竖线朝向表示贴哪条边（左右镜像），三颗药丸点亮当前的上 / 中 / 下档位
- 全局热键：默认 **⌥ 空格**呼出 / 收起，可在设置 › 通用改成 ⌃⌥ 空格、⌃ 空格或关闭（⌃ 空格可能与系统输入法切换冲突）

### 滚动与切页

- 竖向滚动 1:1 跟手，选中的那颗停在指针上，滚过头有橡皮筋
- 触控板横向滑动或按住 ⌥ 滚轮切页，需要明确的横向动作
- 按住屏幕边上的「页面按钮」（页码圆点条）拖到左侧或右侧松手，拨盘就换边吸附（各分上中下三档）

### 页面

- 三张自动页：「全部」收录所有 App，「最近使用」按启动时间排，「常用」按启动次数排。自动页不可编辑，可以删掉，也能在设置里加回来
- 自己搭页：设置 › 面板，点 `+` 把左边 App 加进右边（也可以拖），双击页签改名，按住拖动排序
- 从访达拖 `.app` 到拨盘：盘上摆出各可编辑页的药丸，拖到哪页松手就进哪页；App 药丸拖出面板即从本页取消收录（App 本体不动）

### 搜索与改名

- 每页第一颗是搜索药丸，点开就地变成输入框：直接打字，实时过滤全部 App 与全部收藏文件（按显示名、真名、bundle id 与路径去重），App 在前、文件在后；滚轮 / 方向键翻结果，回车启动或打开，Esc 或点面板外退出，支持中文输入法
- 空词时盘面保持原样，不会把全部结果一次铺满
- 双击任意药丸（App / 文件 / 文件夹）就地改名，只改拨盘里的显示名，留空恢复原名，不碰磁盘文件
- 右键 App 药丸：「在访达中显示」「从本页移除」；自动页只给查看入口。菜单贴着药丸弹出，滚动或点外面即收

### 文件与文件夹

- 中转站：从任何地方拖进拨盘，**真移动**到 `~/Slide 收藏/`（访达里只进一层），收成药丸；再按住拖出到桌面 / 访达，也是真移动到落点，拖空 / 取消则原地回来。不拖也行——设置面板里有「添加文件 / 添加文件夹」
- 混合收纳页：文件夹在上、文件在下，点文件夹药丸钻进去浏览，点「返回收藏页」回顶层；子目录从你点的那颗药丸原位展开
- 纯文件夹页顶层有「添加文件夹 / 新建文件夹」，目录内也能新建子文件夹；右键顶层文件夹可「移出收纳盘 / 在访达中显示」（只取消收录，不删磁盘文件）
- 文件落进拨盘时播一声确认音（跟随音效开关与音量）
- 要把文件存进普通磁盘目录：切到文件夹页再拖，松在目标文件夹药丸上（默认复制，按住 ⌥ 移动，同名自动加序号）

### 自定义、备份与外部调用

- 设置里可改：吸附位置（左右各上中下）、尺寸、触发停留、圆盘背景（透明 / 刻度玻璃 / 整盘磨砂）、拨盘主题、页面配色（可逐页自定义）、动效样式（流光 / 呼吸）、滚动音效与音量音色、开机启动、常驻显示
- 设置 › 关于 可导出 / 导入配置备份（`.sidleconfig`）：页面收藏、改名、使用记录和全部偏好打成一份 JSON（`format: "SlideConfig"`, `version: 1`；导入同时接受旧版的 `SidleConfig`），重装或换机后导入即可恢复；`~/Slide 收藏/` 里的实际文件另行保留，不进备份包
- URL scheme `slide://`：`slide://open` 呼出拨盘；`slide://page/<页 id 或页名>` 打开指定页；`slide://launch/<bundleID 或 App 名>` 直接启动 App。中文参数需百分号编码（如 `slide://page/%E6%9C%80%E8%BF%91%E4%BD%BF%E7%94%A8`）；旧前缀 `sidle://` 同样生效

## 兼容性

- macOS 14.0 及以上可运行；macOS 26.0 及以上才是原生 Liquid Glass，14–25 回退到系统材质
- 仅 Apple Silicon（构建为 arm64 thin binary）
- 已知限制：不是 App Store 分发，也没有开发者证书，首次打开需手动放行；不做沙盒，文件中转站直接操作真实路径
- 盘内搜索依赖键盘事件捕获，需要「辅助功能」权限：未授权时搜索药丸会显示提示和「去开启」按钮，授权后切回 Slide 自动生效

**从 Sidle 升级**（v0.2.1 起改名 Slide）：bundle id 由 `com.hushixiong.Orbit` 改为 `com.hushixiong.Slide`。首次启动会把旧的 `orbit.*` 偏好、`~/Sidle 收藏/`（复制一份到 `~/Slide 收藏/`，旧目录留底）以及药丸改名表自动迁过来；旧的 `sidle://` 链接、旧版 `.sidleconfig` 备份继续可用。因为 bundle id 变了，辅助功能权限和登录时启动需要重新设置一次。

## 工程

| 文件 | 行数 | 职责 |
| --- | ---: | --- |
| `Sources/RingView.swift` | 2,639 | 拨盘与药丸的视图层、布局、动画、七套拨盘主题 |
| `Sources/Settings.swift` | 2,406 | 设置窗口与三个页签、偏好读写、胶囊控件、主题定义、关于页 |
| `Sources/RingController.swift` | 2,140 | 拨盘状态机：贴边轮询、面板生命周期、滚动物理、启动与切页 |
| `Sources/Panels.swift` | 909 | 页模型、自动页（全部 / 最近 / 常用）、收藏目录、文件收纳 |
| `Sources/DropCoordinator.swift` | 827 | 拖入 / 拖出判定、落点模式与落点指示 |
| `Sources/Geometry.swift` | 590 | 吸附锚点、拨盘几何、滚动物理内核、应用扫描与图标 |
| `Sources/App.swift` | 438 | 入口、菜单栏项、关于 / 更新检查、URL scheme 路由 |
| `Sources/NativeGlass.swift` | 406 | `NSGlassEffectView` 私有 variant 封装与材质回退 |
| `Sources/SearchCoordinator.swift` | 402 | 搜索态：键盘捕获、输入框、结果投影 |
| `Sources/PanelViews.swift` | 377 | 拨盘面板、宿主视图与拖出依赖 |
| `Sources/Onboarding.swift` | 371 | 首次引导与「使用指南」窗口（四页） |
| `Sources/ItemActions.swift` | 209 | 药丸右键菜单、双击改名 |
| `Sources/ConfigTransfer.swift` | 198 | `.sidleconfig` 导出 / 导入与校验 |
| `Sources/HotKeyManager.swift` | 107 | Carbon 全局热键 |
| `Sources/Migration.swift` | 94 | Sidle → Slide 一次性迁移：偏好、收藏目录、改名表 |
| `Sources/Localization.swift` | 28 | `L()` 文案查表与语言判定 |
| 合计 | **12,141** | 单模块，无 SPM 依赖，无第三方库 |

另有 `Tests/main.swift`（114 条纯函数断言）与 `tools/check_localization.py`（构建时检查缺译），不编进 App。

构建链路：`swiftc` 单次编译（`-O -whole-module-optimization`）→ `actool` 把 `Resources/SidleIcon.icon` 编成 `Assets.car`（Aqua / DarkAqua / Tinted 三套）→ ad-hoc 签名 → `hdiutil` 打 UDZO dmg。细节与时序坑记在 [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)。

## 自己编译

```bash
./build.sh              # 编译到 build/Slide.app 并装进 /Applications（后台静默重启）
./build.sh --no-install # 只编译
./package.sh            # 出 dist/Slide-<版本>-arm64.dmg 及同名 .sha256
```

需要 Xcode（`actool` 用于编译 macOS 26 图标格式），不需要 SPM 解析、不需要网络。

## 隐私

页面、设置和你拖进来的文件都只存在这台电脑上。扫描 App 时只读 `/Applications`、`/System/Applications`、`~/Applications`（含各自下一层子文件夹）中 App 的名字与图标，不上传、不统计、不做任何上报，没有账号，也没有崩溃回传。

唯一的联网动作：你在菜单栏右键里点「检测更新」时，向 `api.github.com` 取一次最新 release 的 tag 做版本比较。

## 更新日志

见 [CHANGELOG.md](CHANGELOG.md)。

## 支持 Slide

Slide 完全免费，不锁任何功能。如果它帮你省了时间，欢迎扫码请我喝杯咖啡，金额随意 —— 你的支持让我继续打磨。

微信　|　支付宝
:---: | :---:
![微信收款码](Resources/QR-WeChat.png) | ![支付宝收款码](Resources/QR-Alipay.png)

## 许可

[PolyForm Noncommercial License 1.0.0](LICENSE) —— **仅限非商业用途**

- **允许**：个人自用、装给朋友、学习与研究、修改和二次开发，以及在非营利组织、公益机构内部使用
- **禁止**：任何商业用途。包括但不限于打包出售、接入广告 / 会员 / 付费解锁、作为收费服务或商业产品的一部分分发，以及在公司业务中日常使用
- **保留声明**：分发本项目或其修改版时，必须附带本许可证全文（或上方链接）以及 `Required Notice` 声明行
- **商用授权**：发邮件到 195864606@qq.com 洽谈

## 仿冒提醒

> 🚫 **官方版本只有一个出口**：GitHub 上 [@liaooabc](https://github.com/liaooabc) 的 [Releases](https://github.com/liaooabc/Sidle/releases)，永久免费。
>
> 如果你遇到的「Slide」要求付费、输入卡密、开通会员，或夹带广告与捆绑安装，那一定不是官方版本。本项目**从未、也不会**加入付费解锁、卡密、广告或任何形式的内购——它的全部功能本来就是开着的。
>
> 第三方修改版与作者无关，代码改动不透明、安全性无法验证，请勿下载、勿付费；已经装上的建议卸载，改用官方 Release 包。

## English

Slide is a free, native app launcher for Apple silicon Macs. Push the pointer to the edge of the screen, wait a beat, and a radial dial slides out; scroll to pick an app, swipe sideways to change pages.

- Edge trigger with configurable dwell, global hotkey (⌥ Space), menu bar item, and a `sidle://` URL scheme
- 1:1 scroll physics, trackpad swipe for pages, in-dial search with full IME (Chinese input method) support
- Drop files or folders into the dial to stage them in `~/Slide 收藏/`, drag them out to move them elsewhere
- Pure SwiftUI + AppKit, no third-party dependencies; macOS 26 Liquid Glass with a fallback for macOS 14–25
- No ads, no telemetry, no background network access — the only request is a manual "Check for Updates"
- License: PolyForm Noncommercial 1.0.0 (free for personal use; commercial use requires a license)

Download the latest `Slide-<version>-arm64.dmg` from [Releases](https://github.com/liaooabc/Sidle/releases/latest). Right-click › Open on first launch (unsigned build).
