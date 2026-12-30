# 解决 MacBook 扩展/镜像屏幕到 Y700 五代（macOS）黑屏

适用场景：**MacBook**（实测 `Mac17,9` / Apple M5 Pro / macOS 27.0.1 `26A434`）通过「系统设置 → 显示器 → `+`」将 **联想拯救者 Y700 五代（`TB323FU` / `Mac17,11` / macOS 27.3 `26C5035r`）** 作为扩展/镜像外接显示器时，连接成功且零丢包，但平板全黑。

上游 PR：**[MiaM1ku/Y700-5th-Gen-macOS#41](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/41)**

---

## 一、根因分析（双端实时日志验证）

1. **传输链路本身正常**：走 USB-C NCM 有线网卡 `en1`（RTT `1.4 ms`），MacBook 以 `57.33 fps` / `2004 kbps` 正常发包，Y700 接收端零丢包（`packetReceived=1456`、`callbackCount=1456`、`frameErasureCount=0`）。
2. **发送端走 AVConference UDP 镜像并强制编码 HEVC 4:4:4**：
   - 只要 Y700 `/info` 仍通告 `hasUDPMirroringSupport = True`，即便平板已设置 `receiverSupports444 = false`，MacBook 仍走 `APEndpointStreamScreenUDP`；
   - 发送端 `VTEncoderXPCService` 强制使用 **`HEVC_Main444_AutoLevel`**（分 4 条 `2300 × 368` tile）。
3. **Y700 Iris VPU 硬解不支持 4:4:4，解码帧数恒为 0**：
   - `Sm8750VideoCaps.h` / `Sm8750VideoHEVC.h` 仅允许 HEVC profile `1/2/3`（Main / Main10 / Main Still Picture），`Sm8750VideoAVC.h` 仅允许 8-bit 4:2:0；
   - 平板 `avconferenced` 实时报错：
     ```text
     <<<< ParavirtualizedVideoDecoder >>>> VTVideoDecoderStartSession failed for 2300 x 368 with error -12910
     [ERROR] VideoDecoder_NewFormat_InitDecoder:1150 VCPDecompressionSessionCreate: error=-12910
     [ERROR] _VideoReceiver_DecodeFrame:2453 VideoPlayer_DecodeFrame failed (80040011)
     videoRxAvgFrameRate=57.33, packetReceived=1456, decodedFrameCount=0, decodedFullFrameCount=0
     ```
4. **踩坑记录（不要在平板端关闭 `AVConfBasedMirroringReceiverAllowAllDevices`）**：
   - 关闭后平板 `/info` 失去 `hasUDPMirroringSupport`，macOS 27.0.1 发送端的 `AirPlayXPCHelper` / `DisplaysExt` 会在收到 `200 OK` 后报 `-6723 kCanceledErr` 并把平板从「系统设置 → 显示器」列表隐藏。
   - **同时注意**：开启 SIP 的真实 Mac 上 `launchctl kickstart -k system/com.apple.AirPlayXPCHelper` 会被拦截（错误 150），写入配置后需要**重启一次 MacBook** 生效；平板上监听 TCP `:7000` 的实际进程是 **`ControlCenter`**。

---

## 二、一键修复流程

> 注：通过 GitHub API 上传的文件可能不保留 `+x` 执行权限，运行前请先 `chmod +x fix_airplay_mac_to_y700.sh`。

### 1. Y700 五代（接收端）

写入 `receiverSupports444 = false`（保留 `hasUDPMirroringSupport` 可见），并重启 `cfprefsd` 与 `ControlCenter`：

```bash
chmod +x fix_airplay_mac_to_y700.sh
sudo ./fix_airplay_mac_to_y700.sh receiver
```

### 2. MacBook（发送端）

强制切回经典 TCP `APEndpointStreamScreen` + 4:2:0（写入 `AVConfBasedMirroringSenderAllowAllDevices=false`、`AVConferenceBasedScreenMirroring=0`、`senderSupports4k60444=0`）：

```bash
chmod +x fix_airplay_mac_to_y700.sh
sudo ./fix_airplay_mac_to_y700.sh sender
```

然后**重启一次 MacBook** 使 `AirPlayXPCHelper` 重新加载 `/Library/Preferences/com.apple.airplay.plist`。

### 3. 验证与回滚

```bash
# 查看本地配置与平板 /info 状态
./fix_airplay_mac_to_y700.sh status 192.168.0.107

# 一键回滚
sudo ./fix_airplay_mac_to_y700.sh uninstall
```

---

## 三、实机验证结果（修复前后对比）

| 指标 | 修复前（AVConference UDP） | 修复后（经典 TCP `APEndpointStreamScreen`） |
| :--- | :--- | :--- |
| 协议路径 | `APEndpointStreamScreenUDP` | **`APEndpointStreamScreen`**（USB-C NCM `en1`） |
| 编码与像素格式 | `HEVC_Main444_AutoLevel`（`2300 × 368` tile） | **`avc1`（HW decoder），`420f`，`1662 × 1080`** |
| 解码帧数 / 丢帧 | `error -12910`，**`decodedFrameCount = 0`** | **`received 3072`, `decoded 2036`, `dropped 0`**（`83404 ms`） |
| 平均解码耗时 | — | **`mean 0.004 s`（4 ms）** |
| 黑帧计数 | 全黑 | **`black frames: 0, replaced by black frames: 0`** |
