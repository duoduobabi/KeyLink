# KeyLink

一个轻量级的 macOS 菜单栏工具，让 Windows 键盘在 Mac 上更接近 Windows 的使用习惯。

它做三件事：

1. **系统层面交换 Ctrl 与 Command 修饰键**（需在系统设置中手动完成一次，可只对指定键盘生效）；
2. **把常用 Windows 快捷键映射到对应的 macOS 操作**（由本 App 自动完成）；
3. **增强鼠标滚轮**：反转滚动方向 + 平滑滚动。

---

## 功能

内置 9 条快捷键规则，默认全部开启，可在面板中单独关闭：

| Windows 按键 | 实际效果 |
|---|---|
| `Alt + Tab` | `Cmd + Tab` 切换应用，按住可循环 |
| `Cmd + Tab` | `Ctrl + Tab` 切换标签页，**仅外接键盘生效**（内置键盘保持原生切应用） |
| `Cmd + Shift + Tab` | `Ctrl + Shift + Tab` 反向切换标签页，**仅外接键盘生效** |
| `Cmd + Option + Tab` | `Ctrl + Shift + Tab` 反向切换标签页，**仅外接键盘生效** |
| `Alt + \`` | `Cmd + \`` 切换当前应用的窗口，按住可循环 |
| `PrintScreen` | `Cmd + Shift + 3` 全屏截图，保存到桌面 |
| `Win + E` | 打开 Finder |
| `Win + D` | 显示桌面，再按一次恢复 |
| `Ctrl + Shift + Esc` | 打开活动监视器（任务管理器） |

### 鼠标滚动

面板「鼠标滚动」区有两个开关：

- **反转滚动方向**（默认开启）：把鼠标滚轮的方向反过来，符合 Windows 习惯。
- **平滑滚动**（默认开启）：把一次滚轮动作插值成一连串小增量，滚动更顺滑。按住 Command 滚动时禁用平滑，直接按原始事件响应。

两个开关都只作用于**鼠标滚轮**，触控板手势保持 macOS 原生手感。

附加选项：

- **开机自动启动**（默认关闭）
- **切换应用时自动恢复最小化的窗口**（默认开启）：Alt+Tab 或内置键盘 Cmd+Tab 切到窗口被最小化的应用时，自动显示其窗口，等价于 macOS 原生的「按住 Option 松开 Cmd」技巧。
- **关闭最后一个窗口后切换应用**（默认开启）：Cmd+W 关掉应用最后一个窗口时，自动切到上一个应用，避免停留在没有窗口的应用上。
- **合盖不休眠**（默认关闭）：合上盖子后保持系统运行，适合接电源 + 外接显示器时使用；用电池时建议关闭，避免发热耗电。
- **隐藏图标**：隐藏菜单栏图标，App 继续后台运行；再次双击 `dist/x86_64/KeyLink.app`（Intel）或 `dist/arm64/KeyLink.app`（M 芯片）即可恢复图标并打开面板。

面板启动时会自动弹出。底部四个按钮：**隐藏图标 / 检查权限 / 检查更新 / 退出**。

### 检查更新

- **自动检查**：每天首次打开面板时静默请求一次 GitHub Releases（仅写本地记录，不打扰）。若发现新版本，「检查更新」按钮旁会出现一个橙色小圆点；已是最新或无网络时不提示。
- **手动检查**：点「检查更新」主动请求一次，发现新版本会弹窗显示版本号与发行说明，并可跳转下载页；已是最新或网络失败也有对应提示。
- 使用 GitHub 公开的 `releases/latest` 接口（带 User-Agent 匿名请求，限流 60 次/小时），无需 token。只提示不自动下载安装，保持极简。

### 语言

面板最底部有语言选择器：**跟随系统 / 中文简体 / 中文繁体 / English**，切换立即生效，无需重启 App。

- **跟随系统**（默认）：系统语言为中文时按简/繁显示对应中文，其它所有语言一律显示英文；
- 选定某一项则固定使用该语言，不受系统语言影响。

选项名始终用各自语言的原生写法（例如切到英文后仍是「中文简体」「中文繁体」），不会跟着界面语言一起翻译。

选择会保存到配置文件。实现上用标准 `.lproj` + `Localizable.strings`，但文案在运行时按所选语言查表（而非依赖系统的 `preferredLocalizations`），所以才能不重启即时切换。老配置里的 `chinese` 值会自动迁移到简体中文。

---

## 前置设置：交换修饰键

本 App 不修改系统修饰键设置，需要你手动设置一次：

> 系统设置 → 键盘 → 键盘快捷键 → 修饰键
>
> 在弹出的窗口顶部「选择键盘」下拉框中，选中你的**外置 Windows 键盘**，
> 然后把 **Control 改为 Command**，把 **Command 改为 Control**。

面板里的说明文字可以点击，直接跳转到该设置页。这样设置只影响选中的外置键盘，Mac 自带键盘的按键行为保持不变。

---

## 构建与运行

环境：macOS 13+，无需第三方依赖。需要安装 **Xcode Command Line Tools**（提供 `swiftc`，不需要完整的 Xcode.app）：

```bash
xcode-select --install     # 若尚未安装
```

可用 `xcode-select -p` 检查是否已安装（输出路径即表示已装好）。

```bash
cd /path/to/KeyLink
./build.sh
open dist/x86_64/KeyLink.app   # Intel 芯片
# 或
open dist/arm64/KeyLink.app    # M 芯片
```

`build.sh` 的完整流程：用 `swiftc -O` 分别为 x86_64 和 arm64 编译一份可执行文件（Swift 支持交叉编译，所以两种架构都能在这台机器上生成）→ 各自连同 `Resources/Info.plist` 组装成 `.app` bundle → ad-hoc 签名。最终输出两个成品：`dist/x86_64/KeyLink.app` 和 `dist/arm64/KeyLink.app`，文件名相同、分目录存放，按需选择对应芯片的版本运行；项目根目录只保留源码和配置。

首次运行会请求**辅助功能权限**（用于监听和改写按键）。请在系统设置中勾选 KeyLink：

> 系统设置 → 隐私与安全性 → 辅助功能

配置文件保存在 `~/Library/Application Support/KeyLink/config.json`。规则的技术定义以代码中的 `Sources/Presets.swift` 为准，配置文件只保存每条规则的开关状态和选项，增删规则时会自动迁移。

---

## ad-hoc 签名说明

构建脚本使用 ad-hoc 签名（`codesign --sign -`），只适合本地运行。由于每次重新编译后签名哈希（cdhash）会变化，**可能导致系统已授予的辅助功能权限失效**——表现为面板顶部提示「尚未获得辅助功能权限」。遇到这种情况，去系统设置的辅助功能列表里取消勾选 KeyLink 再重新勾上即可。

如需彻底避免，需要用 Developer ID 签名（Apple 开发者计划，¥688/年）并公证（notarization）。

---

## 技术原理

事件链路：`HID → IOHIDSystem → WindowServer → CGEventTap → App`。

- 通过 `CGEventTap`（`.cghidEventTap` / `.headInsertEventTap`）在事件到达应用前拦截按键；
- 命中规则后吞掉原事件，按动作类型处理：合成组合键、维持按住状态、启动 App，或直接调用 Dock 的显示桌面通知；
- `Cmd+Tab`、`Cmd+\`` 这类 WindowServer 级快捷键依赖修饰键的真实按下状态，因此用 `heldKeyCombo` 模拟持续按住 Cmd；
- 「显示桌面」不是键盘事件而是 Dock 级动作，真机验证 7 种 F11/Fn 合成方式均无效，最终直接调用 `CoreDockSendNotification("com.apple.showdesktop.awake")`，与真实 F11 触发的请求一致；
- 「自动恢复窗口」用辅助功能 API 恢复最小化窗口；原生 Cmd+Tab / Cmd+W 通过 CGEventTap 观察（不拦截），分别在切换完成、窗口关光时触发恢复或切走；「关闭最后一个窗口后切换应用」合成一次 Cmd+Tab 轻点，按系统 MRU 顺序切到上一个应用。

### 合盖不休眠

`caffeinate` / `IOPMAssertion` 只阻止空闲睡眠，拦不住合盖触发的睡眠。这里通过 IOKit 电源管理接口直接设置内核的合盖睡眠位：写入 1 禁用合盖睡眠，0 恢复。该位是内核全局状态，不随进程退出自动清除，因此 App 启动时会按配置对齐、退出时复位，运行期间每秒重设一次以防系统重置；调用失败会回滚开关，避免 UI 与实际状态不一致。内核接口编号可能随 macOS 版本变化，失效时只是开关无效，不影响其他功能。

鼠标滚动由独立的 `ScrollEngine` 处理（实现原理参考 Mos，用 Swift 重写）：

- 同样是 `CGEventTap` 拦截，但只监听 `.scrollWheel`，并通过 `momentumPhase / scrollPhase / scrollCount` 判定触控板并原样放行；
- 「反转」把 `deltaAxis / pointDelta / fixedPtDelta` 三组字段同时取负（行增量必须最先写，否则系统会自动重算覆盖）；
- 「平滑」吞掉原事件，用 60Hz 定时器逐帧投递小增量：`current += (buffer - current) × 0.085`，按残差收敛到 1px 停表；
- 动画帧克隆原始滚轮事件作为模板（保留设备信息、行增量等字段），并标记 `eventSourceUserData` + `postToPid` 直投目标进程，避免重入死循环。

需要区分两件事：**系统修饰键交换**可以按设备指定（见上文，只对选中的外置键盘生效）；但**本 App 的快捷键映射**通过 CGEventTap 监听，macOS 公开 API 不提供按设备过滤事件的能力，所以映射规则本身是全局的——Mac 自带键盘若按下同样的组合键，也可能被映射。实际使用中这几乎无影响，因为 Windows 风格组合键（如 Option+Tab）在 Mac 键盘上很少会按到。

---

## 项目结构

```
KeyLink/
├── Sources/
│   ├── KeyLinkApp.swift    # 入口、菜单栏图标、面板、启动弹出
│   ├── ContentView.swift   # 面板 UI 与 AppModel
│   ├── EventEngine.swift   # CGEventTap 按键引擎与动作执行
│   ├── ScrollEngine.swift  # 鼠标滚轮反转与平滑滚动
│   ├── ClamshellManager.swift # 合盖不休眠
│   ├── Models.swift        # 规则模型、修饰键掩码、键码常量
│   ├── Presets.swift       # 内置规则定义（技术定义源）
│   └── ConfigStore.swift   # 配置读写与迁移
├── Resources/
│   ├── Info.plist
│   ├── AppIcon.icns        # App 图标（微信绿底 + 白色键盘）
│   ├── zh-Hans.lproj/      # 简体中文文案
│   │   └── Localizable.strings
│   ├── zh-Hant.lproj/      # 繁体中文文案
│   │   └── Localizable.strings
│   └── en.lproj/           # 英文文案
│       └── Localizable.strings
├── build.sh                # 双架构编译 + 组装 .app + ad-hoc 签名
├── dist/                   # 最终产物（build.sh 生成，已 gitignore）
│   ├── x86_64/
│   │   └── KeyLink.app     # Intel 芯片
│   └── arm64/
│       └── KeyLink.app     # M 芯片
└── README.md
```
