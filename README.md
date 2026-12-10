# WindowGear

macOS 原生虚拟窗口聚合容器——左侧按应用竖排分组，右侧顶部横排多窗口 Tab，主体区域承载真实第三方应用窗口（零画面采集延迟、不影响输入法与 GPU 加速、无需关闭 SIP）。

## 核心特性

- **左侧竖排应用分组**：按应用程序自动归组，显示图标、窗口数角标与自动收入闪电标记 `⚡`，支持一键收起为窄图标栏，支持单击零抢焦直达切换与右键快捷菜单。
- **右侧顶部多窗口 Tab（防挤压 + 左右收纳下拉）**：
  - 锁定每个 Tab 可读宽度区间（`144pt ~ 205pt`），实时同步窗口标题；
  - 窗口数超出容器宽度时自动切换为滑动视窗，提供左右翻页箭头与单击即弹出的原生深色溢出收纳菜单（`N ▾` / `+M ▾` + 全部标签总览），并保底预留顶部空白拖拽区。
- **无边框穿透面板 + 1:1 锁步无残影拖拽/缩放**：
  - 采用无边框 `.nonactivatingPanel`，中心视口零图层 `0-alpha` 硬件穿透，锚定于 `Z(宿主窗口) + 1`，兼顾零遮挡原生交互与防误触；
  - 容器拖动与四边四角外边缘缩放（外扩 `5pt` 原生感应热区）均采用锁步坐标回读，消除跨进程拖拽撕裂残影；直接拖动宿主窗口原生标题栏时容器亦实时跟随（`AXObserver`）。
- **无缝无闪烁切 Tab + 多屏安全 `1px` 停靠隐藏**：
  - 采用「新窗口落位并置顶覆盖 → 旧窗口后台停靠」无缝盖帘时序，配合 Pareto 多显示器最右下角 `1px` 停靠，实现零动画、同应用多窗口独立秒切。
- **按应用启动自动收入 + 专属「不再提醒」**：
  - 手动收入未配置规则的应用时，右上角弹出不抢焦悬浮询问卡片，支持一键开启该应用的**启动自动收入**，或勾选**「不再提醒（仅针对该应用）」**；
  - 内置「自动收入规则」管理面板（支持随时修改各应用规则，以及可选开启「运行期间新打开的窗口也自动收入」）。
- **崩溃/退出安全恢复兜底**：
  - 窗口原始位置实时持久化至 `~/Library/Application Support/WindowGear/managed_windows_recovery.json`；
  - 正常退出自动还原全部窗口原桌面布局；异常强退后下次启动自动救回，右上角状态栏常驻菜单亦提供「紧急恢复所有屏幕外窗口」。

## 全局快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌃⌥⌘ G` (`Ctrl + Option + Cmd + G`) | 将当前外部焦点标准窗口直接收入 WindowGear 容器 |
| `⌃⌥⌘ R` (`Ctrl + Option + Cmd + R`) | 将容器当前激活窗口移出并恢复原位置 |
| `⌃⌥⌘ [` | 切换到上一个窗口 Tab |
| `⌃⌥⌘ ]` | 切换到下一个窗口 Tab |

## 编译与运行

环境要求：macOS 14.0+，Xcode 16+ / Swift 5.10+。

```bash
# 编译并打包签名 build/WindowGear.app（自动优先使用本机 Apple Development 证书）
make build

# 编译并启动 WindowGear.app
make run

# 编译 Release 版本并安装到 /Applications/WindowGear.app
make install

# 运行单元测试
make test

# 打包当前机器架构的 macOS DMG 安装镜像（输出至 build/bin/）
make dmg VERSION=0.1.0

# 同时交叉构建 macOS arm64 + x64 两个架构的 DMG 与 checksums.txt
make dmg-all VERSION=0.1.0

# 从保留的高清原图 Resources/AppIcon-Master.jpg 重新生成 AppIcon.icns
make icon

# 若切换签名证书导致辅助功能授权缓存失效，重置本应用 TCC 记录
make reset-tcc
```

## GitHub Actions 签名公证与自动发版

仓库已配置 [.github/workflows/release.yml](.github/workflows/release.yml)（与 `ClipGear` 保持一致的签名公证体系）：

1. **支持两类触发方式**：
   - **手动触发构建（`workflow_dispatch`）**：在 GitHub **Actions → Release → Run workflow** 中填写版本号即可产出 `arm64` 与 `x64` 双架构 `.dmg` 构件包及 `checksums.txt`。
   - **推送 `v*` 标签自动发布 GitHub Release**：
     ```bash
     git tag v0.1.0
     git push origin v0.1.0
     ```
2. **签名与 Apple 公证（Repository / Organization Secrets）**：
   - `MACOS_CERT_P12`：Base64 编码的 `Developer ID Application` `.p12` 证书（未配置时自动回退至 `ad-hoc` 签名构建）
   - `MACOS_CERT_PASSWORD`：`.p12` 证书导出密码
   - `MACOS_SIGN_IDENTITY`（可选）：显式指定签名身份名称，留空时自动识别导入证书中的 `Developer ID Application: ...`
   - `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_PASSWORD`：配置后自动通过 `xcrun notarytool` 提交 Apple 公证并执行 `stapler staple` 票据装订

## 目录结构

```text
Resources/
├── AppIcon-Master.jpg                  # 保留的 1024x1024 未裁切高清图标设计原图
├── AppIcon-1024.png                    # 超椭圆圆角 + 阴影 1024x1024 透明预览大图
├── AppIcon.icns                        # macOS 全尺寸 Retina 应用图标包
└── Info.plist                          # 应用包元数据与辅助功能权限说明

Sources/WindowGear/
├── App/
│   ├── WindowGearApp.swift             # 应用生命周期、菜单栏与状态栏入口
│   └── GlobalHotKeyManager.swift       # Carbon 全局快捷键注册
├── Core/
│   ├── WorkspaceStore.swift            # 分组、Tab 切换、锁步拖拽同步与自动收入编排
│   ├── AutoCaptureRuleStore.swift      # 按应用持久化的自动收入与不再提醒规则存储
│   └── RecoveryStore.swift             # 原始坐标持久化与崩溃/屏幕外窗口救援
├── Models/
│   └── ManagedWindow.swift             # 纳管窗口、应用分组与窗口发现模型
├── Platform/
│   ├── AccessibilityBridge.swift       # AXUIElement + SkyLight 焦点桥接 + 最新帧合并器
│   ├── ActiveWindowAXObserver.swift    # 宿主窗口原生移动/缩放/标题变化实时监听
│   └── ScreenCoordinateConverter.swift # AppKit <-> Quartz 多屏坐标换算与安全停靠点
└── UI/
    ├── ContainerWindowController.swift # 穿透面板、外边缘缩放热区与悬浮提示子面板控制器
    ├── FirstMouseClickView.swift       # 非焦点状态单击直达与右键菜单桥接视图
    ├── WindowDragHandleView.swift      # 1:1 锁步无残影拖拽背景视图
    ├── SidebarView.swift               # 左侧应用竖排分组栏
    ├── TabBarView.swift                # 右侧顶部防挤压多窗口 Tab 栏与左右收纳下拉
    ├── AutoCapturePromptView.swift     # 手动收入时的不抢焦自动收入询问卡片
    └── ViewportOverlayView.swift       # 权限引导、窗口选择器与自动收入规则管理面板
```
