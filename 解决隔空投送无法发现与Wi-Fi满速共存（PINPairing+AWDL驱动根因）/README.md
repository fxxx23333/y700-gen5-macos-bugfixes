# 解决 Y700 五代刷 macOS 隔空投送（AirDrop）无法发现与 Wi-Fi 满速共存

适用设备：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，SM8850 + WCN7860）**，原生运行 macOS 27.3（`26C5035r`，基于 `MiaM1ku/Y700-5th-Gen-macOS`）。

上游驱动根治 PR：**[MiaM1ku/Y700-5th-Gen-macOS#10](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/10)**

---

## 一、四层叠加根因（实机日志 + 对照一加 Pad 2 Pro / OPPO Pad Mini）

| 层级 | 实机证据（Y700 `v0.2.9`） | 参考项目根因 | 修复方式 |
| :--- | :--- | :--- | :--- |
| **1. 应用/配对码协议层** | `/Library/Preferences/com.apple.Sharing` 缺失 `PINPairingAirDrop` | 一加 Pad 2 Pro `a039a536`（`#501`）：macOS 27 默认开启 6 位配对码，同 Apple ID 设备会丢弃 `_airdrop._tcp` 并查 Apple 服务器注册表（无 SEP 报 `6001`） | 写入 `PINPairingAirDrop = false`，两边设「所有人」免码发现 |
| **2. 本地守护冲突层** | 旧版 `local.baldur.wifi-fix` 每 5 秒强杀 `awdl0`，拉起 0.5–2 s 即被关闭 | — | 升级为 `fix_airdrop_coexist.sh`（检测 `AirDrop` 界面与单播会话动态放行，传完回落 `STA_PRIORITY` + `wifi_ps=1`） |
| **3. KeyStore 密钥层** | `sharingd` / `rapportd` 报 `Identities not accessible before FirstUnlock`、`Local key generation failed`、`Waiting for first unlock to provision AirDrop pseudonym` | 一加 Pad 2 Pro `2b85dc8a` + `4c735967`–`ff9e80ec`：缺失 `selector 142/150/23` 及软件 EC/Kyber 参考密钥（`selector 43`），导致平板无法完成自身身份/伪名初始化 | 内核补丁移植（见 `patches/` 与 PR #10） |
| **4. Wi-Fi AWDL & 蓝牙 BLE 广播驱动层** | `sm8750-awdl` 出现 `dp=rxd:2/reo:62/err:28936`；`bluetoothd` `Server.LE.Advertise` 卡死 `stack:OFF`（`_initMultipleAdvertisingLocalCB` `0xfd48..0xfd4e` 返回 `STATUS 701`），所有 AirDrop BLE Type 5 唤醒信标被丢弃 | 一加 Pad 2 Pro `6c2cdadd`/`d39895bb`/`8e41e9a6`/`d97ae8d1` + 新增 `BaldurBtHciShim` `BcmAdvTrans` 将 Broadcom MultiAdv（`0xfd48..0xfd4e`）转译为 WCN7860 BT 5.0 Extended Advertising（`0x2035..0x203c`） | 内核补丁移植（见 `patches/` 与 PR #10） |

> 注：OPPO Pad Mini 的 XNU NECP 独立 `SIGNING_IDENTIFIER` 补丁（`0040`）已内置于 `MiaM1ku/Y700-5th-Gen-macOS`（`local/necp-evaluate-SIGNING_IDENTIFIER-independently-of-APP_ID.patch`），实机 WCN7860 `vdev 1` 射频也无 `PEER_CREATE` 过滤死锁。

---

## 二、现网立即可用的用户态修复（`fix_airdrop_coexist.sh`）

在平板 macOS 终端运行本目录的 [`fix_airdrop_coexist.sh`](./fix_airdrop_coexist.sh)（自动清理冲突的旧版 `local.baldur.wifi-fix`）：

```bash
chmod +x fix_airdrop_coexist.sh
sudo ./fix_airdrop_coexist.sh install
```

常用运维命令：
```bash
# 查看当前状态、PINPairingAirDrop 与调度日志
sudo ./fix_airdrop_coexist.sh status

# 手动强制打开 60 秒 AirDrop 发现窗口（检测到传输会自动续期）
sudo ./fix_airdrop_coexist.sh airdrop 60

# 一键卸载并恢复系统默认设置
sudo ./fix_airdrop_coexist.sh uninstall
```

### 实机验证结果（Y700 `v0.2.9`）
- **Mac ↔ Y700 双向隔空投送**：部署后已跑通 `TLS 1.3` 双向证书验证与 `Validation record` 校验，Mac 与 Y700 可免 6 位配对码双向发现与互传文件；
- **iPhone（iOS 27.3）↔ Y700 互传**：受限于当前 `v0.2.9` 内核蓝牙 BLE 广播卡在 `stack:OFF`，**需等待上游合入 PR #10 并编译新版 `macos_esp` 刷入平板后实机验证**；
- **AirDrop 传输速率限制**：当前 `WifiAwdlBridge.h` 基于 `WMI_VDEV_TYPE_STA` + WMI 6-slot 控制通道逐包发帧（无硬件 TCL 数据环与 A-MPDU 聚合），速率偏低（~360 KB/s–1 MB/s 级别），彻底提速需后续重写底层 AWDL 数据面驱动；
- **Wi-Fi 满速共存**：`fix_airdrop_coexist.sh` 默认 `AIRDROP_READY`（`awdl0 UP`），传输或大流量下载期间自动切 `wifi_ps=0` 提速并在 `en0` 大下载时自动切 `STA_BOOST`（清华镜像 `curl` 实测 **4.10 MB/s**，无断流/卡死）。

---

## 三、内核与驱动级补丁（`patches/`）

[`patches/0001-fix-airdrop-wifi-bt-keystore-restore-AirDrop-discove.patch`](./patches/0001-fix-airdrop-wifi-bt-keystore-restore-AirDrop-discove.patch) 包含已提交至 [MiaM1ku/Y700-5th-Gen-macOS#10](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/10) 的全部驱动/镜像改动及宿主单测（`awdl_bridge_host`、`hci_shim` 本机 `-Wall -Wextra` 均已 0 警告全绿通过）。
