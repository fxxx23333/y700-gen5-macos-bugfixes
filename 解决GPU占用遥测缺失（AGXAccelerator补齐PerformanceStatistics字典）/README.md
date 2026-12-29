# 解决 GPU 占用遥测缺失（`AGXAccelerator` 补齐 `PerformanceStatistics` 字典）

适用设备：**联想拯救者 Y700 五代（`TB323FU` / `baldur`，高通 SM8850 / Adreno 840v2）**，原生运行 macOS 27.3（`26C5035r`，基于 `MiaM1ku/Y700-5th-Gen-macOS`）。

上游 PR：[MiaM1ku/Y700-5th-Gen-macOS#18](https://github.com/MiaM1ku/Y700-5th-Gen-macOS/pull/18)

---

## 一、现象与根因定位

### 1. 现象
- 官方**活动监视器**和第三方监控工具（如 **Status Trio**）均无法显示 GPU 占用率。

### 2. 实机 SSH 诊断（`ioreg`）
通过 `ioreg -r -c AGXAccelerator -d 1 -w 0` 连续采样确认，**底层 GPU 硬件遥测本身完全正常且在实时更新**：

```text
"BaldurGpuBusyPct" = 0       -> 1 秒后 -> "BaldurGpuBusyPct" = 2
"BaldurGpuFreqMhz" = 160     (最大 1200 MHz)
"BaldurGpuTempDeciC" = 405   (40.5°C)
"BaldurGpuFencesIssued" = 38296 -> 38851 -> 38873
"BaldurGpuFencesRetired" = 38296
```

但全系统 `ioreg` 中**没有任何 `PerformanceStatistics` 字典**。

### 3. 源码根因
核对 `xnu-kit/drivers/soc/gpu/BaldurGpu/BaldurAgxAccelerator.cpp`：
- `agx_attach_baldur_diag()` 仅向 `AGXAccelerator` 写入了自定义键（`BaldurGpuBusyPct` 等），没有构造并发布 macOS 标准的 `PerformanceStatistics` 字典。
- `AGXAccelerator::copyProperty()` 调用的 `agx_note_read()` 也只拦截了 `MetalPluginName`、`MetalPluginClassName`、`IOGLBundleName`、`IOGLESBundleName`。
- 核对平板上 `/Applications/Status Trio.app/Contents/Frameworks/libStatusTrioCore.dylib`，它与官方活动监视器一样，依赖 `IOAccelerator` → `PerformanceStatistics` 读取：
  - `Device Utilization %`
  - `Renderer Utilization %`
  - `Tiler Utilization %`
  - `GPU Activity(%)`

---

## 二、内核补丁方案

标准补丁位于 [`patches/baldur-gpu-performance-statistics.patch`](./patches/baldur-gpu-performance-statistics.patch)（仅改动 `xnu-kit/drivers/soc/gpu/BaldurGpu/BaldurAgxAccelerator.cpp`，共 +30 行）：

1. 新增最小辅助函数 `agx_create_perf_stats(const BaldurGpuDiag * diag)`，读取真实硬件 `diag->busyPct`（钳制至 `0..100`），构造包含 4 个标准键的 `OSDictionary`：
   - `"Device Utilization %"`
   - `"Renderer Utilization %"`
   - `"Tiler Utilization %"`
   - `"GPU Activity(%)"`
2. 在 **`agx_attach_baldur_diag()`**（覆盖 `serializeProperties()` / `IORegistryEntryCreateCFProperties`）中动态附加 `"PerformanceStatistics"`，并正确 `release()` 避免泄漏。
3. 在 **`agx_note_read()`**（覆盖 `copyProperty()` / `IORegistryEntryCreateCFProperty`）中拦截 `"PerformanceStatistics"`，直接返回新分配的 retained `OSDictionary *`。
4. 不伪造任何显存统计字段，仅暴露真实硬件利用率。

---

## 三、应用方式与验证状态

在 `MiaM1ku/Y700-5th-Gen-macOS` 源码根目录执行：

```bash
git apply /path/to/baldur-gpu-performance-statistics.patch
```

> **验证说明**：本补丁在 macOS 宿主环境编写，尚未在 Linux/Docker + KDK `25F84` 环境下完成内核集合编译与上机刷写验证；合并上游并重编更新 `macos_esp` 后即可在活动监视器与 Status Trio 中原生生效。
