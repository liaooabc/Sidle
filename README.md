# Sidle

鼠标甩到屏幕边缘停一下，拨盘从边上滑出来，滚一下就切 App。macOS 26 原生，Liquid Glass。

![Sidle](docs/icon.png)

## 下载

到 [Releases](https://github.com/liaooabc/Sidle/releases/latest) 下载 `Sidle-<版本>-arm64.dmg`，打开后把 App 拖进「应用程序」。

首次打开请**右键 › 打开**（没有开发者签名，双击会被拦）。

## 用法

- 鼠标贴到屏幕边缘停一下（默认 0.14 秒，可调），拨盘滑出；指针移开就收起
- 竖向滚动 1:1 跟手，选中的那颗停在指针上，滚过头有橡皮筋
- 触控板左右横扫，或按住 Option 滚轮，切拨盘的页
- 按住屏幕边上的「页面按钮」（页码圆点条）拖到左侧或右侧松手，拨盘就换边吸附（各分上中下三档）
- 三张自动页：「全部」收录所有 App，「最近使用」按启动时间排，「常用」按启动次数排；自动页不能编辑，可以被删掉，也能在设置里加回来
- 页面自己搭：设置 › 面板，点 `+` 加号把左边 App 加进右边（也可以拖），双击页签改名，按住拖动排序
- 设置里可改：吸附位置（左右各上中下）、尺寸、触发停留、整盘磨砂背景、滚动音效与音量、开机启动

## 要求

- macOS 14.0 及以上；macOS 26.0 及以上才是原生液态玻璃，14–25 会回退到系统材质
- Apple Silicon（arm64）

## 自己编译

```bash
./build.sh              # 输出 build/Sidle.app 并装进 /Applications
./build.sh --no-install # 只编译
./package.sh            # 出 dist/Sidle-<版本>-arm64.dmg
```

## 许可

MIT。
