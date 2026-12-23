# WindowGear

macOS 原生多窗口聚合工作台——将分散在桌面的多个第三方应用窗口收纳进同一容器，左侧按应用或自定义逻辑竖排分组，顶部多窗口标签快速切换，完整保留原应用的原生交互、快捷键与输入法体验。

![WindowGear 主工作台](docs/images/overview-workspace.png)

---

## 安装与使用

### 方式一：下载安装包（推荐）

前往 [GitHub Releases](https://github.com/Sunshow/windowgear/releases) 下载对应芯片架构的安装包：

- **Apple Silicon**：`WindowGear_<version>_darwin_arm64.dmg`
- **Intel Mac**：`WindowGear_<version>_darwin_x64.dmg`

双击打开 `.dmg`，将 **WindowGear.app** 拖入 **Applications** 目录即可启动。

### 方式二：从源码编译安装

环境要求：macOS 14.0+，Xcode 16+ / Swift 5.10+。

```bash
git clone https://github.com/Sunshow/windowgear.git
cd windowgear
make install
open /Applications/WindowGear.app
```

### 首次运行权限说明

首次启动时，按界面提示点击 **「打开系统『辅助功能』设置」**，在 `系统设置 → 隐私与安全性 → 辅助功能` 中勾选 **WindowGear** 后即可开始收纳和管理桌面窗口（无需屏幕录制权限，也不需要关闭 SIP）。

---

## 界面导览

### 1. 窗口发现与远程串流等比兼容

打开「可收入窗口」面板即可浏览并搜索当前打开的应用窗口，一键收入容器；针对 **OpenUU、UU 远程、Moonlight、Parsec、Screen Sharing** 等远程串流窗口，自动开启原始宽高比锁定，避免画面比例变化导致窗口内文字拉伸变形。

![可收入窗口与远程串流识别](docs/images/window-picker.png)

### 2. 逻辑分组：一键「智能建组」与「正则 / 规则自动归组」

支持选中任意一个窗口点击 **`智能建组…`** 自动推导同类窗口聚合方案（例如将不同远端主机的同名应用合并为一组，或按项目名跨应用聚合 IDE、浏览器与终端），也支持直接新建规则分组编写前缀、包含或**正则表达式**并实时预览命中结果：

| 基于样本窗口一键智能推导拉取 | 直接编写前缀 / 正则规则与实时命中预览 |
| --- | --- |
| ![智能建组与同类窗口拉取](docs/images/smart-logical-groups.png) | ![规则与正则逻辑分组编辑器](docs/images/regex-logical-groups.png) |

---

## 快捷键与交互手势速查

### 全局与容器快捷键

| 快捷键 | 作用域 | 功能说明 |
| --- | --- | --- |
| `⌃⌥⌘ G` (`Ctrl + Option + Cmd + G`) | 全局 | 将当前外部焦点窗口直接收入 WindowGear 容器（已在容器内则自动贴合对齐） |
| `⌃⌥⌘ R` (`Ctrl + Option + Cmd + R`) | 全局 | 将容器当前激活窗口移出并恢复至原桌面位置与尺寸 |
| `⌃⌥⌘ [` | 全局 | 切换到容器内上一个窗口标签 |
| `⌃⌥⌘ ]` | 全局 | 切换到容器内下一个窗口标签 |
| `⌘ N` | 容器内 | 打开「可收入窗口」面板 |
| `⇧⌘ G` | 容器内 | 打开「逻辑分组」管理面板 |
| `⌘ ,` | 容器内 | 打开「自动收入规则」设置面板 |

### 常用鼠标手势

- **整体拖拽与缩放**：按住顶部标签栏空白区域、左侧边栏空白处或等比模式下的深色留边拖动，容器与内部窗口同步移动（双击空白栏可最大化 / 还原）；拖动容器四边或四角即可同步调整尺寸。
- **一键贴合消除留边**：在等比锁定的远程串流窗口下，点击顶部工具栏的 **「贴合」** 按钮（或**双击**上下/左右深色留边），容器外框会自动调整至贴合窗口原始比例。
- **单击直达与右键快捷操作**：在第三方窗口内工作时，单击左侧分组或顶部标签即可一次点击直达切换；右键任意分组或标签可执行 `智能建组`、`移动到分组 ▸`、`锁定原始比例`、`移出容器` 或 `解散分组`。

---

## 核心特性

- **原生无损交互体验**：直接承载真实应用窗口，零画面延迟，完全不影响原应用的快捷键、输入法候选框、右键菜单与弹窗交互；容器拖动、边框缩放以及直接拖动原窗口标题栏时均实时同步跟随。
- **左侧竖排分组 + 顶部防挤压多标签**：
  - 左侧边栏支持一键折叠为窄图标栏，显示窗口数角标与自动收入状态；
  - 顶部标签栏锁定可读宽度，标签过多时自动切换为左右滑动视窗并提供溢出收纳下拉菜单（`N ▾` / `+M ▾` + 全部标签总览），切换过程无闪烁，支持同一应用的多个窗口独立切换。
- **远程串流窗口等比防变形**：自动识别远程串流窗口并保持原始宽高比居中展示，四周自动填充深色遮幅防止桌面背景透出；当远端窗口分辨率改变时自动跟随更新比例，同时支持任意窗口在顶部工具栏随时开关 **「等比」** 或点击 **「贴合」**。
- **灵活的逻辑分组（规则 / 正则 / 智能建组 / 自由分组）**：
  - 支持按 `应用名称`、`窗口标题`、`Bundle ID`（`开头是` / `包含` / `结尾是` / `完全等于` / `正则表达式`）及 `窗口来源`（`全部` / `仅远程串流` / `仅本机原生`）多条件组合匹配，并可按分组独立开启「自动收入匹配窗口」；
  - 支持从任意窗口一键智能建组拉取同类窗口，或创建纯自由分组通过右键菜单自由移入/合并；解散逻辑分组后，组内窗口不会关闭，会自动回到各自的默认应用分组。
- **按应用自动收入与专属「不再提醒」**：手动收入应用窗口时，右上角浮出不抢焦提示卡，支持一键开启启动自动收入或单独勾选「不再提醒」，并可选开启「运行期间新打开的窗口也自动收入」。
- **明暗外观模式自适应**：支持「跟随系统 / 浅色 / 深色」三档主题（默认实时跟随 macOS 系统外观自动切换），容器外框、侧边栏、标签栏、管理面板、右键菜单与等比留边遮罩全链路联动适配。
- **内置安全自动更新**：后台静默检查 GitHub Releases 最新正式版，支持一键下载、校验 SHA-256 与代码签名、自动还原纳管窗口并原地替换升级重启。
- **退出还原与异常恢复兜底**：正常退出自动将所有纳管窗口还原回原来的桌面位置与大小；即使发生异常强退，下次启动也会自动救回原位，右上角状态栏菜单常驻提供「紧急恢复所有屏幕外窗口」。

---

## 本地数据存储位置

所有配置与窗口恢复记录保存在本机 `~/Library/Application Support/WindowGear/`：

```text
~/Library/Application Support/WindowGear/
├── logical_groups.json            # 自定义逻辑分组与规则配置
├── auto_capture_rules.json        # 按应用自动收入、不再提醒与等比锁定偏好
└── managed_windows_recovery.json  # 当前纳管窗口原始坐标快照（正常退出自动清空）
```

---

## 本地开发与构建命令

```bash
make build        # 编译并签名 build/WindowGear.app（自动优先匹配本机 Apple Development 证书）
make run          # 编译并启动 build/WindowGear.app
make install      # 编译 Release 版本并安装到 /Applications/WindowGear.app
make test         # 运行全量单元测试（swift test）
make dmg          # 打包当前机器架构的 macOS DMG 安装镜像（输出至 build/bin/）
make dmg-all      # 同时交叉构建 arm64 + x64 双架构 DMG 与 checksums.txt
make screenshots  # 基于纯合成演示数据离屏渲染生成 docs/images/*.png 文档截图
make icon         # 从高清设计原图 Resources/AppIcon-Master.jpg 重新生成 AppIcon.icns
make reset-tcc    # 切换本地签名证书导致辅助功能权限缓存失效时，重置本应用 TCC 记录
make clean        # 清理编译缓存与构建产物
```

### 目录结构

```text
Resources/
├── AppIcon-Master.jpg                   # 1024x1024 高清图标设计原图
├── AppIcon-1024.png                     # 圆角阴影透明预览大图
├── AppIcon.icns                         # macOS 全尺寸 Retina 应用图标包
└── Info.plist                           # 应用包元数据与辅助功能权限说明

Sources/WindowGear/
├── App/
│   ├── WindowGearApp.swift              # 应用生命周期、菜单栏与状态栏入口
│   ├── GlobalHotKeyManager.swift        # 全局快捷键注册
│   └── ReadmeScreenshotGenerator.swift  # 纯合成演示数据离屏文档截图生成器
├── Core/
│   ├── WorkspaceStore.swift             # 分组编排、等比布局、同步跟随与自动收入管理
│   ├── LogicalGroupStore.swift          # 规则/正则逻辑分组匹配与智能规则推导
│   ├── AutoCaptureRuleStore.swift       # 按应用自动收入、不再提醒与等比偏好存储
│   └── RecoveryStore.swift              # 原始坐标快照持久化与窗口位置恢复
├── Models/
│   └── ManagedWindow.swift              # 纳管窗口、应用/逻辑分组与窗口发现模型
├── Platform/
│   ├── AccessibilityBridge.swift        # 窗口发现、位置尺寸控制与焦点激活桥接
│   ├── ActiveWindowAXObserver.swift     # 宿主窗口移动/缩放/标题变化实时监听
│   ├── RemoteStreamDetector.swift       # 远程串流窗口识别与应用标识归一化
│   └── ScreenCoordinateConverter.swift  # 多屏坐标换算与等比视口布局计算
├── Updater/
│   ├── Semver.swift                     # 语义化版本号解析与比较
│   ├── ReleaseClient.swift              # GitHub Releases 查询与校验下载
│   ├── MacAppInstaller.swift            # DMG 挂载校验与后台替换安装
│   └── UpdateService.swift              # 自动更新状态与定时检查服务
└── UI/
    ├── ContainerWindowController.swift  # 容器面板、等比深色遮幅与边缘缩放控制器
    ├── FirstMouseClickView.swift        # 单击直达与多级右键菜单视图
    ├── WindowDragHandleView.swift       # 容器拖拽手势视图
    ├── SidebarView.swift                # 左侧应用与逻辑分组导航栏
    ├── TabBarView.swift                 # 顶部多窗口标签栏与等比/贴合工具栏
    ├── LogicalGroupsManagerView.swift   # 逻辑分组管理、规则编辑器与智能建组面板
    ├── AboutAndUpdateView.swift         # 关于与更新面板
    ├── AutoCapturePromptView.swift      # 自动收入悬浮询问卡片
    └── ViewportOverlayView.swift        # 权限引导、窗口选择器与管理面板
```
