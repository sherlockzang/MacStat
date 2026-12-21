# MacStat

轻量原生 macOS 菜单栏系统监控与风扇控制工具，基于 **Swift 6 + 纯 AppKit + C SMC (`CSMC`)** 构建，适配 **macOS Liquid Glass** 设计语言。

A lightweight native macOS menu bar app for system monitoring, SMC sensors, fan control, trend diagnostics, and quick system utilities — built with **Swift 6 + pure AppKit + C SMC (`CSMC`)**, designed for **macOS Liquid Glass**.

---

## 功能概览 / Features

| 标签页 / Tab | 功能 / Capabilities |
| :--- | :--- |
| **状态 / Status** | CPU / GPU 实时曲线与利用率、内存与压力等级（一键释放 `purge`）、磁盘空间与 NAND 温度/读写速率（可展开详情）、电池健康/循环/功率与系统报告 vs 本地估算续航、风扇转速与模式概览、网络速率与可展开 Wi‑Fi/DNS/网关详情及**手动按需网络诊断**，支持自定义首页快捷操作。 |
| **传感器 / Sensors** | CPU / GPU 平均与最高温度（全部核心参与计算），以及 Apple SMC 电压、电流与功率轨实时读数（如 `VD0R`、`VP0R`、`ID0R`、`PPBR`、`PDTR`、`PSTR` 等）。 |
| **散热 / Cooling** | **系统自动 / 全速 / 手动 / 自定义温控曲线**四档模式；显式标注百分比口径（`RPM / Max` 占最高转速 或 可调区间）、设备 `Min–Max RPM` 与实际/目标转速；支持同步或独立调节、冲突风扇软件检测（如 `iFan` / `Macs Fan Control` / `TG Pro`）、睡眠/退出自动恢复策略；带搜索、分组筛选、收藏置顶与防截断数值列的中文温度传感器表，并提供「CPU 平均」「GPU 平均」汇总行。 |
| **诊断 / Diagnostics** | 短期本地 300 点环形趋势时间轴（CPU、GPU、温度、风扇%、内存压力高亮带），支持点击/拖动与方向键查看同期 Top 5 高占用进程（零子进程 `libproc` 采样，仅展示相关性）；支持**一键导出本地问题快照**（Markdown / JSON / 趋势图 PNG），**默认脱敏进程名、IP 与 DNS**。 |
| **工具 / Tools** | 16 项 macOS 原生系统开关与操作（电源与显示 / 安全与清洁 / 桌面与系统），工具栏快捷入口直达**清洁键盘**与**清洁屏幕**。 |

### 其他特性 / Highlights

- **模块化菜单栏**：按指标（温度 / CPU / GPU / 内存 / 磁盘 / 网速 / 风扇 / 电池）独立开关、排序、切换双行/单行/极简布局与预设方案，设置内提供实时 Retina 预览与超宽自动降级。
- **保守低打扰告警**：支持持续高温、内存压力、磁盘空间不足、高温风扇停转 4 条规则（持续时间 + 冷却时间 + 恢复记录），默认阈值按全部 CPU 核心平均温度设定（持续 60 秒 ≥ 92°C 等），系统通知默认关闭，平时仅以菜单栏静态角标与面板横幅提示。
- **按需提权服务**：可选安装白名单限制的 `macstat-helper` LaunchDaemon（仅支持风扇/省电/合盖不休眠/内存释放），按 Unix Socket 按需唤醒，空闲 30 秒自动退出（常驻 **0 MB**）。
- **风扇看门狗**：风扇处于手动、全速或曲线模式时，App 每 5 秒向 helper 续约；MacStat 崩溃或被强制退出后，helper 会在约 30 秒内把风扇交还给 macOS（可在设置中关闭，正常退出不受影响）。
- **低开销自适应采样**：面板关闭时仅采样启用的菜单栏指标，支持 1/2/3/5 秒刷新频率与电池/省电模式自动降频，设置与快照窗口关闭即释放。

---

## 下载与安装 / Download & Install

1. 前往 [Releases](https://github.com/sherlockzang/MacStat/releases) 下载 `MacStat-2.0.1.zip`（同时提供 `.sha256` 校验文件）。
2. 将 `MacStat.app` 拖入 `/Applications`。
3. 当前应用使用 ad-hoc 签名，未获得 Apple Developer ID 签名或公证。请核对来源与校验值。更新包和更新清单另用 EdDSA 签名。
4. 运行要求：**Apple Silicon Mac**，**macOS 15.0+**（推荐 **macOS 26 / 27** 以获得完整 Liquid Glass 体验）。

---

## 应用内更新与内存管理

- 1.4.0 起可从菜单栏右键或面板「更多」选择「检查更新」。默认每天向 GitHub Releases 检查一次，可以在同一菜单关闭自动检查。由用户确认下载安装和重启。旧版需先手动升级一次。
- 关闭面板 30 秒后释放弹窗窗口，保留页面状态和监控任务。短时间内重新打开会取消回收。菜单栏显示内容相同时复用原图。
- 构建脚本下载 Sparkle 2.11.0 并核对 SHA-256。直接使用 swift build 的开发版本不含更新功能。
- 发布者应递增两个版本号，运行构建脚本后执行 `bash Scripts/package-update.sh`，把生成的 ZIP、校验值及签名的 appcast.xml 一起发布为对应版本的最新正式 Release。签名工具使用钥匙串账户 `local.macstat.app`。分叉工程请更换更新源及公钥。

## 从源码构建 / Build from Source

需要 **macOS SDK 26+** 与 Swift 6 命令行工具 / Xcode：

```bash
git clone https://github.com/sherlockzang/MacStat.git
cd MacStat

# 生成图标（可选）、编译 Release、打包并 ad-hoc 签名到 dist/MacStat.app
bash Scripts/build-release.sh

# 部署到 /Applications 并启动
bash Scripts/deploy-local.sh
```

卸载（会自动尝试将风扇恢复为系统自动模式并清理可选 LaunchDaemon）：

```bash
bash Scripts/uninstall.sh
```

---

## 目录结构 / Project Structure

- `Sources/CSMC/`：C 层 AppleSMC 结构体封装（严格 80 字节 `SMCKeyData_t`）。
- `Sources/MacStatCore/`：SMC 服务、系统/电池/进程采样、网络诊断、温控曲线、告警引擎、偏好设置、快照导出与 Helper 客户端。
- `Sources/MacStatHelper/`：白名单限制的按需提权工具（支持 CLI 与 `--daemon` 模式）。
- `Sources/MacStat/`：纯 AppKit 界面（状态、传感器、散热、诊断、工具、设置与快照窗口、菜单栏渲染）。
- `Scripts/`：图标生成、Release 构建签名、本地部署与卸载脚本。
- `Tests/MacStatTests/`：核心逻辑测试。

---

## 隐私与安全说明 / Privacy & Security

- 监控数据、趋势历史与快照仅保存在本地。更新检查会访问 GitHub，不附带监控数据。
- 网络诊断仅在你手动点击时执行，默认不进行后台探测。
- 问题快照默认脱敏进程名、IP 地址与 DNS 服务器地址，导出前可预览并勾选字段。
- `macstat-helper` 仅接受固定白名单指令，不执行任意 shell 命令；只响应 root 与当前登录用户的连接，单个连接收发超时 2 秒，无法被闲置连接阻塞。

## License

[MIT License](./LICENSE) © 2026 sherlockzang
