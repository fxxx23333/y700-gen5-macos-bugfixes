# 解决 Y700 五代刷 macOS 无法在线播放 Apple Music（禁用 HLS 回退 256 kbps AAC）

适用设备：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，SM8850）**，原生运行 macOS 27.3（`26C5035r`，`Music 1.7.3`，基于 `MiaM1ku/Y700-5th-Gen-macOS`）。

上游 PR：**[MiaM1ku/Y700-5th-Gen-macOS#40](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/40)**
原理参考：**[yzddmr6/onepluspad-2pro-macos#1053](https://github.com/yzddmr6/onepluspad-2pro-macos/pull/1053)**

---

## 一、根因分析

并非破解或绕过 FairPlay DRM，而是 `Music.app` 默认走了一条依赖 Secure Enclave 的通道：

1. 在线串流默认选择 **HLS + FairPlay Streaming（FPS）** 播放列表（即便设置中关闭了无损/杜比全景声）；
2. `FigPKDKeyManager` / `FigCPECryptorPKD` 经 `CoreLSKD`（`lskdd`）请求创建 SPC 密钥，向 `com.apple.mobileactivationd` 申请基于 Secure Enclave 出厂身份（UIK/UCRT）的 SDCRT 硬件证明；
3. 因无安全芯片，`com.apple.mobileactivationd` 在 `image/disabled-jobs` 中被禁用，查询返回 `No such process`，`lskdd` 报 **`-42765`**（`ICError -7101`），表现为卡在开头或自动跳歌。

### 解决方案：`noHLS` 回退通道

`Music.app`（`26C5035r`、`26C91`、`26A434` 均已确认包含该键）在读取 `hls-playlist-url` 前会先检查偏好键 `noHLS`。当 `noHLS = true` 时：

- 跳过 `hls-playlist-url`，改为请求渐进式 **256 kbps AAC（`.plus.aac.a.m4p`）**；
- 与本地下载 `.m4p` 走同一条 **`FigCPEFP` / `fairplayd`** 解密路径（底层由 `NativeAES.cpp` 派生的软件 selector `0x899` / `0x89c` / `0x89d` 支撑 `FairPlayIOKit` 本地状态包装）；
- **完整保留 FairPlay DRM 与订阅租约校验**。

---

## 二、现网一键使用

> 注：通过 GitHub API 上传的文件可能不保留 `+x` 执行权限，运行前请先 `chmod +x`。

```bash
chmod +x fix_apple_music_nohls.sh

# 仅当前用户生效（无需 sudo）
./fix_apple_music_nohls.sh install

# 或写入系统级（对所有账户生效）
sudo ./fix_apple_music_nohls.sh install

# 查看当前状态 / 回滚
./fix_apple_music_nohls.sh status
./fix_apple_music_nohls.sh uninstall
```

也可直接执行单行命令：

```bash
defaults write com.apple.Music noHLS -bool true
killall Music 2>/dev/null; open -a Music
```

---

## 三、Y700 实机验证记录（`TB323FU` / macOS 27.3 `26C5035r` / `Music 1.7.3`）

- 前置确认：`noHLS` 字符串存在于 `/System/Applications/Music.app/Contents/MacOS/Music`；`com.apple.mobileactivationd` 为 `disabled`；`fairplayd`、`fairplaydeviceidentityd` 正常运行；`leaseState: active`。
- 写入 `defaults write com.apple.Music noHLS -bool true` 后播放未下载订阅曲目《南山雪》（`Apple Music AAC音频文件`, `subscription`）：
  - 进度条连续推进：`0.0s → 1.42s → 3.60s → 5.76s → 7.92s`；
  - 系统日志确认完整链路：
    ```text
    Music: StoreAppleMusicDownloadAndLease -> subPlaybackDispatch
    Music: ITAVAsset:initWithParams ... https://streamingaudio.itunes.apple.com/.../*.plus.aac.a.m4p
    Music: <<<< FigCPEFP >>>> FigFairPlayCPECryptorCreate: ... attached externalMonitor:... decryptor ...
    Music: FIRST AUDIO FRAME
    ```
  - 全程无 `-42765` / `ICError -7101` 报错。

---

## 四、已知限制

- **无损（ALAC）和杜比全景声依然不可用**：这两类格式仅通过 HLS 分发，没有 `.m4p` 回退路径；
- **不涉及 `TV.app`**：未确认 Apple TV 存在可用的渐进式回退通道；
- 若出现打开 `Music.app` 后界面直接卡死（而非跳歌），通常与 DRM/音频无关，可参照上游一加项目 `#1016` 排查 `accountsd` → `passd` 同步等待链。
