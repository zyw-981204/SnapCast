# SnapCast

轻量、纯原生的 macOS 飞书风格截图与录屏工具（Swift 6.0 / AppKit + SwiftUI + ScreenCaptureKit + Vision + VideoToolbox + ImageIO），零第三方依赖，支持 Apple Silicon（`arm64`）与 Intel（`x86_64`）Universal 通用二进制。

## 核心特性

### M1 · 飞书风格截图、标注、贴图与离线 OCR
- **极速冻结与窗口吸附**：全屏 Retina 原生分辨率瞬时冻结，悬停自动吸附可见窗口，拖拽自由框选、8 控点微调、内部拖动位移，多显示器原生支持。
- **像素放大镜与取色器**：实时 8× 最近邻像素放大镜 + 十字准星 + RGB/Hex 读数，按 `C` 一键复制 `#RRGGBB`。
- **矢量标注与真像素打码**：矩形、椭圆、箭头、画笔、行内文字、自增序号（①②③）、真实像素破坏级马赛克（`CIPixellate`）与高斯模糊（`CIGaussianBlur`），支持选中移动、撤销/重做（`⌘Z` / `⌘⇧Z`）与删除。
- **一键贴图（Pin）**：悬浮无边框置顶窗，滚轮无级缩放（25%–400%）、透明度调节、右键复制/另存/OCR，双击或 `Esc` 关闭。
- **本地离线 OCR**：基于 Apple `Vision` 框架（中简 / 中繁 / 英文高精度识别），完全离线运行。
- **截图无缝切录屏**：框选后可直接点击「录屏」按钮，携带当前选区进入录屏配置浮条。

### M2 · 高清 MP4 录屏（含系统声音 + 麦克风 + 暂停/继续）与原生 GIF
- **硬件加速 MP4（H.264）**：`ScreenCaptureKit` + `AVAssetWriter` + VideoToolbox，支持 30/60 FPS、偶数像素对齐、光标显隐与 3 秒倒计时。
- **系统音频 + 麦克风双轨**：独立采集系统内录声音与麦克风解说人声；任意音轨无采样输入时也能安全收尾，不卡死写入器。
- **无断层暂停 / 继续**：通过 `PauseTimeline` 在串行写入队列实时重排视频与音频 PTS，多次暂停/继续后画面与声音无缝衔接、音画同步。
- **原生 ImageIO GIF**：零 `ffmpeg` 依赖，内置原生 `ImageIO` 编码器（默认 12 FPS、最大宽 960px 比例缩放、无限循环），暂停时自动跳帧。
- **录屏浮条自动隐身**：录制红框与悬浮控制条的 `windowNumber` 均自动注入 `SCContentFilter(display:excludingWindows:)`，绝不进入成片。
- **停录即预览与一键分享**：内置 `AVPlayer`（MP4）与动图视图（GIF），展示格式、时长、分辨率、体积，支持**一键复制文件**（直接粘贴进飞书/微信/访达）、**在访达中显示**、**另存为**、**删除**。

## 快捷键

全局快捷键通过系统 Carbon `RegisterEventHotKey` 注册，**无需「辅助功能」权限**：

| 快捷键 | 功能 |
| --- | --- |
| `⌘ ⇧ A` | 启动区域截图 / 窗口吸附 / 标注 / 贴图 / OCR |
| `⌥ ⇧ R` | 启动录屏选区（录制中再次按下可快速停止） |
| `Enter` / 双击 | 截图模式下复制结果到剪贴板并结束；录屏选区下开始录制 |
| `⌘ S` | 截图模式下直接保存 PNG 到导出目录 |
| `C` | 截图模式下复制光标处像素 Hex 色值 |
| `P` / `O` | 截图模式下快速贴图（Pin） / 提取文字（OCR） |
| `⌘ Z` / `⌘ ⇧ Z` | 标注撤销 / 重做 |
| `Esc` | 取消当前截图、录屏选区或 3 秒倒计时 |

## 系统要求

- macOS 15.0（Sequoia）及以上
- Apple Silicon（`arm64`）或 Intel（`x86_64`）Mac

## macOS 权限说明与持久化本地签名证书

### 1. 所需系统权限
- **屏幕录制（必需）**：用于截图、窗口吸附、OCR 和录屏。可在菜单栏 **权限与偏好设置...** 中一键诊断并跳转至「系统设置 → 隐私与安全性 → 屏幕与系统录音」。
- **麦克风（可选）**：仅在开启 MP4 麦克风解说录制时需要。
- **辅助功能（不需要）**：SnapCast 不依赖辅助功能权限。

### 2. 创建本地持久化代码签名证书（推荐）
默认打包使用临时 Ad-Hoc 签名（`-`），每次重新编译后二进制 CDHash 变化会导致 macOS TCC 重置「屏幕录制」授权。创建一个本地自签名证书即可永久保持权限稳定：

1. 打开系统自带的 **钥匙串访问（Keychain Access）**。
2. 顶部菜单选择 **钥匙串访问 → 证书助理 → 创建证书...**。
3. 填写名称（例如：`SnapCast Local Signer`）：
   - **身份类型**：`自签名根证书`
   - **证书类型**：`代码签名`
   - 勾选 **让我覆盖这些默认值**（按需将有效期设为 3650 天），其余一路继续完成，保存在 **登录（login）** 钥匙串。
4. 打包时通过环境变量传入该证书名称：

```bash
SNAPCAST_SIGN_IDENTITY="SnapCast Local Signer" ./scripts/build-app.sh --universal
```

使用固定证书签名后，后续重新编译覆盖 `SnapCast.app` 时，macOS 会延续已授予的屏幕录制与麦克风权限。

## 构建、测试与 Universal `.app` 打包

```bash
# 1. Debug 编译
swift build

# 2. 运行核心单元测试（坐标换算、标注渲染与马赛克像素变更、PauseTimeline、ImageIO GIF、Vision OCR）
swift test

# 3. 本地架构 Release 打包 -> dist/SnapCast.app
./scripts/build-app.sh

# 4. Universal（arm64 + x86_64）通用二进制 Release 打包 -> dist/SnapCast.app
./scripts/build-app.sh --universal

# 5. 运行无头 Smoke Test 自检
dist/SnapCast.app/Contents/MacOS/SnapCast --smoke-test

# 6. 启动应用（常驻右上角菜单栏）
open dist/SnapCast.app
```

默认导出目录为 `~/Pictures/SnapCast`（可在「权限与偏好设置」中自定义）。

## Roadmap

- 滚动长截图（自动拼接垂直长页面）
- 自定义全局快捷键绑定 UI
- 录屏鼠标点击波纹与按键提示叠加层
- 录屏导出前轻量片段裁剪（Trim）
- 历史贴图与截图快速回溯画廊
