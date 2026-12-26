# 控制中心旁路供电 GUI（充电上限硬件直供开关）

适用设备与版本：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850）**，原生运行 macOS 27.3（需要 **`MiaM1ku/Y700-5th-Gen-macOS` `v0.2.9` 及以上内核**，内置 `BaldurPower` 的 `baldur-charge-limit` 硬件旁路接口）。

---

## 一、功能特性

将「**旁路供电**」以原生 **Liquid Glass 磨砂玻璃卡片** 形式直接集成到系统菜单栏控制中心（`baldur-osk`，即包含触控模式、刷新率、HiDPI、方向锁定的平板控制中心）中：

- **位置**：紧跟在「刷新率 / HiDPI」卡片下方、「立即锁屏 / 重启到安卓」按钮上方；
- **5 档一键切换**：**`关闭`** | **`60%`** | **`70%`** | **`80%`** | **`90%`**；
- **零 `sudo` 权限热切换**：底层直接通过 IOKit `IORegistryEntrySetCFProperty(BaldurPower, "baldur-charge-limit", pct)` 写入（`v0.2.9` 内核允许当前控制台用户直接设置，无需提权）；
- **实时硬件状态指示**：
  - `关闭` → 灰色 **`关闭 · 充至 100%`**
  - 达到设定上限、PMIC 已切断电池充电电流转为适配器直供 → 绿色 **`上限 XX% · 直供中`**（选中按钮同步高亮绿色）
  - 接入电源且未达上限 → 蓝色 **`上限 XX% · 充电中`**
  - 脱离电源使用电池 → 柔和白色 **`上限 XX% · 未接电源`**
- **毛玻璃 HUD 反馈 + 开机自动恢复**：点击切换弹出与刷新率一致的毛玻璃 HUD 提示，同时写入 `NSUserDefaults`（`BaldurBypassLimitPctV1`），下次重启进入桌面自动恢复设定上限（仅在桌面 Aqua 会话生效，不干扰 `LoginWindow`）。

---

## 二、实机硬件验证

在 Y700 五代（`v0.2.9`，16 GB，电量 73% 插电）实测点击 **`70%`**：

| IOKit 节点 (`BaldurPower` / `AppleSmartBattery`) | 切换前 (`关闭`) | 点击 `70%` 后（实时直供） |
| --- | --- | --- |
| `ChargeLimitPercent` | `0` | **`70`** |
| `FirmwareChargeLimitUA` | `12400000` (12.4 A 限流上限) | **`0`**（硬件充电电流归零） |
| `ChargeLimitHeld` | `No` | **`Yes`** |
| `IsCharging` | `Yes` | **`No`** |

> 底层驱动自带 **5% 滞回（hysteresis）**：达到设定上限后进入硬件直供并停止对电池充电；电量若缓慢跌至 `上限 - 5%` 时自动补电至上限，避免在阈值边界反复启停伤电池。

---

## 三、目录文件说明

- [`patches/baldur-osk-bypass-charging-ui.patch`](./patches/baldur-osk-bypass-charging-ui.patch)：基于上游 `MiaM1ku/Y700-5th-Gen-macOS` `tools/baldur-osk/{BaldurControlCenter.h,baldur-osk.m}` 的标准统一补丁（仅改动 2 个文件，`+172 / -7` 行，已通过 `baldur_osk_core_test`）。
- [`prebuilt/baldur-osk`](./prebuilt/baldur-osk)：已编译并 Ad-hoc 签名的 arm64 可执行文件（方便平板未装 Xcode / Command Line Tools 时直接部署）。
- [`build_and_install_bypass_ui.sh`](./build_and_install_bypass_ui.sh)：一键无损部署 / 源码编译部署 / 一键回滚脚本。

---

## 四、使用方法（无损部署，不破坏系统分区与锁屏键盘）

由于 macOS 系统卷中的 `/opt/baldur/libexec` 为只读文件系统，脚本采用**完全无损且可随时回滚**的覆盖方式：
- 安装新版可执行文件至 `/usr/local/libexec/baldur-osk`；
- 直接在 `TCC.db` 授予辅助功能权限（避免触发系统设置 GUI 密码弹窗重启）；
- 仅在桌面 Aqua 会话用 `~/Library/LaunchAgents/local.baldur.osk-custom.plist` 接管控制中心与屏幕键盘，**完整保留系统原厂 `org.baldur.osk` 负责 `LoginWindow` 锁屏/登录界面的虚拟键盘**。

### 方式 A：直接使用预编译文件一键部署（推荐）
```bash
chmod +x build_and_install_bypass_ui.sh
sudo ./build_and_install_bypass_ui.sh
```

### 方式 B：从上游源码打补丁自行编译并部署
```bash
chmod +x build_and_install_bypass_ui.sh
sudo ./build_and_install_bypass_ui.sh --from-source /path/to/Y700-5th-Gen-macOS
```

### 一键回滚到系统原厂控制中心
```bash
sudo ./build_and_install_bypass_ui.sh --rollback
```
