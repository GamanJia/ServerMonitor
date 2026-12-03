# ServerMonitor

一款专为 **macOS** 打造的原生、超低功耗远程 Linux/GPU 服务器可视化监控工具（纯 Swift + SwiftUI + AppKit，**零 Electron、零浏览器常驻、零第三方依赖、无需在远程服务器部署任何 Agent**）。

同时提供 **桌面可视化大屏** 与 **顶部菜单栏速览**，实测同时监控 3 台多卡 GPU 服务器（11 张 GPU）时，稳态 CPU 占用 **0.0%**，物理内存约 **60 MB**，应用本体仅 **2.5 MB**。

---

## 快速开始（30 秒上手）

### 环境要求
- macOS 14 (Sonoma) 及以上（支持 Apple Silicon 与 Intel）
- 已安装 Xcode Command Line Tools（如未安装，运行 `xcode-select --install`）
- 远程服务器为 Linux 且支持 SSH 连接（有 `nvidia-smi` 自动展示 GPU 指标，无 GPU 也可正常监控 CPU/内存/硬盘）

### 一键编译、安装并启动
```bash
git clone https://github.com/GamanJia/ServerMonitor.git
cd ServerMonitor
./install.sh
```
> 若不想复制到 `/Applications`，可运行 `./install.sh --local-only`（或 `./build_app.sh && open ServerMonitor.app`）。

### 添加你的服务器（任选一种方式）
1. **图形界面添加（推荐）**：打开程序后点击「**手动添加服务器**」，支持 **SSH 密钥免密** 与 **密码认证**。
2. **一键导入 SSH 配置**：点击「**从 `~/.ssh/config` 导入**」（或菜单栏 `⌘I`），自动导入已配置的远程主机。
3. **手动编辑配置文件**：
   ```bash
   mkdir -p ~/Library/Application\ Support/ServerMonitor
   cp config/servers.example.json ~/Library/Application\ Support/ServerMonitor/servers.json
   chmod 600 ~/Library/Application\ Support/ServerMonitor/servers.json
   ```
   然后按需编辑 `~/Library/Application Support/ServerMonitor/servers.json` 即可。

---

## 核心功能

- **GPU 全维度监控**：
  - 自动识别多卡 / 异构显卡（A40 / L40 / L40S / A100 / RTX A6000 / 4090 等）。
  - 自动标注**空闲 GPU**（显存 `<10%` 且算力 `<15%` 高亮绿标），一眼挑卡跑实验。
  - 显示每张卡的算力利用率、显存已用/总量/**剩余**、温度、功耗与历史曲线。
  - 实时列出每张卡上的**占用用户、虚拟环境/进程名、显存占用**（悬停显示 PID 与完整命令路径）。
- **CPU 与内存监控**：
  - 基于 `/proc/stat` 差值精确计算 CPU 利用率，展示核心数、1/5/15 分钟负载与趋势曲线。
  - 基于 Linux `MemAvailable` 展示真实可用内存、已用占比、Swap 使用量与历史曲线。
- **硬盘剩余空间与告警**：
  - 醒目突出每个存储分区的**剩余容量**与使用率，自动高亮 `≥80%` 预警与 `≥90%` 严重不足告警。
  - 自动过滤 `tmpfs`/`overlay`/`efivarfs` 与 `/boot/efi` 等噪声挂载点（支持界面一键勾选查看）。
- **菜单栏速览 + 桌面大屏 + 字号自由切换**：
  - 顶部菜单栏实时显示空闲 GPU 数量（如 `2/11空`），点击弹窗一眼看全集群各卡状态与硬盘告警。
  - 顶栏支持一键切换 **字号（紧凑 / 舒适 / 超大）**，也支持 `⌘+` / `⌘-` 缩放。
  - 每个节点支持一键复制 SSH 登录命令、单独刷新、暂停/启用监控。

---

## 为什么超低资源、低功耗？

1. **单节点单持久 SSH 长连接**：每台服务器仅维护 1 条轻量 `ssh -T -o Compression=no` 管道，远程侧阻塞在 POSIX `read`（空闲时 0% 远程 CPU），每次采样仅写入 5 字节指令，**零重复 SSH 握手、零高频本地 `fork/exec`**。
2. **后台自动节能**：关闭主窗口（`⌘W`）不会退出，而是隐藏 Dock 图标静默驻留菜单栏，自动降频至 `60s` 采样（勾选顶栏「**隐藏暂停**」后后台完全 `0` 唤醒）；点击菜单栏或重新打开主面板时立即触发一次刷新（~200ms 返回）。
3. **联动 macOS 电源状态**：自动监听 macOS **低电量模式**（刷新周期自动翻倍）与**系统/屏幕休眠**（休眠立即挂起断开，唤醒后自动重连）。
4. **能效核调度与渲染合并**：采集与定时器运行在 `.utility` QoS 队列并设置 Timer Leeway 合并唤醒；多节点回包做 180ms 批次合并渲染，大幅减少 SwiftUI 重绘；历史曲线使用 60 点定长环形缓冲，长期常驻内存不增长。

---

## 命令行快速模式（无界面）

适合脚本检查或终端快速看一眼当前集群资源：

```bash
# 使用默认配置采集一次并退出
/Applications/ServerMonitor.app/Contents/MacOS/ServerMonitor --once

# 指定自定义配置文件
/Applications/ServerMonitor.app/Contents/MacOS/ServerMonitor --once --config /path/to/servers.json
```

---

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘R` | 立即刷新全部节点 |
| `⌘+` / `⌘-` | 放大 / 缩小界面字体 |
| `⌘I` | 从 `~/.ssh/config` 导入服务器 |
| `⌘W` | 关闭主窗口并转入菜单栏后台省电模式 |
| `⌘Q` | 安全退出并清理全部 SSH 子进程 |

---

## 安全与隐私

- 服务器配置文件存储在本地私有目录 `~/Library/Application Support/ServerMonitor/servers.json`，权限自动锁定为 `0600`（仅当前用户可读）。
- 密码认证通过 `SSH_ASKPASS` + 临时无密钥脚本 + 子进程环境变量注入，密码绝不写入命令参数、日志或临时文件。
- 无需 root 权限，无需在远程服务器开放额外端口或运行常驻守护进程。

## 开发与测试

```bash
# 运行单元测试
swift test

# 仅编译打包到当前目录 ./ServerMonitor.app
./build_app.sh
```

## License

[MIT](LICENSE)
